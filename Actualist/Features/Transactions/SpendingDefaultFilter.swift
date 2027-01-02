import Foundation

/// Which saved filter Spending opens with, one per budget on this device. Production uses the app settings.
@MainActor
protocol SpendingDefaultFilterStore: AnyObject {
    func defaultSpendingFilterID(budgetID: String) -> String?
    func setDefaultSpendingFilterID(_ filterID: String?, budgetID: String)
}

/// The budget's default saved filter on one Spending list: the list opens with it once, and it can be
/// restored after a change. `SpendingVisit` owns one, so a relaunch or another opening of a budget
/// starts again, while navigation, a refresh or a sync does not.
@MainActor
final class SpendingDefaultFilter {
    private var hasOpened = false

    /// Run as the list appears, before it first loads. A default that is missing, deleted or not
    /// supported leaves the list unfiltered.
    func open(_ model: AccountTransactionsViewModel, state: AppState) async {
        guard !Task.isCancelled, let budgetID = state.settings.selectedBudgetID else { return }
        // Opened for a search, a filter or an alert: the default is only read, so it can be restored.
        if !isUntouched(model, state: state) { hasOpened = true }
        guard let filterID = state.defaultSpendingFilterID(budgetID: budgetID) else {
            hasOpened = true
            return
        }
        let store = state.localFirstStore
        let generation = store.budgetSessionGeneration
        let revisions = (model.filterSelection.revision, model.searchRevision)
        if store.savedFilters.cachedSavedTransactionFilter(id: filterID, budgetID: budgetID) == nil {
            // A read that loses to a newer one finds the newer list in the cache.
            _ = try? await store.savedFilters.refreshSavedTransactionFilters(budgetID: budgetID)
        }
        // A host replaced meanwhile leaves the default to the next one, and another opening has its own visit.
        guard !hasOpened, !Task.isCancelled, state.settings.selectedBudgetID == budgetID,
              store.budgetSessionGeneration == generation else { return }
        hasOpened = true
        DeletedSavedFilter.forget(in: TransactionFilterContext(state), list: model)
        // Changed and cleared again counts as used, though the list looks untouched.
        guard isUntouched(model, state: state),
              revisions == (model.filterSelection.revision, model.searchRevision),
              // So is a default removed or replaced meanwhile. Restore Default offers a new one.
              state.defaultSpendingFilterID(budgetID: budgetID) == filterID,
              let filter = store.savedFilters.cachedSavedTransactionFilter(id: filterID, budgetID: budgetID) else { return }
        model.open(with: filter, budgetID: budgetID)
    }

    /// The default while the list shows anything else, judged by its conditions, not by the saved filter
    /// they came from. Nil without a default this list can use.
    func filterToRestore(_ model: AccountTransactionsViewModel, state: AppState) -> SavedTransactionFilter? {
        guard let budgetID = state.settings.selectedBudgetID,
              let filterID = state.defaultSpendingFilterID(budgetID: budgetID),
              let filter = state.localFirstStore.savedFilters
                  .cachedSavedTransactionFilter(id: filterID, budgetID: budgetID),
              let saved = TransactionFilterDraft(filter),
              model.filterSelection.chosenPreset != nil || !saved.isSame(as: model.filterSelection.draft) else { return nil }
        return filter
    }

    /// Selects the default as picking it under Saved Filters does, asking first for unsaved conditions.
    @discardableResult
    func restore(_ model: AccountTransactionsViewModel, state: AppState) -> Task<Void, Never>? {
        guard let filter = filterToRestore(model, state: state) else { return nil }
        return model.filterReplacement.replace(
            with: .saved(filter), from: .list, in: TransactionFilterContext(state)
        )
    }

    /// Not for a list that already shows a search, a filter or an alert's transactions.
    private func isUntouched(_ model: AccountTransactionsViewModel, state: AppState) -> Bool {
        model.activeFeedQuery == .all && state.routeCoordinator.notificationReceipt == .finished
    }
}
