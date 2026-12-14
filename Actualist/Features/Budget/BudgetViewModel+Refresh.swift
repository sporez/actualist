import Foundation

extension BudgetViewModel {
    /// The caches the Budget screen copies; it refetches when one changes.
    static let followedCaches: Set<BudgetCache> = [.budgetMonth]

    /// Re-reads the selected month unless the shown month already covers the
    /// newest change to it, so a write's own refresh and the change signal
    /// for that write read it once.
    func refreshSelectedMonth(using appState: AppState) async {
        includeCarryoverCategoriesInOverspentAlerts =
            appState.settings.includeCarryoverCategoriesInOverspentAlerts
        guard let budgetID = appState.settings.selectedBudgetID else {
            if selectedMonth == nil { isLoading = false }
            return
        }
        let changes = appState.localFirstStore.cacheCoherence
        await refreshSelectedMonth(
            budgetID: budgetID,
            repository: appState.budgetRepository,
            revision: appState.dataRevision(of: Self.followedCaches),
            latest: { changes.revisions.latest }
        )
    }

    /// Re-reads the selected month (or the current month before one exists).
    /// Overlapping calls for the same budget share one load. Without a
    /// `revision` it always reads.
    func refreshSelectedMonth(
        budgetID: String,
        repository: any BudgetRepositoryProtocol,
        revision: UInt64? = nil,
        latest: @escaping @MainActor () -> UInt64 = { 0 }
    ) async {
        await refreshCoalescer.run(budgetID: budgetID, revision: revision, latest: latest) { [self] in
            if let selectedMonth {
                await selectMonth(selectedMonth, budgetID: budgetID, repository: repository)
            } else {
                await load(budgetID: budgetID, repository: repository)
            }
        }
    }
}
