import Foundation
import GRDB

/// The History facts of a reconciliation step, the cells its undo reads and writes, and the check
/// that keeps any other undo from changing a row reconciled since. The pure conflict rule for the
/// steps themselves is `BudgetActionUndo`.
enum ReconciliationActionLogSQL {
    static func captureFacts(
        _ step: ReconciliationActionDescriptor,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> ActionLogSQL.ActionLogFacts {
        let stored = try lastReconciled(accountID: step.accountID, in: database, db: db)
        return ActionLogSQL.ActionLogFacts(
            kind: .reconciliation,
            month: "",
            summary: .reconciliation(ReconciliationBudgetAction(
                operation: step.operation,
                accountID: step.accountID,
                accountName: step.accountName,
                transactionCount: step.transactionCount
            )),
            inverse: .reconciliation(ReconciliationActionInverse(
                operation: step.operation,
                accountID: step.accountID,
                transactionIDs: step.transactionIDs,
                lastReconciled: BudgetCellChange(
                    before: stored, after: step.operation == .date ? step.newDate : stored
                )
            )),
            affectedCategoryIDs: []
        )
    }

    static func liveStateForUndo(
        record: BudgetActionRecord,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> ReconciliationLiveState {
        guard case .reconciliation(let step) = record.inverse else { return ReconciliationLiveState() }
        return ReconciliationLiveState(
            lastReconciled: try lastReconciled(accountID: step.accountID, in: database, db: db),
            isLocked: try lockStates(step.transactionIDs, in: database, db: db).mapValues(\.isLocked)
        )
    }

    /// Each cell back to its value before, as Actual's undo leaves it.
    static func undoMessages(
        _ step: ReconciliationActionInverse,
        builder: inout LocalFirstSyncMessageBuilder
    ) throws -> [ActualSyncDecodedMessage] {
        switch step.operation {
        case .date:
            [try builder.makeMessage(
                dataset: "accounts", row: step.accountID, column: "last_reconciled",
                value: step.lastReconciled.before.map(LocalFirstSyncValue.string) ?? .null
            )]
        case .lock, .unlock:
            try step.transactionIDs.map {
                try builder.makeMessage(
                    dataset: "transactions", row: $0, column: "reconciled", value: .bool(step.operation == .unlock)
                )
            }
        }
    }

    // MARK: Rows reconciled after another action

    /// Nil for an action without transactions.
    static func lockBaseline(
        for inverse: BudgetActionInverse,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> TransactionLockBaseline? {
        let ids = inverse.transactionIDs
        guard !ids.isEmpty else { return nil }
        return TransactionLockBaseline(reconciledDates: try lockedDates(ids, in: database, db: db))
    }

    /// Whether `messages`, an undo's writes, would change a transaction reconciled after the action.
    /// This app's own later reconciliations are History steps that were undone first, which put the
    /// lock and the date back, so what is left came from another device or an older version.
    static func changesRowReconciledSince(
        _ record: BudgetActionRecord,
        messages: [ActualSyncDecodedMessage],
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> Bool {
        let baseline: TransactionLockBaseline
        if let recorded = record.lockBaseline {
            baseline = recorded
        } else {
            switch record.inverse {
            // Recorded before the baseline was kept: nothing says a locked row was locked then.
            case .createTransaction, .editTransaction, .categorize:
                baseline = TransactionLockBaseline()
            // A batch, duplicate or merge compares the lock in its snapshots, and a deleted row
            // is never locked.
            default:
                return false
            }
        }
        let ids = Set(messages.lazy.filter { $0.dataset == "transactions" }.map(\.row)).sorted()
        return try lockedDates(ids, in: database, db: db).contains { baseline.reconciledDates[$0.key] != $0.value }
    }

    private struct LockState {
        let isLocked: Bool
        let reconciledDate: String
    }

    private static func lockedDates(
        _ ids: [String],
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> [String: String] {
        try lockStates(ids, in: database, db: db).filter(\.value.isLocked).mapValues(\.reconciledDate)
    }

    private static func lockStates(
        _ ids: [String],
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> [String: LockState] {
        guard !ids.isEmpty, try database.tableExists("transactions", db: db) else { return [:] }
        let columns = try TransactionRowColumns.resolve(in: database, db: db)
        guard columns.hasReconciled else { return [:] }
        let hasDate = try hasReconciliationDate(in: database, db: db)
        var states: [String: LockState] = [:]
        for start in stride(from: 0, to: ids.count, by: 500) {
            let chunk = Array(ids[start..<min(start + 500, ids.count)])
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT t.id, t.reconciled, \(hasDate ? "a.last_reconciled" : "NULL") AS last_reconciled
                    FROM transactions t
                    \(hasDate ? "LEFT JOIN accounts a ON a.id = t.\(columns.account)" : "")
                    WHERE t.id IN (\(chunk.map { _ in "?" }.joined(separator: ",")))
                    """,
                arguments: StatementArguments(chunk)
            )
            for row in rows {
                guard let id = SQLiteValueCoercion.text(row, "id") else { continue }
                states[id] = LockState(
                    isLocked: SQLiteValueCoercion.flag(row, "reconciled") ?? false,
                    reconciledDate: SQLiteValueCoercion.text(row, "last_reconciled") ?? ""
                )
            }
        }
        return states
    }

    private static func lastReconciled(
        accountID: String,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> String? {
        guard try hasReconciliationDate(in: database, db: db),
              let row = try Row.fetchOne(
                db, sql: "SELECT last_reconciled FROM accounts WHERE id = ?", arguments: [accountID]
              ) else { return nil }
        return SQLiteValueCoercion.text(row, "last_reconciled")
    }

    private static func hasReconciliationDate(in database: isolated BudgetDatabase, db: Database) throws -> Bool {
        guard try database.tableExists("accounts", db: db) else { return false }
        return try database.columnSet(for: "accounts", db: db).contains("last_reconciled")
    }
}
