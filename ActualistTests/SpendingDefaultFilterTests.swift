import Foundation
import Testing
@testable import Actualist

/// The device's default saved filter on the Spending list.
@MainActor
struct SpendingDefaultFilterTests {
    private let fixtures = LocalFirstActualStoreTests()

    /// `txn` and `on` are in on-budget accounts, `off` is in an off-budget one.
    private static let fixtureSQL = """
        CREATE TABLE transaction_filters (
            id TEXT PRIMARY KEY, name TEXT, conditions TEXT, conditions_op TEXT, tombstone INTEGER
        );
        INSERT INTO transaction_filters VALUES
            ('on-budget', 'On Budget', '[{"field":"account","op":"onBudget","value":"","type":"id"}]', 'and', 0),
            ('deleted', 'Deleted', '[{"field":"account","op":"onBudget","value":"","type":"id"}]', 'and', 1),
            ('unsupported', 'Unsupported', '[{"field":"notes","op":"contains","value":"trip","type":"string"}]', 'and', 0);
        INSERT INTO transactions (id, acct, date, amount, tombstone) VALUES
            ('on', 'savings', 20260702, -200, 0), ('off', 'tracking', 20260701, -300, 0);
        """

    @MainActor
    private struct Fixture {
        let bundle: LocalFirstActualStoreTests.OpenedWritableStoreBundle
        let state: AppState
        let visit = SpendingVisit()

        /// What a list host does as it appears.
        func appear(_ visit: SpendingVisit? = nil) async {
            let visit = visit ?? self.visit
            _ = visit.mount(UUID(), state: state)
            await visit.defaultFilter.open(visit.model, state: state)
            await visit.model.feedDidAppear(
                budgetID: "group-1", changeRevision: nil, repository: state.transactionRepository
            )
        }

        func rows(_ model: AccountTransactionsViewModel) -> Set<String> {
            Set(model.displayState(
                budgetID: "group-1", repository: state.transactionRepository,
                pendingNewTransactionIDs: [], privacyModeEnabled: false
            ).groups.flatMap(\.rows).map(\.id))
        }
    }

    private func makeFixture(defaultFilterID: String?) async throws -> Fixture {
        let bundle = try await fixtures.makeOpenedWritableStoreBundle(additionalFixtureSQL: Self.fixtureSQL)
        let state = try fixtures.makeAppState(for: bundle)
        state.setDefaultSpendingFilterID(defaultFilterID, budgetID: "group-1")
        return Fixture(bundle: bundle, state: state)
    }

    @Test func aFreshVisitOpensWithTheDefaultOnceAndClearingKeepsThePreference() async throws {
        let fixture = try await makeFixture(defaultFilterID: "on-budget")
        let model = fixture.visit.model
        let repository = fixture.state.transactionRepository

        await fixture.appear()

        #expect(fixture.rows(model) == ["txn", "on"])
        #expect(model.activeSavedFilterID == "on-budget")
        // The rule itself, so an account moved on budget later is included.
        #expect(model.activeFeedQuery.conditions == [.accountOnBudget(true)])
        let byHand = AccountTransactionsViewModel(scope: .spending)
        let filter = try #require(fixture.bundle.store.savedFilters
            .cachedSavedTransactionFilter(id: "on-budget", budgetID: "group-1"))
        await byHand.selectSavedFilter(filter, budgetID: "group-1", repository: repository)
        #expect(byHand.activeFeedQuery == model.activeFeedQuery)
        #expect(fixture.rows(byHand) == fixture.rows(model))

        await model.applyStructuredConditions(
            [], join: .and, savedFilterID: nil, budgetID: "group-1", repository: repository
        )
        #expect(fixture.rows(model) == ["txn", "on", "off"])
        await model.refresh(budgetID: "group-1", repository: repository, sync: {}, onChanged: {})
        await fixture.appear()
        #expect(model.activeFeedQuery == .all)
        fixture.visit.leave(state: fixture.state)
        await fixture.appear()
        #expect(model.activeFeedQuery == .all)
        #expect(fixture.state.settingsStore.load().defaultSpendingFilterIDByBudgetID == ["group-1": "on-budget"])

