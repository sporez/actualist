import Foundation
import Observation

struct PendingNewTransactionReviewIntent: Equatable, Sendable {
    let sessionGeneration: Int
    let budgetID: String
    let accountID: String?
    let transactionIDs: Set<String>
    /// Reviews only the IDs this Spending filter still hides.
    var hiddenBy: TransactionFeedQuery?
}

/// Account screens own separate models in the two shells. Carry only their
/// current search through a resize, never a pending edit or a read task.
@MainActor
@Observable
final class AccountSearchHandoff {
    // A NavigationSplitView can mount transient destinations before the final host.
    private struct Host { weak var model: AccountTransactionsViewModel? }
    @ObservationIgnored private var hosts: [Host] = []
    private var pending: (account: String, query: TransactionFeedQuery, text: String, savedID: String?, fieldVisible: Bool)?

    func prepareForResize() {
        pending = nil
        guard let visible = hosts.last?.model, let account = visible.scope.account, visible.activeFeedQuery != .all else { return }
        pending = (account.id, visible.activeFeedQuery, visible.searchText, visible.activeSavedFilterID, visible.isSearchFieldVisible)
    }

    func attach(_ model: AccountTransactionsViewModel, budgetID: String?) {
        guard let account = model.scope.account else { return }
        detach(model)
        if pending == nil, hosts.last?.model?.scope.account?.id == account.id {
            prepareForResize()
        }
        hosts.append(Host(model: model))
        defer { pending = nil }
        guard let pending, account.id == pending.account, let budgetID else { return }
        model.isSearchFieldVisible = pending.fieldVisible
        model.restoreSearch(pending.query, text: pending.text, savedID: pending.savedID, budgetID: budgetID)
    }

    func detach(_ model: AccountTransactionsViewModel) {
        hosts.removeAll { $0.model == nil || $0.model === model }
    }
}

@MainActor
@Observable
final class AccountTransactionsViewModel {
    private let initialScope: TransactionFeedScope
    private let categoryModel: CategoryMonthDetailsViewModel?
    var scope: TransactionFeedScope {
        if let categoryModel { return .category(categoryModel.details) }
        return initialScope
    }

    var isLoading: Bool { readSession.isLoading || deletingTransactionID != nil }
    var isSearchFieldVisible = false
    var searchText = ""
    private let readSession: TransactionFeedReadSession
    var isLoadingOlder: Bool { readSession.isLoadingOlder }
    var isSearching: Bool {
        readSession.state.identity?.searchText != nil
            && (readSession.state.phase == .debouncing || readSession.state.phase == .loading)
    }
    /// Category search uses the ordinary feed's loading and retry rows until
    /// it has a complete snapshot to filter.
    func showsSearchFooter(hasLoadedSnapshot: Bool) -> Bool {
        isSearchActive && (!scope.isCategory || hasLoadedSnapshot)
    }

    func isSearchLoading(budgetID: String?) -> Bool {
        guard !scope.isCategory, let identity = readIdentity(budgetID: budgetID) else { return false }
        return readSession.isSearchLoading(identity)
    }
    var searchErrorMessage: String? {
        guard let identity = readSession.state.identity, identity.searchText != nil else { return nil }
        return readSession.loadError(for: identity)
    }
    var loadErrorMessage: String? {
        guard let identity = readSession.state.identity, identity.searchText == nil else { return nil }
        return readSession.loadError(for: identity)
    }
    private(set) var errorMessage: String?
    var deletePresentation: TransactionDeletePresentation?
    private(set) var deletingTransactionID: String?
    private(set) var deleteIntentFeedback = 0
    private(set) var deleteSuccessFeedback = 0
    private(set) var isUpdatingRunningBalance = false
    /// The saved filter the structured conditions came from, kept while they are edited.
    private(set) var activeSavedFilterID: String?

