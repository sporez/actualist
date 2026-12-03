import SwiftUI

/// One-line reminder shown on pre-commit reviews whose result lands in History.
struct TransactionHistoryUndoHint: View {
    var body: some View {
        ReviewSheetFootnote("You can undo this in Budget → History.")
            .accessibilityIdentifier("transaction-history-undo-hint")
    }
}
