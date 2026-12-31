import Foundation
import Testing
@testable import Actualist

@MainActor
struct AccountTransactionsViewModelReadStateTests {
    /// A saved filter's conditions, or conditions within Uncategorized.
    @Test(arguments: [false, true])
    func resizingAnAccountRestoresItsSearchAndFiltersOnce(isUncategorized: Bool) async throws {
        let handoff = AccountSearchHandoff()
        let original = AccountTransactionsViewModel(scope: .account(AccountTransactionsViewModelTests.account))
        handoff.attach(original, budgetID: "budget")
        // Both conditions store something the query does not carry.
        let saved = SavedTransactionFilter.stored(
            "saved", #"[{"field":"account","op":"onBudget","value":"a"},{"field":"account","op":"onBudget","value":"b"}]"#, join: "or"
        )
        var draft = try #require(TransactionFilterDraft(saved))
        draft.isUncategorized = isUncategorized
        original.changeFilters(budgetID: "budget", repository: AccountTransactionsRecordingRepository()) {
            if isUncategorized { $0.apply(draft) } else { $0.replace(with: .saved(saved)) }
        }
        let filters = original.filterSelection
        #expect(filters.savedFilterID == (isUncategorized ? nil : "saved"))
        let query = TransactionFeedQuery(
            status: isUncategorized ? .uncategorized : .all, text: "market", conditionsJoin: .or,
            conditions: [.accountOnBudget(true)]
        )
        original.searchText = "market"
        original.isSearchFieldVisible = true
        handoff.prepareForResize()
        // A transient destination can attach and detach before the actual replacement.
        let transient = AccountTransactionsViewModel(scope: original.scope)
        handoff.attach(transient, budgetID: "budget")
        handoff.detach(transient)
        transient.feedDidDisappear(editorIsPresented: false)
        let replacement = AccountTransactionsViewModel(scope: original.scope)
        handoff.attach(replacement, budgetID: "budget")
        handoff.detach(original)
        original.feedDidDisappear(editorIsPresented: false)
        #expect(replacement.activeFeedQuery == query && replacement.filterSelection == filters)
        #expect(replacement.isSearchFieldVisible)
        handoff.attach(transient, budgetID: "budget")
        handoff.detach(transient)
        handoff.prepareForResize()
        handoff.detach(replacement)
        replacement.feedDidDisappear(editorIsPresented: false)
        let returning = AccountTransactionsViewModel(scope: original.scope)
        handoff.attach(returning, budgetID: "budget")
        #expect(returning.activeFeedQuery == query && returning.filterSelection == filters)
        handoff.detach(returning)
        let next = AccountTransactionsViewModel(scope: .account(AccountTransactionsViewModelTests.account))
        handoff.attach(next, budgetID: "budget")
        #expect(next.activeFeedQuery == .all)
    }

    @Test func mergedFeedPagesShareOneIdentityAndMetadataPolicy() {
        let duplicate = AccountTransactionsViewModelTests.transaction(id: "duplicate")
        let current = LoadedAccountTransactions(
            transactions: [duplicate], balance: 10,
            categoryNames: ["food": "Food"], payeeNames: ["market": "Market"],
            transferPayeeIDs: ["transfer"], offBudgetAccountIDs: ["off-budget"],
            reachedEnd: false, nextOffset: 1,
            queryMetadata: TransactionQueryPageMetadata(
                totalMatchCount: 2,
                querySignature: TransactionFeedQuery.all.signature,
                matchingTransactionIDs: ["duplicate"],
                contributingTransactionIDs: ["duplicate"],
                attachedContextTransactionIDs: []
            )
        )
        let older = LoadedAccountTransactions(
            transactions: [duplicate, AccountTransactionsViewModelTests.transaction(id: "older")],
            balance: 20, categoryNames: [:], payeeNames: [:], transferPayeeIDs: [],
            offBudgetAccountIDs: [], reachedEnd: true, nextOffset: 2,
            queryMetadata: TransactionQueryPageMetadata(
                totalMatchCount: 2,
                querySignature: TransactionFeedQuery.all.signature,
                matchingTransactionIDs: ["duplicate", "older"],
                contributingTransactionIDs: ["duplicate", "older"],
                attachedContextTransactionIDs: []
            )
        )

        let merged = current.appendingPage(older)

        #expect(merged.transactions.map(\.rowID) == ["duplicate", "older"])
        // The first page's balance stays: running balances start from it.
        #expect(merged.balance == 10)
        #expect(merged.categoryNames == current.categoryNames)
        #expect(merged.payeeNames == current.payeeNames)
        #expect(merged.transferPayeeIDs == current.transferPayeeIDs)
        #expect(merged.offBudgetAccountIDs.isEmpty)
        #expect(merged.nextOffset == 2)
        #expect(merged.reachedEnd)
    }

