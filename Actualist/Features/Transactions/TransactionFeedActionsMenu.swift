import SwiftUI

struct TransactionFeedActionsMenu: View {
    #if DEBUG && targetEnvironment(simulator)
    @Environment(SpendingVisit.self) private var spendingVisit
    @Environment(AppState.self) private var appState
    #endif
    let viewModel: AccountTransactionsViewModel
    let budgetID: String?
    let repository: any TransactionRepositoryProtocol
    let onMoreFilters: () -> Void
    let onSavedFilters: () -> Void
    let onRestoreDefault: (() -> Void)?
    let onSelectTransactions: () -> Void

    var body: some View {
        Menu {
            TransactionFeedFilterMenu(
                viewModel: viewModel,
                budgetID: budgetID,
                repository: repository,
                onMoreFilters: onMoreFilters,
                onSavedFilters: onSavedFilters,
                onRestoreDefault: onRestoreDefault
            )
            #if DEBUG && targetEnvironment(simulator)
            if NotificationReviewFixture.enabled(in: appState) {
                Button(spendingVisit.simulateFold ? "Unfold Demo" : "Fold Demo") {
                    spendingVisit.simulateFold.toggle()
                }
                Button("Open Demo Alert") {
                    Task { await NotificationReviewFixture.tap(in: appState) }
                }
            }
            #endif
            Button("Select Transactions", systemImage: "checkmark.circle", action: onSelectTransactions)
                .accessibilityIdentifier("transaction-selection-enter")
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("Transaction Actions")
        .accessibilityIdentifier("transaction-actions-menu")
    }
}