    @ObservationIgnored private var deleteRequestGeneration = OperationGeneration()
    @ObservationIgnored private var runningBalanceGeneration = OperationGeneration()
    @ObservationIgnored private var displayMemo = AccountTransactionDisplayMemo()
    var displayProjectionCount: Int { displayMemo.projectionCount }
    @ObservationIgnored private var changes = BudgetChangeCursor()
    /// Between `feedDidAppear` and `feedDidDisappear`. A hidden feed follows
    /// no change; it catches up when it appears.
    @ObservationIgnored private var isShown = false

    /// The feeds the screen shows from the store, which also hold the account
    /// rows a reconciliation reads.
    static let followedCaches: Set<BudgetCache> = [.transactionFeeds, .categoryFeeds]

    init(
        scope: TransactionFeedScope,
        categoryModel: CategoryMonthDetailsViewModel? = nil,
        searchDelay: Duration = .milliseconds(250)
    ) {
        self.initialScope = scope
        self.categoryModel = categoryModel
        self.readSession = TransactionFeedReadSession(searchDelay: searchDelay)
    }

    var statusFilter: TransactionStatusFilter { readSession.statusFilter }

    func selectFilter(_ filter: TransactionStatusFilter, budgetID: String?,
                      repository: any TransactionRepositoryProtocol) async {
        guard let budgetID, readSession.acceptsBudget(budgetID) else { return }
        let query = activeFeedQuery.replacingStatus(filter)
        let identity = TransactionFeedReadSession.Identity(
            budgetID: budgetID, scope: scope.queryScope, query: query
        )
        guard let selected = readSession.select(filter, identity: identity) else { return }
        errorMessage = nil
        if selected.searchText != nil {
            readSession.startSearch(selected, scope: scope, repository: repository, debounced: false)
        } else {
            await loadLocal(selected, repository: repository)
        }
    }

    fileprivate func restoreSearch(_ query: TransactionFeedQuery, text: String, savedID: String?, budgetID: String) {
        searchText = text
        activeSavedFilterID = savedID
        readSession.activate(.init(budgetID: budgetID, scope: scope.queryScope, query: query))
    }

    /// Starts the list on a saved filter. The feed reads it as it appears, so no unfiltered page loads first.
    func open(with filter: SavedTransactionFilter, budgetID: String) {
        guard filter.isSupported, let conditions = filter.queryConditions, let join = filter.queryJoin,
              readSession.acceptsBudget(budgetID) else { return }
        let query = TransactionFeedQuery(conditionsJoin: join, conditions: conditions)
        restoreSearch(query, text: "", savedID: filter.id, budgetID: budgetID)
    }

    func resetFeedSelection() {
        isSearchFieldVisible = false
        readSession.cancelAndReset()
        activeSavedFilterID = nil
        searchText = ""
    }

    var trimmedSearchText: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isSearchActive: Bool {
        !trimmedSearchText.isEmpty
    }

    private var activeSearchText: String? {
        guard isSearchActive, !scope.isCategory else { return nil }
        return trimmedSearchText
    }

    var activeFeedQuery: TransactionFeedQuery {
        readSession.query.replacingText(activeSearchText)
    }

    private func readIdentity(budgetID: String?) -> TransactionFeedReadSession.Identity? {
        guard let budgetID else { return nil }
        return readSession.identity(
            budgetID: budgetID,
            scope: scope.queryScope,
            query: activeFeedQuery
        )
    }

    func displayState(
        budgetID: String?,
        repository: any TransactionRepositoryProtocol,
        pendingNewTransactionIDs: Set<String>,
        privacyModeEnabled: Bool,
        currency: BudgetCurrency = .usd,
        supportsScheduleAuthoring: Bool = true
    ) -> AccountTransactionsDisplayState {
        displayMemo.displayState(for: projection(
            budgetID: budgetID,
            repository: repository,
            pendingNewTransactionIDs: pendingNewTransactionIDs,
            privacyModeEnabled: privacyModeEnabled,
            currency: currency,
            supportsScheduleAuthoring: supportsScheduleAuthoring
        ))
    }

