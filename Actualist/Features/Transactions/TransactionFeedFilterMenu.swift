import SwiftUI

struct TransactionFeedFilterMenu: View {

    let viewModel: AccountTransactionsViewModel
    let budgetID: String?
    let repository: any TransactionRepositoryProtocol
    let onMoreFilters: () -> Void
    let onSavedFilters: () -> Void

    var body: some View {
        TransactionStatusFilterMenu(
            selection: viewModel.statusFilter,
            onMoreFilters: onMoreFilters,
            onSavedFilters: onSavedFilters,
            onSelect: selectFilter
        )
    }

    private func selectFilter(_ filter: TransactionStatusFilter) {
        Task { await viewModel.selectFilter(filter, budgetID: budgetID, repository: repository) }
    }

}
