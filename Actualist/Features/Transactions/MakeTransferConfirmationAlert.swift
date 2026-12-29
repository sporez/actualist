import SwiftUI

/// The warning before Make Transfer changes a reconciled transaction, the only time it asks first.
/// The registers and the Uncategorized list share it. An alert, because a confirmation dialog points at
/// a row in the middle of the list.
struct MakeTransferConfirmationAlert: ViewModifier {
    let presentation: TransactionBatchPresentation
    let onCancel: @MainActor () -> Void
    /// Must start the commit before it returns: closing the alert cancels a review still waiting.
    let onConfirm: @MainActor () -> Void

    func body(content: Content) -> some View {
        content.neutralPresentationTint {
            $0.alert(
                "Make Transfer?",
                isPresented: .presented(when: { presentation.transferConfirmation != nil }, onDismiss: onCancel)
            ) {
                Button("Make Transfer", action: onConfirm)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This includes a reconciled transaction. Its payee will change and its category may be removed. The amount and date stay the same.")
            }
        }
    }
}