    @Test func sameQueryRefreshReloadsTheAlreadyLoadedSearchWindow() async {
        let first = AccountTransactionsViewModelTests.loaded(
            (0..<50).map { AccountTransactionsViewModelTests.transaction(id: "first-\($0)") },
            reachedEnd: false,
            nextOffset: 50,
            totalMatchCount: 101
        )
        let second = AccountTransactionsViewModelTests.loaded(
            (0..<50).map { AccountTransactionsViewModelTests.transaction(id: "second-\($0)") },
            reachedEnd: false,
            nextOffset: 100,
            totalMatchCount: 101
        )
        let refreshedWindow = AccountTransactionsViewModelTests.loaded(
            (0..<100).map { AccountTransactionsViewModelTests.transaction(id: "refresh-\($0)") },
            reachedEnd: false,
            nextOffset: 100,
            totalMatchCount: 101
        )
        let repository = AccountTransactionsRecordingRepository(
            searchPages: ["market|all|0": first, "market|all|50": second],
            searchPagesByLimit: ["market|all|0|100": refreshedWindow]
        )
        let model = AccountTransactionsViewModel(scope: .spending, searchDelay: .zero)
        model.searchTextDidChange("market", budgetID: "budget", repository: repository)
        await repository.waitForSearch("market|all|0")
        await ObservedTestState { !model.isSearching }.wait()
        await model.loadOlder(budgetID: "budget", repository: repository)

        await model.refresh(budgetID: "budget", repository: repository, sync: {}, onChanged: {})

        let display = model.displayState(budgetID: "budget", repository: repository,
                                         pendingNewTransactionIDs: [], privacyModeEnabled: false)
        #expect(repository.searchRequests == ["market|all|0", "market|all|50", "market|all|0"])
        #expect(repository.searchLimits == [50, 50, 100])
        #expect(display.transactionCount == 100)
        #expect(display.groups.flatMap(\.rows).first?.id == "refresh-0")
    }

    @Test func failedSameQueryRefreshKeepsCachedWindowAndReportsNonblockingError() async {
        let first = AccountTransactionsViewModelTests.loaded(
            (0..<50).map { AccountTransactionsViewModelTests.transaction(id: "first-\($0)") },
            reachedEnd: false,
            nextOffset: 50,
            totalMatchCount: 101
        )
        let second = AccountTransactionsViewModelTests.loaded(
            (0..<50).map { AccountTransactionsViewModelTests.transaction(id: "second-\($0)") },
            reachedEnd: false,
            nextOffset: 100,
            totalMatchCount: 101
        )
        let repository = AccountTransactionsRecordingRepository(
            searchPages: ["market|all|0": first, "market|all|50": second],
            searchErrorsByLimit: ["market|all|0|100"]
        )
        let model = AccountTransactionsViewModel(scope: .spending, searchDelay: .zero)
        model.searchTextDidChange("market", budgetID: "budget", repository: repository)
        await repository.waitForSearch("market|all|0")
        await ObservedTestState { !model.isSearching }.wait()
        await model.loadOlder(budgetID: "budget", repository: repository)

        await model.refresh(budgetID: "budget", repository: repository, sync: {}, onChanged: {})

        let display = model.displayState(budgetID: "budget", repository: repository,
                                         pendingNewTransactionIDs: [], privacyModeEnabled: false)
        #expect(display.transactionCount == 100)
        #expect(display.groups.flatMap(\.rows).first?.id == "first-0")
        #expect(model.searchErrorMessage?.contains("Could not refresh all search results") == true)
        #expect(!model.isSearchLoading(budgetID: "budget"))
    }

