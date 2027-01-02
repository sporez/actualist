import Foundation

/// What an edit that turned a plain transaction into a transfer records for its undo beside the row
/// snapshots, which hold neither a row's schedule nor whether its category still existed.
struct TransferConversionFacts: Codable, Equatable, Sendable {
    /// The edited row's schedule. A rule on the other account can link one.
    var schedule: BudgetCellChange<String?>
    /// The row's category was already deleted at the edit, so the undo does not require it.
    var hadDeletedCategory: Bool
}

/// The stored state the undo of such an edit is checked against, beyond the rows' snapshots.
struct TransferConversionLiveState: Equatable, Sendable {
    /// The edited row's schedule now.
    var scheduleID: String?
    /// A bank download or file import matched the added row, which now stands for the bank's transaction.
    var addedRowIsImported: Bool
    /// The account and the category the row goes back to still exist.
    var hasRestoredReferences: Bool
}

extension EditTransactionInverse {
    /// The row this edit added as the other side of a transfer, when it did nothing else to the shape
    /// of the transaction: a plain row before, a linked pair after.
    var addedTransferRow: TransactionUndoSnapshot? {
        guard let added = relatedAfter.first, relatedAfter.count == 1, relatedBefore.isEmpty,
              [primaryBefore, primaryAfter, added].allSatisfy({ !$0.isParent && !$0.isChild && !$0.tombstone }),
              primaryBefore.transferID == nil,
              primaryAfter.transferID == added.id,
              added.transferID == primaryAfter.id else { return nil }
        return added
    }

    /// False for an edit that changed a split or an existing transfer. History shows it without an undo.
    var isReversible: Bool { !unsafeGraph || addedTransferRow != nil }
}
