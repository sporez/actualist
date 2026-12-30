import SwiftUI

struct AccountTransactionsSelectionToolbar: ToolbarContent {
    let batchPresentation: TransactionBatchPresentation
    let feedContext: TransactionSelectionContext?
    let budgetID: String?
    let transactionRepository: any TransactionRepositoryProtocol
    let appState: AppState
    let canMakeTransfer: Bool
    let currentFeedContext: @MainActor () -> TransactionSelectionContext?
    let onCommitted: @MainActor (TransactionBatchOutcome) -> Void

    var body: some ToolbarContent {
        TransactionSelectionBar(
            selectedCount: batchPresentation.selectedCount,
            canAct: batchPresentation.canActOnSelection,
            onDone: { batchPresentation.exitSelection() },
            onClear: {
                batchPresentation.prepare(
                    intent: .clear,
                    feedContext: feedContext,
                    repository: appState.localFirstStore.transactionCommands
                )
            },
            onCategorize: {
                batchPresentation.presentCategoryPicker(
                    budgetID: budgetID,
                    repository: transactionRepository
                )
            },
            canMakeTransfer: canMakeTransfer,
            onMakeTransfer: {
                batchPresentation.makeTransfer(
                    feedContext: feedContext,
                    repository: appState.localFirstStore.transactionCommands,
                    currentFeedContext: currentFeedContext,
                    onCommitted: onCommitted
                )
            },
            onDelete: {
                batchPresentation.prepare(
                    intent: .delete,
                    feedContext: feedContext,
                    repository: appState.localFirstStore.transactionCommands
                )
            },
            onDuplicate: {
                batchPresentation.prepareDuplicate(
                    feedContext: feedContext,
                    repository: appState.localFirstStore.transactionCommands
                )
            },
            onMerge: {
                batchPresentation.prepareMerge(
                    feedContext: feedContext,
                    repository: appState.localFirstStore.transactionCommands
                )
            }
        )
    }
}
