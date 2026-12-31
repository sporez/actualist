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
                budgetID: state.settings.selectedBudgetID, changeRevision: nil, repository: state.transactionRepository
            )
        }

        /// Another tab or sidebar screen, then Spending again.
        func navigateAwayAndBack() async {
            visit.leave(state: state)
            await appear()
        }

        func filterToRestore() -> String? {
            visit.defaultFilter.filterToRestore(visit.model, state: state)?.id
        }

        func rows(_ model: AccountTransactionsViewModel) -> Set<String> {
            Set(model.displayState(
                budgetID: state.settings.selectedBudgetID, repository: state.transactionRepository,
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
        await fixture.navigateAwayAndBack()
        #expect(fixture.rows(model) == ["txn", "on", "off"])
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
        let usesTheDefault = [.search, .status, .notification].contains(obstacle)
        #expect(fixture.filterToRestore() == (usesTheDefault ? "on-budget" : nil))
        // Whatever this visit opened with, it has opened. Its search ends and its filters stay.
        await fixture.navigateAwayAndBack()
        #expect(model.activeFeedQuery == query.replacingText(nil))
        #expect(model.activeSavedFilterID == nil)
    }

    @Test func filtersStayAcrossNavigationAndTheDefaultCanBeRestored() async throws {
        let fixture = try await makeFixture(defaultFilterID: "on-budget")
        let model = fixture.visit.model
        let state = fixture.state
        let repository = state.transactionRepository
        await fixture.appear()

        await fixture.navigateAwayAndBack()
        #expect(fixture.rows(model) == ["txn", "on"])
        #expect(model.activeSavedFilterID == "on-budget")
        #expect(fixture.filterToRestore() == nil)

        // A search is no filter: it ends with the visit and leaves the default applied.
        model.isSearchFieldVisible = true
        model.searchTextDidChange("nothing", budgetID: "group-1", repository: repository)
        #expect(fixture.filterToRestore() == nil)
        await fixture.navigateAwayAndBack()
        #expect(model.searchText.isEmpty && !model.isSearchFieldVisible)
        #expect(fixture.rows(model) == ["txn", "on"])

        // Changed for now: a status beside the default, then other conditions under its name.
        await model.selectFilter(.uncategorized, budgetID: "group-1", repository: repository)
        await fixture.navigateAwayAndBack()
        #expect(fixture.rows(model) == ["on"])
        #expect(fixture.filterToRestore() == "on-budget")
        await model.selectFilter(.all, budgetID: "group-1", repository: repository)
        #expect(fixture.filterToRestore() == nil)
        await model.applyStructuredConditions(
            [.accountOnBudget(false)], join: .and, savedFilterID: "on-budget", budgetID: "group-1", repository: repository
        )
        await fixture.navigateAwayAndBack()
        #expect(fixture.rows(model) == ["off"])
        #expect(fixture.filterToRestore() == "on-budget")

        let database = try #require(fixture.bundle.store.database)
        let unsent = try await database.pendingLocalSyncMessageCount()
        await fixture.visit.defaultFilter.restore(model, state: state)
        #expect(fixture.rows(model) == ["txn", "on"])
        #expect(model.activeSavedFilterID == "on-budget")
        #expect(fixture.filterToRestore() == nil)
        #expect(try await database.pendingLocalSyncMessageCount() == unsent)

        // The same conditions chosen by hand are the default in all but name.
        await model.applyStructuredConditions(
            [.accountOnBudget(true)], join: .and, savedFilterID: nil, budgetID: "group-1", repository: repository
        )
        #expect(fixture.filterToRestore() == nil)

        await model.applyStructuredConditions(
            [], join: .and, savedFilterID: nil, budgetID: "group-1", repository: repository
        )
        await fixture.navigateAwayAndBack()
        #expect(fixture.rows(model) == ["txn", "on", "off"])
        #expect(fixture.filterToRestore() == "on-budget")

        // Forgetting the default changes nothing on screen and takes the offer away.
        await fixture.visit.defaultFilter.restore(model, state: state)
        state.setDefaultSpendingFilterID(nil, budgetID: "group-1")
        await fixture.navigateAwayAndBack()
        #expect(fixture.rows(model) == ["txn", "on"])
        #expect(fixture.filterToRestore() == nil)
    }

    @Test func anEditedDefaultIsOfferedAndRestoredAsItIsNow() async throws {
        let fixture = try await makeFixture(defaultFilterID: "on-budget")
        let model = fixture.visit.model
        await fixture.appear()
        #expect(fixture.filterToRestore() == nil)
        _ = try await fixture.bundle.store.savedFilters.updateSavedTransactionFilter(
            context: .init(budgetID: "group-1", generation: fixture.bundle.store.budgetSessionGeneration),
            update: SavedTransactionFilterUpdate(
                filterID: "on-budget", name: "Investments",
                conditions: [RuleCondition(field: "account", operation: "offBudget", value: .null, type: "id")], join: .and
            )
        )

        // The list still shows what the filter was, so having its ID is not enough.
        await fixture.navigateAwayAndBack()
        #expect(fixture.rows(model) == ["txn", "on"])
        #expect(fixture.filterToRestore() == "on-budget")
        await fixture.visit.defaultFilter.restore(model, state: fixture.state)
        #expect(fixture.rows(model) == ["off"])
        #expect(fixture.filterToRestore() == nil)
    }

    @Test func eachBudgetOpeningStartsWithItsOwnDefault() async throws {
        let fixture = try await makeFixture(defaultFilterID: "on-budget")
        let state = fixture.state
        let store = fixture.bundle.store
        let other = try fixtures.installCachedBudget(in: fixture.bundle, fileID: "file-2", groupID: "group-2")
        await fixture.appear()
        await fixture.visit.model.selectFilter(.uncategorized, budgetID: "group-1", repository: state.transactionRepository)
        fixture.visit.leave(state: state)

        try #require(try await store.openCachedBudget(other))
        state.settings.selectBudget(other)
        let inOther = SpendingVisit()
        await fixture.appear(inOther)
        #expect(fixture.rows(inOther.model) == ["txn", "on", "off"])
        #expect(inOther.defaultFilter.filterToRestore(inOther.model, state: state) == nil)

        try #require(try await store.openCachedBudget(fixture.bundle.budget))
        state.settings.selectBudget(fixture.bundle.budget)
        let reopened = SpendingVisit()
        await fixture.appear(reopened)
        #expect(fixture.rows(reopened.model) == ["txn", "on"])
        #expect(reopened.model.statusFilter == .all)
    }

    /// A Siri or Shortcuts search opened from another screen covers every transaction.
    @Test func aRoutedSearchFromElsewhereDropsTheFiltersKeptWhileAway() async throws {
        let fixture = try await makeFixture(defaultFilterID: "on-budget")
        let model = fixture.visit.model
        let repository = fixture.state.transactionRepository
        await fixture.appear()
        #expect(model.applyRoutedSearch("rent", budgetID: "group-1", repository: repository))
        #expect(model.activeFeedQuery == TransactionFeedQuery(text: "rent", conditions: [.accountOnBudget(true)]))

        fixture.visit.leave(state: fixture.state)
        #expect(model.applyRoutedSearch("rent", budgetID: "group-1", repository: repository))
        #expect(model.activeFeedQuery == TransactionFeedQuery(text: "rent"))
        #expect(model.activeSavedFilterID == nil)
        #expect(fixture.filterToRestore() == "on-budget")
    }

    /// Only the filtered page was read, and an alert with nothing left to review reveals no row.
    @Test(arguments: [false, true])
    func anAlertShowsTheWholeListBehindAFilter(fromAnotherScreen: Bool) async throws {
        let fixture = try await makeFixture(defaultFilterID: "on-budget")
        let state = fixture.state
        let visit = fixture.visit
        state.selectedTab = .spending
        await fixture.appear()
        #expect(fixture.rows(visit.model) == ["txn", "on"])
        if fromAnotherScreen { visit.leave(state: state) }
        await state.routeToSpendingFromNotification(budgetID: "group-1")
        if fromAnotherScreen { await fixture.appear() }

        await visit.review.update(
            .init(receipt: state.routeCoordinator.notificationReceipt, isVisible: true), model: visit.model, state: state
        ) {}

        #expect(visit.model.activeFeedQuery == .all)
        #expect(fixture.rows(visit.model) == ["txn", "on", "off"])
        #expect(fixture.filterToRestore() == "on-budget")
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
