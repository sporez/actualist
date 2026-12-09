import Foundation
import GRDB

/// Per-plan view of the split families a batch action touches (delete, Clear).
///
/// Selections are applied one after another, so each one must see the
/// families as the previous selections left them. Re-reading SQLite would
/// return the pre-batch state and either re-delete rows or skip selected ones.
/// `tombstoned` is the authoritative set of rows this plan actually deletes;
/// a selection already in it needs no second delete, only its own transfer
/// link cleared if `unlinked` does not have it yet.
struct BatchFamilyOverlay {
    private var families: [String: [SplitTransactionRecord]] = [:]
    private var rootByRow: [String: String] = [:]
    private(set) var tombstoned: Set<String> = []
    /// Rows whose transfer link this plan already clears.
    private(set) var unlinked: Set<String> = []

    func isLoaded(_ id: String) -> Bool { rootByRow[id] != nil }

    func family(containing id: String) -> [SplitTransactionRecord]? {
        rootByRow[id].flatMap { families[$0] }
    }

    func record(_ id: String) -> SplitTransactionRecord? {
        family(containing: id)?.first { $0.id == id }
    }

    mutating func load(_ family: [SplitTransactionRecord]) {
        guard let root = family.first?.id else { return }
        families[root] = family
        for row in family { rootByRow[row.id] = root }
    }

    mutating func replaceFamily(root: String, with rows: [SplitTransactionRecord]) {
        for (id, rowRoot) in rootByRow where rowRoot == root { rootByRow[id] = nil }
        families[root] = rows.isEmpty ? nil : rows
        for row in rows { rootByRow[row.id] = root }
    }

    mutating func markTombstoned(_ id: String) {
        tombstoned.insert(id)
        guard let root = rootByRow[id], var family = families[root] else { return }
        family.removeAll { $0.id == id }
        replaceFamily(root: root, with: family)
    }

    mutating func clearTransferLink(of id: String) {
        unlinked.insert(id)
        guard let root = rootByRow[id], var family = families[root],
              let index = family.firstIndex(where: { $0.id == id }) else { return }
        family[index].transferID = nil
        family[index].payee = nil
        families[root] = family
    }
}

struct PlainTransactionDeletePair {
    let id: String
    let accountID: String?
    let isChild: Bool
}

enum TransactionBatchDeleteSQL {
    /// Deletes a plain (non-split) row. A transfer counterpart that is a split
    /// child only loses its link and payee; any other counterpart is deleted.
    /// The deleted leg's own link is cleared whenever it had one, even when the
    /// counterpart is gone (Actual's transfer `onDelete` and `removeTransfer`).
    /// Shared by single delete and batch delete.
    static func plainTransactionDeleteWrite(
        transactionID: String,
        accountID: String?,
        transferID: String?,
        pair: PlainTransactionDeletePair?,
        columns: TransactionRowColumns,
        builder: inout LocalFirstSyncMessageBuilder
    ) throws -> BudgetDatabase.TransactionWriteResult {
        var messages = [try builder.tombstone(dataset: "transactions", row: transactionID)]
        var affectedIDs: Set<String> = [transactionID]
        var affectedAccounts = Set([accountID].compactMap { $0 })
        if let pair {
            affectedIDs.insert(pair.id)
            if let account = pair.accountID { affectedAccounts.insert(account) }
            if pair.isChild, let transferColumn = columns.transferID {
                messages.append(try builder.makeMessage(dataset: "transactions", row: pair.id, column: transferColumn, value: .null))
                messages.append(try builder.makeMessage(dataset: "transactions", row: pair.id, column: columns.payee, value: .null))
            } else {
                messages.append(try builder.tombstone(dataset: "transactions", row: pair.id))
            }
        }
        if let transferID, !transferID.isEmpty, let transferColumn = columns.transferID {
            messages.append(try builder.makeMessage(dataset: "transactions", row: transactionID, column: transferColumn, value: .null))
        }
        return BudgetDatabase.TransactionWriteResult(
            messages: messages,
            affectedAccountIDs: Array(affectedAccounts),
            affectedTransactionIDs: Array(affectedIDs)
        )
    }