    @Test func firstSearchReportsOnlySearchLoadingNotFeedLoading() async {
        let repository = AccountTransactionsRecordingRepository(suspendsSearches: true)
        let model = AccountTransactionsViewModel(scope: .spending, searchDelay: .zero)
        model.searchTextDidChange("market", budgetID: "budget", repository: repository)
        #expect(model.isSearchLoading(budgetID: "budget"))
        #expect(!model.isLoading)

        await repository.waitForSearch("market|all|0")
        #expect(model.isSearchLoading(budgetID: "budget"))
        #expect(!model.isLoading)

        await repository.finishSearch("market", with: AccountTransactionsViewModelTests.loaded([
            AccountTransactionsViewModelTests.transaction(id: "result")
        ]))
        await ObservedTestState { !model.isSearching }.wait()
        #expect(!model.isSearchLoading(budgetID: "budget"))
        #expect(!model.isLoading)
    }

    @Test func cancelledSearchDiscardsLateCompletionAndResumesAfterEditorReturn() async {
        let repository = AccountTransactionsRecordingRepository(suspendsSearches: true)
        let model = AccountTransactionsViewModel(scope: .spending, searchDelay: .zero)
        model.searchTextDidChange("market", budgetID: "budget", repository: repository)
        await repository.waitForSearch("market|all|0")

        model.feedDidDisappear(editorIsPresented: true)
        #expect(!model.isSearchLoading(budgetID: "budget"))
        await repository.finishSearch("market", with: AccountTransactionsViewModelTests.loaded([
            AccountTransactionsViewModelTests.transaction(id: "cancelled-result")
        ]))
        await Task.yield()

        let cancelledDisplay = model.displayState(budgetID: "budget", repository: repository,
                                                 pendingNewTransactionIDs: [], privacyModeEnabled: false)
        #expect(cancelledDisplay.transactionCount == 0)
        model.editorPresentationChanged(editorDismissed: true, budgetID: "budget", repository: repository)
        await repository.waitForSearch("market|all|0", occurrence: 2)
        await repository.finishSearch("market", with: AccountTransactionsViewModelTests.loaded([
            AccountTransactionsViewModelTests.transaction(id: "resumed-result")
        ]))
        await ObservedTestState { !model.isSearching }.wait()

        let resumed = model.displayState(budgetID: "budget", repository: repository,
                                         pendingNewTransactionIDs: [], privacyModeEnabled: false)
        #expect(resumed.groups.flatMap(\.rows).map(\.id) == ["resumed-result"])
    }

    @Test func staleFilterLoadCompletionCannotReplaceNewFilterState() async {
        let all = AccountTransactionsViewModelTests.loaded([
            AccountTransactionsViewModelTests.transaction(id: "all")
        ])
        let repository = AccountTransactionsRecordingRepository(
            filterSnapshots: [
                .all: all,
                .uncleared: AccountTransactionsViewModelTests.loaded([
                    AccountTransactionsViewModelTests.transaction(id: "uncleared")
                ]),
                .cleared: AccountTransactionsViewModelTests.loaded([
                    AccountTransactionsViewModelTests.transaction(id: "cleared")
                ]),
            ],
            suspendsRefreshFilters: [.uncleared, .cleared]
        )
        let model = AccountTransactionsViewModel(scope: .account(AccountTransactionsViewModelTests.account))
        await model.loadLocal(budgetID: "budget", repository: repository)
        let staleLoad = Task {
            await model.selectFilter(.uncleared, budgetID: "budget", repository: repository)
        }
        await repository.waitForRefresh(.uncleared)
        let currentLoad = Task {
            await model.selectFilter(.cleared, budgetID: "budget", repository: repository)
        }
        await repository.waitForRefresh(.cleared)

        await repository.finishRefresh(.cleared)
        await currentLoad.value
        await repository.finishRefresh(.uncleared)
        await staleLoad.value

        let display = model.displayState(budgetID: "budget", repository: repository,
                                         pendingNewTransactionIDs: [], privacyModeEnabled: false)
        #expect(model.statusFilter == .cleared)
        #expect(display.groups.flatMap(\.rows).map(\.id) == ["cleared"])
    }

