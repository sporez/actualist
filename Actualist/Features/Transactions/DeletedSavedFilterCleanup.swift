import SwiftUI

/// Runs `DeletedSavedFilter.forget` for a list as long as the view shows, on whatever screen the deletion
/// arrives. The root view has it for Spending and an account's screen its own.
///
/// It watches what the last read says, not the published revision: after a failed refresh the filters are
/// unread, and the read that then finds the deletion publishes no revision.
struct DeletedSavedFilterCleanup: ViewModifier {
    @Environment(AppState.self) private var appState
    /// Nil on a screen whose list another view cleans up.
    let list: AccountTransactionsViewModel?

    func body(content: Content) -> some View {
        content.onChange(of: deleted, initial: true) { _, deleted in
            guard !deleted.isEmpty else { return }
            DeletedSavedFilter.forget(in: TransactionFilterContext(appState), list: list)
        }
    }

    private var deleted: Set<String> {
        guard let list, let context = TransactionFilterContext(appState) else { return [] }
        return DeletedSavedFilter.references(in: context, list: list)
    }
}
