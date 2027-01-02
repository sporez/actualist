import Foundation
import Testing
@testable import Actualist

/// The device's default saved filter on the Spending list.
@MainActor
struct SpendingDefaultFilterTests {
    private let fixtures = LocalFirstActualStoreTests()

    /// `txn` and `on` are in on-budget accounts, `off` is in an off-budget one. All but `txn` are cleared.
    private static let fixtureSQL = """
        CREATE TABLE transaction_filters (
            id TEXT PRIMARY KEY, name TEXT, conditions TEXT, conditions_op TEXT, tombstone INTEGER
        );
        INSERT INTO transaction_filters VALUES
            ('on-budget', 'On Budget', '[{"field":"account","op":"onBudget","value":"","type":"id"}]', 'and', 0),
            ('deleted', 'Deleted', '[{"field":"account","op":"onBudget","value":"","type":"id"}]', 'and', 1),
            ('savings', 'Savings', '[{"field":"account","op":"is","value":"savings","type":"id"}]', 'and', 0),
            ('unsupported', 'Unsupported', '[{"field":"notes","op":"hasTags","value":"trip","type":"string","customName":"Tag: trip","queryFilter":{"$and":[]}}]', 'and', 0);
        INSERT INTO transactions (id, acct, date, amount, cleared, tombstone) VALUES
            ('on', 'savings', 20260702, -200, 1, 0), ('off', 'tracking', 20260701, -300, 1, 0);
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
                conditions: SavedFilterCondition.made([.accountOnBudget(false)]), join: .and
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

        // Changed for now: a quick filter in the default's place, over every account, then other
        // conditions under its name.
        await model.selectFilter(.cleared, budgetID: "group-1", repository: repository)
        await fixture.navigateAwayAndBack()
        #expect(fixture.rows(model) == ["on", "off"])
        #expect(model.activeSavedFilterID == nil && fixture.filterToRestore() == "on-budget")
        await model.applyStructuredConditions(
            [.accountOnBudget(false)], join: .and, savedFilterID: "on-budget", budgetID: "group-1", repository: repository
        )
        await fixture.navigateAwayAndBack()
        #expect(fixture.rows(model) == ["off"])
        #expect(fixture.filterToRestore() == "on-budget")

        let database = try #require(fixture.bundle.store.database)
        let unsent = try await database.pendingLocalSyncMessageCount()
        // Those conditions are saved nowhere, so restoring asks first.
        #expect(fixture.visit.defaultFilter.restore(model, state: state) == nil)
        let question = try #require(model.filterReplacement.question(in: .list))
        #expect(fixture.rows(model) == ["off"])
        await model.filterReplacement.confirm(question.id)?.value
        #expect(fixture.rows(model) == ["txn", "on"])
        #expect(model.activeSavedFilterID == "on-budget")
        #expect(fixture.filterToRestore() == nil)
        #expect(try await database.pendingLocalSyncMessageCount() == unsent)

        // The same conditions chosen by hand are the default in all but name.
        model.changeFilters(budgetID: "group-1", repository: repository) {
            let draft = $0.draft
            $0.reset()
            $0.apply(draft)
        }
        #expect(model.activeSavedFilterID == nil)
        #expect(fixture.filterToRestore() == nil)

        await model.applyStructuredConditions(
            [], join: .and, savedFilterID: nil, budgetID: "group-1", repository: repository
        )
        await fixture.navigateAwayAndBack()
        #expect(fixture.rows(model) == ["txn", "on", "off"])
        #expect(fixture.filterToRestore() == "on-budget")

        // Forgetting the default changes nothing on screen and takes the offer away.
        await fixture.visit.defaultFilter.restore(model, state: state)?.value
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
                conditions: SavedFilterCondition.made([.accountOnBudget(false)]), join: .and
            )
        )

        // The list still shows what the filter was, so having its ID is not enough.
        await fixture.navigateAwayAndBack()
        #expect(fixture.rows(model) == ["txn", "on"])
        #expect(fixture.filterToRestore() == "on-budget")
        // The conditions the list still holds are the old ones, saved nowhere by now.
        fixture.visit.defaultFilter.restore(model, state: fixture.state)
        let question = try #require(model.filterReplacement.question(in: .list))
        #expect(question.message == "Your unsaved changes to “Investments” will be lost.")
        await model.filterReplacement.confirm(question.id)?.value
        #expect(fixture.rows(model) == ["off"])
        #expect(fixture.filterToRestore() == nil)
    }

    // MARK: - Saved Filters

    enum Showing: CaseIterable { case everything, status, deletedSavedFilter, modifiedDefault }

    /// Through the sheet's own wiring to the list. Unsaved changes are asked about first.
    @Test(arguments: Showing.allCases)
    func setAsDefaultAlsoAppliesTheFilterOverWhateverIsShown(_ showing: Showing) async throws {
        let fixture = try await makeFixture(defaultFilterID: nil)
        let (model, state) = (fixture.visit.model, fixture.state)
        await fixture.appear()
        switch showing {
        case .everything: break
        case .status: await model.selectFilter(.cleared, budgetID: "group-1", repository: state.transactionRepository)
        case .deletedSavedFilter:
            // By now its conditions are saved nowhere.
            await model.applyStructuredConditions(
                [.accountOnBudget(false)], join: .and, savedFilterID: "deleted", budgetID: "group-1",
                repository: state.transactionRepository
            )
        case .modifiedDefault:
            await model.applyStructuredConditions(
                [.accountOnBudget(false)], join: .and, savedFilterID: "on-budget", budgetID: "group-1",
                repository: state.transactionRepository
            )
        }
        let database = try #require(fixture.bundle.store.database)
        let unsent = try await database.pendingLocalSyncMessageCount()
        let presentation = SavedTransactionFiltersPresentation()
        presentation.present(viewModel: model, appState: state)
        let coordinator = try #require(presentation.coordinator)
        await coordinator.load()
        let before = model.filterSelection

        coordinator.setDefault(try #require(coordinator.filters.first { $0.id == "unsupported" }))
        #expect(presentation.isPresented && model.filterSelection == before)
        #expect(state.defaultSpendingFilterID(budgetID: "group-1") == nil)

        coordinator.setDefault(try #require(coordinator.filters.first { $0.id == "on-budget" }))
        let question = model.filterReplacement.question(in: .savedFilters)
        #expect((question != nil) == (showing == .deletedSavedFilter || showing == .modifiedDefault))
        if let question {
            #expect(presentation.isPresented && model.filterSelection == before)
            #expect(state.defaultSpendingFilterID(budgetID: "group-1") == nil)
            await model.filterReplacement.confirm(question.id)?.value
        }
        #expect(!presentation.isPresented)
        #expect(state.settingsStore.load().defaultSpendingFilterIDByBudgetID == ["group-1": "on-budget"])
        #expect(await ObservedTestState { fixture.rows(model) == ["txn", "on"] }.holds())
        #expect(model.activeSavedFilterID == "on-budget" && fixture.filterToRestore() == nil)
        #expect(try await database.pendingLocalSyncMessageCount() == unsent)
    }

    /// Actual saves a filter its query fails on. It is no default to open with, and the list does not show it.
    @Test(arguments: [(TransactionQueryNotesOperation.isEqual, "$nosuch", false), (.contains, "trip", true)])
    func savingAsDefaultReplacesTheDefaultOnlyWithAFilterThatRuns(
        _ operation: TransactionQueryNotesOperation, _ text: String, runs: Bool
    ) async throws {
        let fixture = try await makeFixture(defaultFilterID: "on-budget")
        let (model, state) = (fixture.visit.model, fixture.state)
        await fixture.appear()
        await model.applyStructuredConditions(
            [], join: .and, savedFilterID: nil, budgetID: "group-1", repository: state.transactionRepository
        )
        await model.applyStructuredConditions(
            [.notes(.init(operation: operation, text: text))], join: .and, savedFilterID: nil, budgetID: "group-1",
            repository: state.transactionRepository
        )
        let before = model.filterSelection
        let presentation = SavedTransactionFiltersPresentation()
        presentation.present(viewModel: model, appState: state)
        let sheet = try #require(presentation.coordinator)
        await sheet.load()
        sheet.nameDraft = "Typed"
        sheet.setsCreatedFilterAsDefault = true

        await sheet.saveCurrentConditions()

        let saved = try #require(sheet.filters.first { $0.name == "Typed" })
        #expect(sheet.errorMessage == nil && saved.isSupported == runs)
        #expect(state.defaultSpendingFilterID(budgetID: "group-1") == (runs ? saved.id : "on-budget"))
        #expect(model.activeSavedFilterID == (runs ? saved.id : nil))
        if runs {
            #expect(sheet.statusMessage == nil)
        } else {
            #expect(model.filterSelection == before)
            #expect(sheet.statusMessage == "Saved. “$nosuch” does not name text a transaction can be compared with, so the filter cannot be used.")
        }
    }

    @Test func aSheetOfAnEarlierOpeningChangesNothing() async throws {
        let fixture = try await makeFixture(defaultFilterID: nil)
        await fixture.appear()
        let presentation = SavedTransactionFiltersPresentation()
        presentation.present(viewModel: fixture.visit.model, appState: fixture.state)
        let coordinator = try #require(presentation.coordinator)
        await coordinator.load()
        let filter = try #require(coordinator.filters.first { $0.id == "on-budget" })
        fixture.bundle.store.closeOpenBudget()
        try #require(try await fixture.bundle.store.openCachedBudget(fixture.bundle.budget))

        coordinator.setDefault(filter)
        coordinator.apply(filter)

        #expect(fixture.state.defaultSpendingFilterID(budgetID: "group-1") == nil)
        #expect(fixture.visit.model.activeFeedQuery == .all)
    }

    enum Deletion: CaseIterable { case spendingSheet, accountSheet, elsewhere }

    /// The rows and stored conditions stay as ordinary filters. An account's sheet offers no default and
    /// still clears it.
    @Test(arguments: Deletion.allCases)
    func deletingTheDefaultKeepsTheRowsAndForgetsItEverywhere(_ deletion: Deletion) async throws {
        let fixture = try await makeFixture(defaultFilterID: "on-budget")
        let (model, state, store) = (fixture.visit.model, fixture.state, fixture.bundle.store)
        await fixture.appear()
        let before = model.filterSelection
        #expect(before.savedFilterID == "on-budget")
        switch deletion {
        case .spendingSheet, .accountSheet:
            let account = ActualAccount(id: "checking", name: "Checking", offbudget: false, closed: false)
            let presentation = SavedTransactionFiltersPresentation()
            presentation.present(
                viewModel: deletion == .spendingSheet ? model : AccountTransactionsViewModel(scope: .account(account)),
                appState: state
            )
            let sheet = try #require(presentation.coordinator)
            await sheet.load()
            await sheet.confirmDelete(try #require(sheet.filters.first { $0.id == "on-budget" }))
            #expect(state.defaultSpendingFilterID(budgetID: "group-1") == nil)
        case .elsewhere:
            _ = try await store.savedFilters.deleteSavedTransactionFilter(
                context: .init(budgetID: "group-1", generation: store.budgetSessionGeneration), filterID: "on-budget"
            )
        }
        // The root view does this for Spending when the published filters change.
        DeletedSavedFilter.forget(in: TransactionFilterContext(state), list: model)

        #expect(state.settingsStore.load().defaultSpendingFilterIDByBudgetID.isEmpty)
        #expect(model.filterSelection.savedFilterID == nil && model.filterSelection.conditions == before.conditions)
        #expect(fixture.rows(model) == ["txn", "on"])
        #expect(fixture.filterToRestore() == nil)
        let next = SpendingVisit()
        await fixture.appear(next)
        #expect(next.model.filterSelection.isEmpty)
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

    enum Interruption: CaseIterable {
        case userFilter, filterChosenAndCleared, searchTypedAndCleared, savedFilter, budgetSwitch, newerRead
        case defaultRemoved, defaultReplaced
    }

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
            // The list looks untouched again. It was not.
            case .filterChosenAndCleared:
                await model.selectFilter(.cleared, budgetID: "group-1", repository: state.transactionRepository)
                await model.selectFilter(.all, budgetID: "group-1", repository: state.transactionRepository)
            case .searchTypedAndCleared:
                model.searchTextDidChange("rent", budgetID: "group-1", repository: state.transactionRepository)
                // Clearing reads the list again, on a task of its own that must end before the store does.
                let repository = StoreKeepingRepository(store)
                model.clearSearch(budgetID: "group-1", repository: repository)
                #expect(await repository.readEnded.wait(timeout: TestWait.defaultTimeout))
            case .savedFilter:
                await model.selectSavedFilter(
                    .saved("other", [.accountOnBudget(false)]), budgetID: "group-1", repository: state.transactionRepository
                )
            case .budgetSwitch:
                try #require(try await store.openCachedBudget(other))
                state.settings.selectBudget(other)
            case .newerRead:
                _ = try await store.savedFilters.refreshSavedTransactionFilters(budgetID: "group-1")
            case .defaultRemoved: state.setDefaultSpendingFilterID(nil, budgetID: "group-1")
            case .defaultReplaced: state.setDefaultSpendingFilterID("savings", budgetID: "group-1")
            }
        })

        if interruption == .defaultRemoved || interruption == .defaultReplaced {
            #expect(model.activeFeedQuery == .all)
            #expect(fixture.filterToRestore() == (interruption == .defaultReplaced ? "savings" : nil))
        }
        #expect(model.activeSavedFilterID == (interruption == .newerRead ? "on-budget" : interruption == .savedFilter ? "other" : nil))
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

/// The store's own list reads, for a read a test starts and cannot await. The reading task holds this, and
/// so the store, until its read is over, also when the test has ended by then.
private final class StoreKeepingRepository: AccountTransactionsRecordingRepository {
    /// Open once a read has returned or thrown. It does not use the store after that.
    let readEnded = TestLatch()
    private let store: LocalFirstActualStore

    init(_ store: LocalFirstActualStore) {
        self.store = store
        super.init()
    }

    override func cachedTransactions(
        budgetID: String, scope: TransactionQueryScope, query: TransactionFeedQuery
    ) -> LoadedAccountTransactions? {
        store.transactions.cachedTransactions(budgetID: budgetID, scope: scope, query: query)
    }

    override func refreshTransactions(
        budgetID: String, scope: TransactionQueryScope, query: TransactionFeedQuery
    ) async throws {
        defer { readEnded.trip() }
        try await store.transactions.refreshTransactions(budgetID: budgetID, scope: scope, query: query)
    }
}