    /// The register as its screen shows it now. The feed's body and a Full
    /// Page screenshot both read this, so they cannot disagree.
    func displayState(
        in appState: AppState,
        visit: NotificationTransactionVisit,
        currency: BudgetCurrency
    ) -> AccountTransactionsDisplayState {
        let budgetID = appState.settings.selectedBudgetID
        // Unknown (schedules not loaded yet) keeps the Convert to Schedule entry
        // available; the write path's failure message remains the backstop.
        let supportsScheduleAuthoring = budgetID.flatMap {
            appState.localFirstStore.schedules.cachedSchedules(budgetID: $0)?.supportsAuthoring
        } ?? true
        return displayState(
            budgetID: budgetID,
            repository: appState.transactionRepository,
            pendingNewTransactionIDs: visit.highlights(pending: pendingNewTransactionIDs(in: appState), state: appState),
            privacyModeEnabled: appState.settings.randomizedDisplayValuesEnabled,
            currency: currency,
            supportsScheduleAuthoring: supportsScheduleAuthoring
        )
    }

    func pendingNewTransactionIDs(in appState: AppState) -> Set<String> {
        guard let budgetID = appState.settings.selectedBudgetID else { return [] }
        if let account = scope.account {
            return appState.pendingNewTransactionIDs(budgetID: budgetID, accountID: account.id)
        }
        return appState.pendingNewTransactionIDs(budgetID: budgetID)
    }

    func transactionBatchFeedContext(
        budgetID: String?,
        sessionGeneration: Int,
        repository: any TransactionRepositoryProtocol
    ) -> TransactionSelectionContext? {
        guard let queryScope = scope.queryScope,
              let budgetID,
              let identity = readIdentity(budgetID: budgetID),
              activeCachedSnapshot(identity, repository: repository) != nil else { return nil }
        return TransactionSelectionContext(
            budgetID: budgetID,
            sessionGeneration: sessionGeneration,
            scope: queryScope,
            querySignature: identity.query.signature
        )
    }

    func showCreateEditor(using appState: AppState, presenter: RootTransactionEditorPresenter) {
        presenter.present(using: appState, account: scope.account, categoryName: scope.prefilledCategoryName)
    }

    func showEditor(for transaction: ActualTransaction, using appState: AppState, presenter: RootTransactionEditorPresenter) {
        let request = projection(
            budgetID: appState.settings.selectedBudgetID,
            repository: appState.transactionRepository
        ).editorPresentation(for: transaction)
        presenter.present(using: appState, request: request, account: scope.account, categoryName: scope.prefilledCategoryName)
    }

    func resetDeleteReview() {
        deleteRequestGeneration.begin()
        deletePresentation = nil
    }

    func requestDelete(
        _ transaction: ActualTransaction,
        budgetID: String?,
        repository: any TransactionRepositoryProtocol,
        reconciliationRepository: any AccountReconciliationRepositoryProtocol,
        context: TransactionSelectionContext? = nil
    ) async {
        guard let transactionID = transaction.id else {
            errorMessage = "This transaction cannot be deleted because it is incomplete."
            return
        }

        deleteIntentFeedback += 1
        let requestGeneration = deleteRequestGeneration.begin()
        do {
            let review: ReconciledTransactionMutationReview? = if let budgetID {
                try await reconciliationRepository.reconciledMutationReview(
                    budgetID: budgetID,
                    transactionID: transactionID
                )
            } else {
                nil
            }
            guard deleteRequestGeneration.isCurrent(requestGeneration, requiringNotCancelled: false) else { return }
            deletePresentation = projection(
                budgetID: budgetID,
                repository: repository
            ).deletePresentation(for: transaction, reconciliationReview: review)
            deletePresentation?.context = context
            errorMessage = nil
        } catch {
            guard deleteRequestGeneration.isCurrent(requestGeneration, requiringNotCancelled: false) else { return }
            errorMessage = error.userFacingMessage
        }
    }

    func confirmDelete(
        _ review: TransactionDeletePresentation,
        currentContext: TransactionSelectionContext?,
        repository: any TransactionRepositoryProtocol,
        onChanged: @MainActor () -> Void
    ) async {
        guard let currentContext, review.context == currentContext else { return }
        await delete(
            review.transaction, budgetID: currentContext.budgetID, repository: repository,
            reconciliationAuthorization: review.reconciliationAuthorization, context: currentContext,
            onChanged: onChanged
        )
    }

