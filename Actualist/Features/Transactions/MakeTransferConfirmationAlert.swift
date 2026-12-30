import SwiftUI

/// The reconciled warning of one Make Transfer review. It is up only while that review waits, and its
/// actions name the review, so an alert that outlives it cannot act on the one that came after.
@MainActor
struct MakeTransferWarning {
    let reviewID: String
    private let presentation: TransactionBatchPresentation
    private let onConfirm: @MainActor (_ reviewID: String) -> Void
    private let onCancel: @MainActor (_ reviewID: String) -> Void

    /// Nil when no review waits. `onConfirm` must start the commit before it returns: closing the alert
    /// cancels a review still waiting.
    init?(
        presentation: TransactionBatchPresentation,
        onConfirm: @escaping @MainActor (_ reviewID: String) -> Void,
        onCancel: @escaping @MainActor (_ reviewID: String) -> Void
    ) {
        guard let review = presentation.transferConfirmation else { return nil }
        reviewID = review.id
        self.presentation = presentation
        self.onConfirm = onConfirm
        self.onCancel = onCancel
    }

    var isCurrent: Bool { presentation.transferConfirmation?.id == reviewID }

    func confirm() { onConfirm(reviewID) }

    func cancel() { onCancel(reviewID) }
}

/// The warning before Make Transfer changes a reconciled transaction, the only time it asks first. An
/// alert, because a confirmation dialog points at a row in the middle of the list.
///
/// Its host must outlive the list. SwiftUI leaves an alert on screen when the shell that presented it is
/// replaced, as when an iPhone Duo unfolds, so Spending's is hosted by the root view (`SpendingVisit`).
/// A sheet closes together with an alert of its own, so the Uncategorized list hosts one itself.
struct MakeTransferConfirmationAlert: ViewModifier {
    let warning: MakeTransferWarning?

    func body(content: Content) -> some View {
        let current = warning.flatMap { $0.isCurrent ? $0 : nil }
        content.neutralPresentationTint {
            $0.alert(
                "Make Transfer?",
                isPresented: .presented(when: { current != nil }, onDismiss: { current?.cancel() }),
                presenting: current
            ) { warning in
                Button("Make Transfer") { warning.confirm() }
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("This includes a reconciled transaction. Its payee will change and its category may be removed. The amount and date stay the same.")
            }
        }
    }
}
