import Foundation
import GRDB

/// The History facts, the live state and the undo writes of an edit that turned a plain transaction into
/// a transfer. Actual's undo puts the edited cells back and deletes the row the edit added. The conflict
/// rule is `BudgetActionUndo`.
enum TransferConversionActionLogSQL {
    /// Nil unless the edit could be such a conversion. `schedule.after` is filled in after the write.
    static func captureFacts(
        _ edit: EditTransactionInverse,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> TransferConversionFacts? {
        guard edit.unsafeGraph, edit.primaryBefore.transferID == nil else { return nil }
        let schedule = try scheduleID(of: edit.primaryBefore.id, in: database, db: db)
        let categoryID = try restoredCategoryID(edit.primaryBefore.categoryID, in: database, db: db)
        return TransferConversionFacts(
            schedule: BudgetCellChange(before: schedule, after: schedule),
            hadDeletedCategory: try !referencesAreLive(categoryID: categoryID, in: database, db: db)
        )
    }

    /// `edit` carries the rows after the write. An edit that added no transfer row keeps no facts.
    static func completeFacts(
        of edit: inout EditTransactionInverse,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws {
        guard edit.addedTransferRow != nil else {
            edit.transferConversion = nil
            return
        }
        edit.transferConversion?.schedule.after = try scheduleID(of: edit.primaryAfter.id, in: database, db: db)
    }

    static func liveStateForUndo(
        record: BudgetActionRecord,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> TransferConversionLiveState? {
        guard case .editTransaction(let edit) = record.inverse, let added = edit.addedTransferRow else { return nil }
        let columns = try TransactionRowColumns.resolve(in: database, db: db)
        let addedRow = try TransactionRowReader.row(id: added.id, db: db)
        let importColumns = [
            TransactionRowColumns.importedID(in: columns.all), TransactionRowColumns.importedPayee(in: columns.all),
        ].compactMap { $0 }
        let categoryID = restoresCategory(edit) && edit.transferConversion?.hadDeletedCategory != true
            ? try restoredCategoryID(edit.primaryBefore.categoryID, in: database, db: db)
            : nil
        return TransferConversionLiveState(
            scheduleID: try scheduleID(of: edit.primaryAfter.id, in: database, db: db),
            addedRowIsImported: addedRow.map { row in
                importColumns.contains { SQLiteValueCoercion.nonEmptyString(row, $0) != nil }
            } ?? false,
            hasRestoredReferences: try referencesAreLive(
                accountID: edit.primaryBefore.accountID, categoryID: categoryID, in: database, db: db
            )
        )
    }

    /// Only the cells the edit changed, so nothing else another device may have written is overwritten.
    static func undoMessages(
        _ edit: EditTransactionInverse,
        addedRowID: String,
        builder: inout LocalFirstSyncMessageBuilder,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> [ActualSyncDecodedMessage] {
        let columns = try TransactionRowColumns.resolve(in: database, db: db)
        guard let transferColumn = columns.transferID else {
            throw LocalFirstError.schemaUnavailable("missing transactions.transferred_id")
        }
        let (before, after) = (edit.primaryBefore, edit.primaryAfter)
        func text(_ value: String?) -> LocalFirstSyncValue { value.map(LocalFirstSyncValue.string) ?? .null }

        var cells: [(column: String, value: LocalFirstSyncValue)] = [(transferColumn, .null)]
        if before.payeeID != after.payeeID { cells.append((columns.payee, text(before.payeeID))) }
        if restoresCategory(edit) {
            cells.append(("category", text(try restoredCategoryID(before.categoryID, in: database, db: db))))
        }
        if before.accountID != after.accountID { cells.append((columns.account, .string(before.accountID))) }
        if before.dateValue != after.dateValue { cells.append(("date", .int(Int64(before.dateValue)))) }
        if before.amount != after.amount { cells.append(("amount", .int(Int64(before.amount)))) }
        if before.notes != after.notes { cells.append(("notes", text(before.notes))) }
        if before.cleared != after.cleared { cells.append(("cleared", .bool(before.cleared))) }
        if let schedule = edit.transferConversion?.schedule, schedule.before != schedule.after {
            cells.append(("schedule", text(schedule.before)))
        }
        var messages = [try builder.tombstone(dataset: "transactions", row: addedRowID)]
        for cell in cells {
            messages.append(try builder.makeMessage(
                dataset: "transactions", row: before.id, column: cell.column, value: cell.value
            ))
        }
        return messages
    }

    /// The transaction as it goes back, under its payee from before the edit, and the added row going away.
    static func undoPreviewLines(
        _ edit: EditTransactionInverse,
        addedRowID: String,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> [BudgetActionUndoPreview.TransactionLine] {
        let payeeID = edit.primaryBefore.payeeID
        let payeeNames = try PayeeSQL.reviewPayeeNames(payeeIDs: [payeeID], in: database, db: db)
        let accountNames = try EntityNameMapSQL.names(table: "accounts", liveOnly: false, in: database, db: db)
        let accountID = edit.primaryBefore.accountID
        let addedAccountID = edit.addedTransferRow?.accountID
        return [
            BudgetActionUndoPreview.TransactionLine(
                id: edit.primaryBefore.id,
                payeeName: payeeID.flatMap { payeeNames[$0] },
                amount: edit.primaryBefore.amount,
                effect: .transferRemoval,
                accountID: accountID,
                accountName: accountNames[accountID]
            ),
            BudgetActionUndoPreview.TransactionLine(
                id: addedRowID, amount: edit.addedTransferRow?.amount, effect: .delete, isLinkedEntry: true,
                accountID: addedAccountID, accountName: addedAccountID.flatMap { accountNames[$0] }
            ),
        ]
    }

    private static func restoresCategory(_ edit: EditTransactionInverse) -> Bool {
        edit.primaryBefore.categoryID != edit.primaryAfter.categoryID
    }

    /// Actual's undo reads the old category through `category_mapping` (loot-core `sync/index.ts`,
    /// `fetchAll`), so a merged one comes back as the category it was merged into.
    private static func restoredCategoryID(
        _ storedID: String?,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> String? {
        guard let storedID else { return nil }
        return try CategorySQL.mergedCategoryTargets(in: database, db: db)[storedID] ?? storedID
    }

    private static func referencesAreLive(
        accountID: String? = nil,
        categoryID: String?,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> Bool {
        let required = BudgetActionUndo.RestoredReferences(
            accountIDs: Set([accountID].compactMap { $0 }), categoryIDs: Set([categoryID].compactMap { $0 })
        )
        return try TransactionActionLogSQL.liveRestoredReferences(required, in: database, db: db) == required
    }

    private static func scheduleID(of id: String, in database: isolated BudgetDatabase, db: Database) throws -> String? {
        guard try TransactionRowColumns.resolve(in: database, db: db).hasSchedule,
              let row = try TransactionRowReader.row(id: id, db: db) else { return nil }
        return SQLiteValueCoercion.nonEmptyString(row, "schedule")
    }
}