    @discardableResult
    func delete(
        _ transaction: ActualTransaction,
        budgetID: String?,
        repository: any TransactionRepositoryProtocol,
        reconciliationAuthorization: ReconciledTransactionMutationAuthorization? = nil,
        context: TransactionSelectionContext? = nil,
        onChanged: @MainActor () -> Void
    ) async -> Bool {
        guard let budgetID, deletingTransactionID == nil else {
            return false
        }

        let requestGeneration = deleteRequestGeneration.begin()
        deletingTransactionID = transaction.rowID
        errorMessage = nil
        defer {
            deletingTransactionID = nil
        }

        do {
            _ = try await repository.deleteTransactionAndRefresh(
                transaction,
                budgetID: budgetID,
                reconciliationAuthorization: reconciliationAuthorization
            ) {}
            // The delete has committed: it is reported as done before the
            // category follow-up, which is best-effort.
            onChanged()
            deleteSuccessFeedback += 1
            deletePresentation = nil
            if case .category(let details) = scope {
                do {
                    try await repository.refreshCategoryTransactions(
                        budgetID: budgetID,
                        categoryID: details.category.id,
                        month: details.month
                    )
                } catch {
                    errorMessage = error.userFacingMessage
                }
            }
            return true
        } catch {
            guard deleteRequestGeneration.isCurrent(requestGeneration, requiringNotCancelled: false) else { return false }
            if case .confirmationRequired(let review) = error as? ReconciledTransactionMutationError {
                deletePresentation = projection(
                    budgetID: budgetID,
                    repository: repository
                ).deletePresentation(for: transaction, reconciliationReview: review)
                deletePresentation?.context = context
                errorMessage = nil
            } else {
                errorMessage = error.userFacingMessage
            }
            return false
        }
    }

    /// The store's cache refresh publishes the new setting, so no reload here.
    /// A result for a budget no longer shown is ignored.
    func setRunningBalance(
        _ enabled: Bool,
        budgetID: String?,
        repository: any TransactionRepositoryProtocol
    ) async {
        guard let budgetID, let accountID = scope.account?.id, !isUpdatingRunningBalance else { return }
        let generation = runningBalanceGeneration.begin()
        isUpdatingRunningBalance = true
        errorMessage = nil
        do {
            try await repository.setShowsRunningBalance(
                budgetID: budgetID, accountID: accountID, enabled: enabled
            )
            if runningBalanceGeneration.isCurrent(generation, requiringNotCancelled: false) { isUpdatingRunningBalance = false }
        } catch {
            guard runningBalanceGeneration.isCurrent(generation, requiringNotCancelled: false) else { return }
            isUpdatingRunningBalance = false
            errorMessage = error.userFacingMessage
        }
    }

    func loadLocal(
        budgetID: String?,
        repository: any TransactionRepositoryProtocol
    ) async {
        guard let budgetID, readSession.acceptsBudget(budgetID),
              let identity = readIdentity(budgetID: budgetID) else { return }
        if identity.searchText != nil {
            await readSession.refreshSearch(identity, scope: scope, repository: repository)
        } else {
            await loadLocal(identity, repository: repository)
        }
    }

    private func loadLocal(
        _ identity: TransactionFeedReadSession.Identity,
        repository: any TransactionRepositoryProtocol
    ) async {
        guard readSession.acceptsBudget(identity.budgetID) else { return }
        let hadLoadedSnapshot = cachedSnapshot(identity, repository: repository) != nil
        errorMessage = nil
        let requestID = readSession.beginLocalRead(identity, hasCachedPage: hadLoadedSnapshot)

        do {
            try await refreshSnapshot(identity, repository: repository)
            readSession.finish(requestID, identity: identity)
        } catch {
            readSession.fail(requestID, identity: identity, error: error)
        }
    }

