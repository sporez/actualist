import Foundation
import GRDB

/// Links two stored transactions as the sides of one transfer, as Actual's Make transfer does
/// (desktop-client `useTransactionBatchActions.ts`, `onSetTransfer`). Each row gets the other
/// account's transfer payee and the other row's ID. No row is added, no rule runs, and the dates,
/// notes, cleared states and imported IDs stay as they are.
///
/// The rows are in different accounts, so they are never in one split family and the batch needs
/// no family overlay for them.
enum TransferLinkSQL {
    /// Each selected row's counterpart, or nil when the rows are not exactly two that can be linked.
    static func counterparts(
        of rows: [TransactionBatchTransactionSnapshot]
    ) -> [String: TransactionBatchTransactionSnapshot]? {
        guard rows.count == 2, let first = side(rows[0]), let second = side(rows[1]),
              TransferPairing.canLink(first, second) else { return nil }
        return [rows[0].id: rows[1], rows[1].id: rows[0]]
    }

    /// The cells of `row` that change. Only an on-budget row linked to an off-budget account keeps its
    /// category. Actual stores each row as its query reads it, so a link to a deleted schedule or
    /// category goes and a merged category becomes the one it was merged into.
    static func linkMessages(
        row: TransactionBatchTransactionSnapshot,
        counterpart: TransactionBatchTransactionSnapshot,
        columns: TransactionRowColumns,
        builder: inout LocalFirstSyncMessageBuilder,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> [ActualSyncDecodedMessage] {
        guard let transferColumn = columns.transferID else {
            throw LocalFirstError.schemaUnavailable("missing transactions.transferred_id")
        }
        guard let accountID = row.accountID, let otherAccountID = counterpart.accountID else {
            throw LocalFirstError.invalidLocalWrite("missing transaction account")
        }
        let payeeID = try TransferSQL.transferPayeeID(forAccount: otherAccountID, in: database, db: db)
        let isOffBudget = try AccountSQL.accountOffBudget(accountID, in: database, db: db)
        let otherIsOffBudget = try AccountSQL.accountOffBudget(otherAccountID, in: database, db: db)

        var cells: [(column: String, value: LocalFirstSyncValue)] = [(transferColumn, .string(counterpart.id))]
        if row.payeeID != payeeID {
            cells.append((columns.payee, .string(payeeID)))
        }
        let categoryID = !isOffBudget && otherIsOffBudget
            ? try mappedCategoryID(row.categoryID, in: database, db: db).flatMap {
                try TransactionBatchSnapshotSQL.transactionBatchLiveCategoryExists(id: $0, in: database, db: db) ? $0 : nil
            }
            : nil
        if row.categoryID != categoryID {
            cells.append(("category", categoryID.map(LocalFirstSyncValue.string) ?? .null))
        }
        if let scheduleID = row.scheduleID, try database.tableExists("schedules", db: db),
           try !database.liveRowExists(table: "schedules", rowID: scheduleID, db: db) {
            cells.append(("schedule", .null))
        }
        return try cells.map { cell in
            try builder.makeMessage(dataset: "transactions", row: row.id, column: cell.column, value: cell.value)
        }
    }

    /// The cells the undo of a link writes back: only those a link can change, whatever else differs.
    /// `rows` are the linked rows before it.
    static func undoMessages(
        rows: [TransactionBatchTransactionSnapshot],
        columns: TransactionRowColumns,
        builder: inout LocalFirstSyncMessageBuilder,
        db: Database
    ) throws -> [ActualSyncDecodedMessage] {
        try rows.flatMap { row in
            let cells = [
                (columns.transferID, row.transferID), (columns.payee, row.payeeID),
                ("category", row.categoryID), ("schedule", row.scheduleID),
            ]
            return try TransactionUndoCellDiff.changedCells(
                cells.compactMap { column, value in
                    guard let column, columns.all.contains(column) else { return nil }
                    return try builder.makeMessage(
                        dataset: "transactions", row: row.id, column: column,
                        value: value.map(LocalFirstSyncValue.string) ?? .null
                    )
                },
                currentRow: try TransactionRowReader.row(id: row.id, db: db),
                flagColumns: []
            )
        }
    }

    /// The categories the undo of a link puts back. Actual's undo reads a row's old category through the
    /// mapping too (loot-core `sync/index.ts`, `fetchAll`), so a merged one comes back as its target and
    /// one without a mapping does not come back. One already deleted comes back as stored, and is recorded
    /// so that Undo does not require it.
    static func resolveUndoCategories(
        of inverse: inout TransactionBatchTransactionInverse,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws {
        for index in inverse.beforeSnapshots.indices
        where inverse.selectedTransactionIDs.contains(inverse.beforeSnapshots[index].id) {
            inverse.beforeSnapshots[index].categoryID = try mappedCategoryID(
                inverse.beforeSnapshots[index].categoryID, in: database, db: db
            )
        }
        inverse.obsoleteCategoryIDs = try Set(inverse.beforeSnapshots.compactMap(\.assignedCategoryID)).filter {
            try !TransactionBatchSnapshotSQL.transactionBatchLiveCategoryExists(id: $0, in: database, db: db)
        }.sorted()
    }

    /// A stored category as Actual reads it, through `category_mapping`: '' and an ID without a mapping row
    /// are no category, and a deleted one still has its row.
    private static func mappedCategoryID(
        _ storedID: String?,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> String? {
        guard let storedID else { return nil }
        return try CategorySQL.mergedCategoryTargets(in: database, db: db)[storedID]
    }

    private static func side(_ row: TransactionBatchTransactionSnapshot) -> TransferPairing.Side? {
        guard let accountID = row.accountID, let amount = row.amount, row.tombstone != true else { return nil }
        return TransferPairing.Side(
            accountID: accountID,
            amountMinorUnits: amount,
            transferID: row.transferID,
            isSplitParent: row.isParent == true
        )
    }
}
