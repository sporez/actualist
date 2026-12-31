import SwiftUI

struct TransactionFeedFilterMenu: View {
    @Environment(AppState.self) private var appState

    let viewModel: AccountTransactionsViewModel
    let onMoreFilters: () -> Void
    let onSavedFilters: () -> Void
    var onRestoreDefault: (() -> Void)?

    var body: some View {
        TransactionStatusFilterMenu(
            selection: viewModel.filterSelection.chosenPreset,
            onMoreFilters: onMoreFilters,
            onSavedFilters: onSavedFilters,
            onRestoreDefault: onRestoreDefault,
            onSelect: { filter in
                viewModel.filterReplacement.replace(
                    with: .preset(filter), from: .list, in: TransactionFilterContext(appState)
                )
            }
        )
    }
}