    func refresh(
        budgetID: String?,
        repository: any TransactionRepositoryProtocol,
        sync: @MainActor () async -> Void,
        onChanged: @MainActor () -> Void
    ) async {
        guard budgetID != nil else {
            return
        }
        await sync()
        guard let budgetID, readSession.acceptsBudget(budgetID) else { return }
        await loadLocal(budgetID: budgetID, repository: repository)
        onChanged()
    }

    func budgetDidChange(to budgetID: String?, repository: any TransactionRepositoryProtocol) async {
        guard let budgetID else {
            resetFeedSelection()
            return
        }
        searchText = ""
        let identity = readSession.resetBudget(to: budgetID, scope: scope.queryScope)
        errorMessage = nil
        runningBalanceGeneration.begin()
        isUpdatingRunningBalance = false
        await loadLocal(identity, repository: repository)
    }

    /// The store keeps every page it holds fresh, so a page it still holds
    /// shows again without a read; only a page it does not hold is read.
    func feedDidAppear(
        budgetID: String?,
        changeRevision: UInt64?,
        repository: any TransactionRepositoryProtocol
    ) async {
        isShown = true
        changes.readStarting(latest: changeRevision ?? 0)
        guard let budgetID, readSession.acceptsBudget(budgetID),
              let identity = readIdentity(budgetID: budgetID) else { return }
        if identity.searchText == nil, cachedSnapshot(identity, repository: repository) != nil {
            readSession.finish(readSession.beginLocalRead(identity, hasCachedPage: true), identity: identity)
            return
        }
        await loadLocal(budgetID: budgetID, repository: repository)
    }

    /// Follows a change while the feed shows. The page it shows from the
    /// store is already fresh, so only a search result, which the feed keeps
    /// itself, or a page the store no longer holds is read again. Returns
    /// whether the change was new to the feed.
    func followChange(
        _ revision: UInt64?,
        budgetID: String?,
        repository: any TransactionRepositoryProtocol
    ) async -> Bool {
        guard isShown, changes.isStale(revision) else { return false }
        changes.readStarting(latest: revision ?? 0)
        guard let budgetID, readSession.acceptsBudget(budgetID),
              let identity = readIdentity(budgetID: budgetID) else { return true }
        if identity.searchText != nil {
            await readSession.refreshSearch(identity, scope: scope, repository: repository)
        } else if cachedSnapshot(identity, repository: repository) == nil {
            await loadLocal(identity, repository: repository)
        }
        return true
    }

    func feedDidDisappear(editorIsPresented: Bool) {
        isShown = false
        if editorIsPresented {
            readSession.cancelCurrentRequest()
        } else {
            resetFeedSelection()
        }
    }

    /// Another screen replaces Spending: the search ends as it always does, and the filters stay.
    func feedDidLeaveKeepingFilters() {
        isShown = false
        isSearchFieldVisible = false
        searchText = ""
        readSession.suspendKeepingFilters()
    }

    /// Loads the whole list once an alert has replaced a filter, whose page may be the only one read.
    /// A feed still to appear loads it itself.
    func loadUnfilteredIfNeeded(budgetID: String, repository: any TransactionRepositoryProtocol) async {
        guard isShown, activeFeedQuery == .all, !isLoading,
              let identity = readIdentity(budgetID: budgetID),
              cachedSnapshot(identity, repository: repository) == nil else { return }
        await loadLocal(identity, repository: repository)
    }

    func editorPresentationChanged(
        editorDismissed: Bool,
        budgetID: String?,
        repository: any TransactionRepositoryProtocol
    ) {
        guard editorDismissed, let budgetID, readSession.acceptsBudget(budgetID),
              let identity = readIdentity(budgetID: budgetID),
              readSession.state.phase == .cancelled else { return }
        if identity.searchText != nil {
            readSession.startSearch(identity, scope: scope, repository: repository, debounced: false)
        } else {
            Task { await loadLocal(identity, repository: repository) }
        }
    }

