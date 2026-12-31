import Foundation

/// Which saved filter Spending opens with, one per budget on this device. Production uses the app settings.
@MainActor
protocol SpendingDefaultFilterStore: AnyObject {
    func defaultSpendingFilterID(budgetID: String) -> String?
    func setDefaultSpendingFilterID(_ filterID: String?, budgetID: String)
}

/// Opens a Spending list with the budget's default saved filter, once. `SpendingVisit` owns one, so a
/// relaunch or another opening of a budget starts again, while a tab return, refresh or sync does not.
@MainActor
final class SpendingDefaultFilterOpening {
    private var isFinished = false

    /// Run as the list appears, before it first loads. A default that is missing, deleted or not
    /// supported leaves the list unfiltered.
    func open(_ model: AccountTransactionsViewModel, state: AppState) async {
        guard !isFinished, !Task.isCancelled, let budgetID = state.settings.selectedBudgetID else { return }
        guard let filterID = state.defaultSpendingFilterID(budgetID: budgetID),
              isUntouched(model, state: state) else {
            isFinished = true
            return
        }
        let store = state.localFirstStore
        let generation = store.budgetSessionGeneration
        if store.savedFilters.cachedSavedTransactionFilter(id: filterID, budgetID: budgetID) == nil {
            // A read that loses to a newer one finds the newer list in the cache.
            _ = try? await store.savedFilters.refreshSavedTransactionFilters(budgetID: budgetID)
        }
        // A host replaced meanwhile leaves the default to the next one, and another opening has its own visit.
        guard !Task.isCancelled, state.settings.selectedBudgetID == budgetID,
              store.budgetSessionGeneration == generation else { return }
        isFinished = true
        guard isUntouched(model, state: state),
              let filter = store.savedFilters.cachedSavedTransactionFilter(id: filterID, budgetID: budgetID) else { return }
        model.open(with: filter, budgetID: budgetID)
    }

    /// Not for a list that already shows a search, a filter or an alert's transactions.
    private func isUntouched(_ model: AccountTransactionsViewModel, state: AppState) -> Bool {
        model.activeFeedQuery == .all && state.routeCoordinator.notificationReceipt == .finished
    }
}