    /// Messages for one selected row, given the batch's earlier deletions.
    /// A row an earlier selection already tombstoned still clears its own
    /// transfer link, as Actual's `removeTransfer` does for every selected leg.
    /// `reviewedTransferID` is the link the row had before the batch.
    static func batchDeleteWrite(
        transactionID: String,
        reviewedTransferID: String?,
        overlay: inout BatchFamilyOverlay,
        columns: TransactionRowColumns,
        builder: inout LocalFirstSyncMessageBuilder,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> BudgetDatabase.TransactionWriteResult {
        if overlay.tombstoned.contains(transactionID) {
            var messages: [ActualSyncDecodedMessage] = []
            if reviewedTransferID != nil, let transferColumn = columns.transferID,
               !overlay.unlinked.contains(transactionID) {
                messages.append(try builder.makeMessage(dataset: "transactions", row: transactionID, column: transferColumn, value: .null))
                overlay.clearTransferLink(of: transactionID)
            }
            return BudgetDatabase.TransactionWriteResult(messages: messages, affectedAccountIDs: [], affectedTransactionIDs: messages.map(\.row))
        }
        guard try loadBatchFamily(containing: transactionID, overlay: &overlay, columns: columns, in: database, db: db),
              let record = overlay.record(transactionID),
              let family = overlay.family(containing: transactionID) else {
            throw LocalFirstError.invalidLocalWrite("missing transaction")
        }
        let write: BudgetDatabase.TransactionWriteResult
        if record.isParent || record.isChild {
            let result = SplitTransactionFamilyOps.deleteTransaction(family, id: transactionID)
            write = try SplitFamilySQL.persistFamilyChange(
                oldRows: family,
                newRows: result.data,
                columns: columns,
                builder: &builder,
                in: database,
                db: db
            )
            overlay.replaceFamily(root: family[0].id, with: result.data)
        } else {
            var pair: PlainTransactionDeletePair?
            if let pairedID = record.transferID,
               try loadBatchFamily(containing: pairedID, overlay: &overlay, columns: columns, in: database, db: db),
               let paired = overlay.record(pairedID) {
                pair = PlainTransactionDeletePair(id: pairedID, accountID: paired.account, isChild: paired.isChild)
            }
            write = try plainTransactionDeleteWrite(
                transactionID: transactionID,
                accountID: record.account,
                transferID: record.transferID,
                pair: pair,
                columns: columns,
                builder: &builder
            )
        }
        try absorbBatchDeleteMessages(write.messages, overlay: &overlay, columns: columns, in: database, db: db)
        return write
    }

    /// Loads the family from SQLite unless an earlier selection already did.
    /// Returns false for a missing or already tombstoned row.
    static func loadBatchFamily(
        containing id: String,
        overlay: inout BatchFamilyOverlay,
        columns: TransactionRowColumns,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> Bool {
        if overlay.isLoaded(id) { return true }
        guard !overlay.tombstoned.contains(id),
              try TransactionBatchSnapshotSQL.transactionBatchSnapshot(id: id, columns: columns, db: db)?.tombstone != true else { return false }
        let family = try SplitFamilySQL.loadSplitFamily(containing: id, columns: columns, in: database, db: db)
        guard !family.isEmpty else { return false }
        overlay.load(family)
        return overlay.isLoaded(id)
    }

    /// Reflects a write's side effects on rows outside the deleted family
    /// (tombstoned counterparts, split children that lose their transfer link).
    private static func absorbBatchDeleteMessages(
        _ messages: [ActualSyncDecodedMessage],
        overlay: inout BatchFamilyOverlay,
        columns: TransactionRowColumns,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws {
        for message in messages {
            let value = try ActualSyncSQLiteValue(serialized: message.serializedValue)
            if message.column == "tombstone", case .int(1) = value {
                overlay.markTombstoned(message.row)
            } else if message.column == columns.transferID || message.column == columns.payee,
                      case .null = value {
                if !overlay.tombstoned.contains(message.row) {
                    _ = try loadBatchFamily(containing: message.row, overlay: &overlay, columns: columns, in: database, db: db)
                }
                if message.column == columns.transferID { overlay.clearTransferLink(of: message.row) }
            }
        }
    }
}