        // A relaunch, a second window and another opening of the budget each make a new visit.
        let next = SpendingVisit()
        await fixture.appear(next)
        #expect(fixture.rows(next.model) == ["txn", "on"])

        // Renamed and given other conditions, it is still the same filter.
        _ = try await fixture.bundle.store.savedFilters.updateSavedTransactionFilter(
            context: .init(budgetID: "group-1", generation: fixture.bundle.store.budgetSessionGeneration),
            update: SavedTransactionFilterUpdate(
                filterID: "on-budget", name: "Investments",
                conditions: [RuleCondition(field: "account", operation: "offBudget", value: .null, type: "id")], join: .and
            )
        )
        #expect(fixture.rows(next.model) == ["txn", "on"])
        let afterEdit = SpendingVisit()
        await fixture.appear(afterEdit)
        #expect(fixture.rows(afterEdit.model) == ["off"])
    }

    enum Obstacle: CaseIterable {
        case noDefault, missing, deleted, unsupported, search, status, notification

        var filterID: String? {
            switch self {
            case .noDefault: nil
            case .missing, .deleted, .unsupported: "\(self)"
            case .search, .status, .notification: "on-budget"
            }
        }
    }

    @Test(arguments: Obstacle.allCases)
    func aListWithoutAUsableDefaultOrOpenedForSomethingElseStaysAsItIs(_ obstacle: Obstacle) async throws {
        let fixture = try await makeFixture(defaultFilterID: obstacle.filterID)
        let model = fixture.visit.model
        let repository = fixture.state.transactionRepository
        switch obstacle {
        case .search: _ = model.applyRoutedSearch("market", budgetID: "group-1", repository: repository)
        case .status: await model.selectFilter(.cleared, budgetID: "group-1", repository: repository)
        case .notification: await fixture.state.routeToSpendingFromNotification(budgetID: "group-1")
        case .noDefault, .missing, .deleted, .unsupported: break
        }
        let query = model.activeFeedQuery

        await fixture.appear()

        #expect(model.activeFeedQuery == query)
        #expect(model.activeSavedFilterID == nil)
        // Whatever this visit opened with, it has opened.
        fixture.visit.leave(state: fixture.state)
        await fixture.appear()
        #expect(model.activeFeedQuery == .all)
    }

    enum Interruption: CaseIterable { case userFilter, budgetSwitch, newerRead }

    @Test(arguments: Interruption.allCases)
    func aLateReadNeverReplacesNewerWorkOrReachesAnotherBudget(_ interruption: Interruption) async throws {
        let fixture = try await makeFixture(defaultFilterID: "on-budget")
        let model = fixture.visit.model
        let store = fixture.bundle.store
        let state = fixture.state
        let other = try fixtures.installCachedBudget(in: fixture.bundle, fileID: "file-2", groupID: "group-2")

        _ = try await fixtures.parkedRead(.savedFilters, on: store, read: {
            await fixture.visit.defaultFilter.open(model, state: state)
        }, whileParked: {
            switch interruption {
            case .userFilter:
                await model.selectFilter(.cleared, budgetID: "group-1", repository: state.transactionRepository)
            case .budgetSwitch:
                try #require(try await store.openCachedBudget(other))
                state.settings.selectBudget(other)
            case .newerRead:
                _ = try await store.savedFilters.refreshSavedTransactionFilters(budgetID: "group-1")
            }
        })

        #expect(model.activeSavedFilterID == (interruption == .newerRead ? "on-budget" : nil))
        #expect(model.statusFilter == (interruption == .userFilter ? .cleared : .all))
    }

    @Test func aHostReplacedWhileItOpensLeavesTheDefaultToTheNextOne() async throws {
        let fixture = try await makeFixture(defaultFilterID: "on-budget")
        let model = fixture.visit.model
        let replaced = Task { await fixture.visit.defaultFilter.open(model, state: fixture.state) }
        replaced.cancel()
        await replaced.value
        #expect(model.activeFeedQuery == .all)

        await fixture.appear()

        #expect(model.activeSavedFilterID == "on-budget")
    }
}
