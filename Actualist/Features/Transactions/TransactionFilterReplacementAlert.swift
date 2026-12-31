import SwiftUI

/// Asks before a filter replaces conditions that are not saved. An alert, because a confirmation dialog
/// points into the list and has no Cancel button on iOS 26.
///
/// Its host must outlive what asked, as for `MakeTransferConfirmationAlert`: the root view presents
/// Spending's, an account's screen its own, and Saved Filters the ones asked there.
struct TransactionFilterReplacementAlert: ViewModifier {
    let replacement: TransactionFilterReplacement
    let host: TransactionFilterReplacement.Host

    func body(content: Content) -> some View {
        let question = replacement.question(in: host)
        content
            .neutralPresentationTint {
                $0.alert(
                    "Replace Current Filters?",
                    isPresented: .presented(
                        when: { question != nil },
                        onDismiss: { if let question { replacement.cancel(question.id) } }
                    ),
                    presenting: question
                ) { question in
                    Button("Replace", role: .destructive) { replacement.confirm(question.id) }
                    Button("Cancel", role: .cancel) { replacement.cancel(question.id) }
                } message: { question in
                    Text(question.message)
                }
            }
            .onChange(of: question?.id) { replacement.withdrawIfStale() }
    }
}