    /// The read of a changed filter or an ended search starts on a later turn than the change.
    @Test(arguments: [true, false])
    func aQueuedReadNeverEndsASearchStartedAfterIt(filterChanged: Bool) async {
        let found = AccountTransactionsViewModelTests.loaded([AccountTransactionsViewModelTests.transaction(id: "found")])
        let repository = AccountTransactionsRecordingRepository(
            searchPages: ["market|cleared|0": found, "market|all|0": found]
        )
        let model = AccountTransactionsViewModel(scope: .spending, searchDelay: .zero)
        var older: Task<Void, Never>?
        if filterChanged {
            older = model.changeFilters(budgetID: "budget", repository: repository) { $0.replace(with: .preset(.cleared)) }
            #expect(older != nil)
        } else {
            model.clearSearch(budgetID: "budget", repository: repository)
        }
        model.searchTextDidChange("market", budgetID: "budget", repository: repository)
        await older?.value

        #expect(await ObservedTestState {
            model.displayState(budgetID: "budget", repository: repository, pendingNewTransactionIDs: [], privacyModeEnabled: false)
                .groups.flatMap(\.rows).map(\.id) == ["found"]
        }.holds())
        #expect(!model.isSearching && model.errorMessage == nil)
        #expect(repository.refreshFilters.isEmpty)
    }

    @Test func categoryScopeLoadOlderLeavesNoLoadingOlderPhaseWhenPageIsNotAtEnd() async {
        let unfinished = AccountTransactionsViewModelTests.loaded(
            [AccountTransactionsViewModelTests.transaction(id: "category-row", category: "food")],
            reachedEnd: false,
            nextOffset: 1,
            totalMatchCount: 2
        )
        let repository = AccountTransactionsRecordingRepository(categorySnapshot: unfinished)
        let model = AccountTransactionsViewModel(scope: .category(AccountTransactionsViewModelTests.categoryDetails))

        await model.loadOlder(budgetID: "budget", repository: repository)

        #expect(!model.isLoadingOlder)
        #expect(repository.olderLoadCalls.isEmpty)
    }

    @Test func displayStateIsProjectedOncePerChangedInput() {
        let cached = AccountTransactionsViewModelTests.loaded([
            AccountTransactionsViewModelTests.transaction(id: "one"),
            AccountTransactionsViewModelTests.transaction(id: "two"),
        ])
        let repository = AccountTransactionsRecordingRepository(accountSnapshot: cached)
        let model = AccountTransactionsViewModel(scope: .account(AccountTransactionsViewModelTests.account))
        func render(pending: Set<String> = [], privacy: Bool = false) -> AccountTransactionsDisplayState {
            model.displayState(
                budgetID: "budget", repository: repository,
                pendingNewTransactionIDs: pending, privacyModeEnabled: privacy
            )
        }

        let first = render()
        for _ in 0..<4 { #expect(render() == first) }
        #expect(model.displayProjectionCount == 1, "five identical renders projected more than once")

        #expect(render(pending: ["one"]).groups.first?.rows.first?.isNew == true)
        #expect(model.displayProjectionCount == 2)
        _ = render(pending: ["one"], privacy: true)
        #expect(model.displayProjectionCount == 3)
        _ = render(pending: ["one"], privacy: true)
        #expect(model.displayProjectionCount == 3)
    }

    @Test func routedSearchRunsThroughTheSearchPathAndIgnoresEmptyQueries() async {
        let repository = AccountTransactionsRecordingRepository(suspendsSearches: true)
        let model = AccountTransactionsViewModel(scope: .spending, searchDelay: .zero)

        #expect(!model.applyRoutedSearch("   ", budgetID: "budget", repository: repository))
        #expect(model.searchText.isEmpty)
        #expect(!model.applyRoutedSearch("market", budgetID: nil, repository: repository))

        #expect(model.applyRoutedSearch(" market ", budgetID: "budget", repository: repository))
        #expect(model.searchText == "market")
        await repository.waitForSearch("market|all|0")
        await repository.finishSearch("market", with: AccountTransactionsViewModelTests.loaded([
            AccountTransactionsViewModelTests.transaction(id: "routed")
        ]))
        await ObservedTestState { !model.isSearching }.wait()
        let display = model.displayState(budgetID: "budget", repository: repository,
                                         pendingNewTransactionIDs: [], privacyModeEnabled: false)
        #expect(display.groups.flatMap(\.rows).map(\.id) == ["routed"])
    }
}