    func searchTextDidChange(_ value: String, budgetID: String?, repository: any TransactionRepositoryProtocol) {
        guard let budgetID, readSession.acceptsBudget(budgetID) else { return }
        searchText = value
        guard let identity = readIdentity(budgetID: budgetID) else { return }
        readSession.activate(identity)
        if identity.searchText != nil {
            readSession.startSearch(identity, scope: scope, repository: repository, debounced: true)
        } else if cachedSnapshot(identity, repository: repository) == nil {
            Task { await loadLocal(identity, repository: repository) }
        }
    }

    /// Applies a routed (Siri/Shortcuts) query through the normal search path.
    /// Returns whether a search started, so the view can reveal its field.
    /// Opened from another screen it covers every transaction, not only what the kept filters show.
    func applyRoutedSearch(
        _ query: String,
        budgetID: String?,
        repository: any TransactionRepositoryProtocol
    ) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let budgetID, readSession.acceptsBudget(budgetID) else { return false }
        if !isShown { resetFeedSelection() }
        searchTextDidChange(trimmed, budgetID: budgetID, repository: repository)
        return true
    }

    func loadOlder(
        budgetID: String?,
        repository: any TransactionRepositoryProtocol
    ) async {
        guard let budgetID, readSession.acceptsBudget(budgetID),
              let identity = readIdentity(budgetID: budgetID),
              let loaded = activeCachedSnapshot(identity, repository: repository),
              !loaded.reachedEnd,
              !isLoadingOlder else {
            return
        }

        if identity.searchText != nil {
            await readSession.loadOlderSearch(identity, scope: scope, repository: repository)
            return
        }
        guard !isLoading else { return }
        // Category pages always report `reachedEnd`; return before any phase change.
        guard let olderScope = scope.queryScope else { return }
        let requestID = readSession.beginOlderLocal(identity)

        do {
            try await repository.loadOlderTransactions(
                budgetID: identity.budgetID,
                scope: olderScope,
                query: identity.query
            )
            readSession.finish(requestID, identity: identity)
        } catch {
            readSession.fail(requestID, identity: identity, error: error)
        }
    }

    func clearSearch(budgetID: String?, repository: any TransactionRepositoryProtocol) {
        guard let budgetID, readSession.acceptsBudget(budgetID) else {
            searchText = ""
            readSession.cancelCurrentRequest()
            return
        }
        searchText = ""
        guard let identity = readIdentity(budgetID: budgetID) else { return }
        readSession.activate(identity)
        if cachedSnapshot(identity, repository: repository) == nil {
            Task { await loadLocal(identity, repository: repository) }
        }
    }

    func retrySearch(budgetID: String?, repository: any TransactionRepositoryProtocol) {
        guard let budgetID, readSession.acceptsBudget(budgetID),
              let identity = readIdentity(budgetID: budgetID), identity.searchText != nil else { return }
        readSession.startSearch(identity, scope: scope, repository: repository, debounced: false)
    }

    func selectSavedFilter(
        _ filter: SavedTransactionFilter,
        budgetID: String?,
        repository: any TransactionRepositoryProtocol
    ) async {
        guard let conditions = filter.queryConditions, let join = filter.queryJoin else { return }
        let query = TransactionFeedQuery(
            status: .all, text: activeSearchText, conditionsJoin: join, conditions: conditions
        )
        await applyFilterQuery(query, savedFilterID: filter.id, budgetID: budgetID, repository: repository)
    }

    func applyStructuredConditions(
        _ conditions: [TransactionQueryCondition],
        join: TransactionQueryJoin,
        savedFilterID: String?,
        budgetID: String?,
        repository: any TransactionRepositoryProtocol
    ) async {
        let query = activeFeedQuery.replacingConditions(join: join, conditions: conditions)
        await applyFilterQuery(query, savedFilterID: savedFilterID, budgetID: budgetID, repository: repository)
    }

    private func applyFilterQuery(
        _ query: TransactionFeedQuery,
        savedFilterID: String?,
        budgetID: String?,
        repository: any TransactionRepositoryProtocol
    ) async {
        guard !scope.isCategory,
              let budgetID,
              readSession.acceptsBudget(budgetID) else { return }
        activeSavedFilterID = query.hasStructuredConditions ? savedFilterID : nil
        let identity = TransactionFeedReadSession.Identity(
            budgetID: budgetID,
            scope: scope.queryScope,
            query: query
        )
        readSession.activate(identity)
        errorMessage = nil
        if identity.searchText != nil {
            readSession.startSearch(identity, scope: scope, repository: repository, debounced: false)
        } else {
            await loadLocal(identity, repository: repository)
        }
    }

    func pendingNewTransactionReviewIntent(
        sessionGeneration: Int,
        budgetID: String?,
        pendingTransactionIDs: Set<String>
    ) -> PendingNewTransactionReviewIntent? {
        guard let budgetID, !pendingTransactionIDs.isEmpty else { return nil }
        return PendingNewTransactionReviewIntent(
            sessionGeneration: sessionGeneration,
            budgetID: budgetID,
            accountID: scope.account?.id,
            transactionIDs: pendingTransactionIDs
        )
    }

    func reviewPendingNewTransactions(
        _ intent: PendingNewTransactionReviewIntent?,
        review: @MainActor (PendingNewTransactionReviewIntent) async -> Void
    ) async {
        guard let intent else { return }
        await review(intent)
    }

    private func refreshSnapshot(
        _ identity: TransactionFeedReadSession.Identity,
        repository: any TransactionRepositoryProtocol
    ) async throws {
        if let queryScope = scope.queryScope {
            try await repository.refreshTransactions(
                budgetID: identity.budgetID, scope: queryScope, query: identity.query
            )
        } else if case .category(let details) = scope {
            try await repository.refreshCategoryTransactions(
                budgetID: identity.budgetID, categoryID: details.category.id, month: details.month
            )
        }
    }

    private func cachedSnapshot(
        _ identity: TransactionFeedReadSession.Identity,
        repository: any TransactionRepositoryProtocol
    ) -> LoadedAccountTransactions? {
        if let queryScope = scope.queryScope {
            return repository.cachedTransactions(
                budgetID: identity.budgetID, scope: queryScope, query: identity.query
            )
        }
        guard case .category(let details) = scope else { return nil }
        return repository.cachedCategoryTransactions(
            budgetID: identity.budgetID, categoryID: details.category.id, month: details.month
        )
    }

    private func unfilteredSnapshot(
        budgetID: String?, repository: any TransactionRepositoryProtocol
    ) -> LoadedAccountTransactions? {
        guard let budgetID else { return nil }
        if let queryScope = scope.queryScope {
            return repository.cachedTransactions(
                budgetID: budgetID, scope: queryScope, query: TransactionFeedQuery()
            )
        }
        guard case .category(let details) = scope else { return nil }
        return repository.cachedCategoryTransactions(budgetID: budgetID,
            categoryID: details.category.id, month: details.month)
    }

    private func activeCachedSnapshot(
        _ identity: TransactionFeedReadSession.Identity,
        repository: any TransactionRepositoryProtocol
    ) -> LoadedAccountTransactions? {
        if identity.searchText != nil {
            return readSession.page(for: identity)
        }
        return cachedSnapshot(identity, repository: repository)
    }

    private func projection(
        budgetID: String?,
        repository: any TransactionRepositoryProtocol,
        pendingNewTransactionIDs: Set<String> = [],
        privacyModeEnabled: Bool = false,
        currency: BudgetCurrency = .usd,
        supportsScheduleAuthoring: Bool = true
    ) -> AccountTransactionFeedProjection {
        AccountTransactionFeedProjection(
            scope: scope,
            loaded: unfilteredSnapshot(budgetID: budgetID, repository: repository),
            activePage: readIdentity(budgetID: budgetID).flatMap {
                activeCachedSnapshot($0, repository: repository)
            },
            statusFilter: readSession.statusFilter,
            query: trimmedSearchText,
            pendingNewTransactionIDs: pendingNewTransactionIDs,
            privacyModeEnabled: privacyModeEnabled,
            currency: currency,
            supportsScheduleAuthoring: supportsScheduleAuthoring
        )
    }

}

private extension TransactionFeedScope {
    var isCategory: Bool {
        if case .category = self { return true }
        return false
    }
}
