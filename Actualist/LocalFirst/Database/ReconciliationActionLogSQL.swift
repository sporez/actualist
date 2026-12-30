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
        let live = try liveState(accountID: step.accountID, transactionIDs: step.transactionIDs, in: database, db: db)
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
                otherLineIDs: live.otherLineIDs,
                unlockedRows: step.operation == .unlock ? live.rows.mapValues(\.facts) : [:],
                lastReconciled: BudgetCellChange(
                    before: live.lastReconciled, after: step.operation == .date ? step.newDate : live.lastReconciled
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
        return try liveState(accountID: step.accountID, transactionIDs: step.transactionIDs, in: database, db: db)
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
        return TransactionLockBaseline(locks: try locks(ids, in: database, db: db))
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
        let ids = Set(messages.lazy.filter { $0.dataset == "transactions" }.map(\.row)).sorted()
        let live = try locks(ids, in: database, db: db)
        if let baseline = record.lockBaseline {
            return live.contains { baseline.locks[$0.key] != $0.value }
        }
        return try live.contains { id, lock in
            try !wasLocked(id, under: lock, when: record, in: database, db: db)
        }
    }

    /// For an action an older version recorded without its locks: whether the stored changes show the
    /// row locked under the same account and date once the action was written. False when they cannot tell.
    private static func wasLocked(
        _ id: String,
        under lock: TransactionLock,
        when record: BudgetActionRecord,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> Bool {
        // `rowid` is the order the changes arrived in. A timestamp is not: another device's change can
        // be older than the action and still have arrived after it.
        guard let end = record.forwardTimestampEnd,
              let position = try Int64.fetchOne(
                db, sql: "SELECT rowid FROM messages_crdt WHERE timestamp = ?", arguments: [end]
              ) else { return false }
        let columns = try TransactionRowColumns.resolve(in: database, db: db)
        func held(_ dataset: String, _ row: String, _ column: String, _ matches: (String) -> Bool) throws -> Bool {
            let cell: StatementArguments = [dataset, row, column, position]
            let changedSince = try Bool.fetchOne(db, sql: """
                SELECT EXISTS(SELECT 1 FROM messages_crdt WHERE dataset = ? AND row = ? AND column = ? AND rowid > ?)
                """, arguments: cell) ?? false
            guard changedSince else { return true }
            guard let stored = try String.fetchOne(db, sql: """
                SELECT CAST(value AS TEXT) FROM messages_crdt WHERE dataset = ? AND row = ? AND column = ? AND rowid <= ?
                ORDER BY timestamp DESC LIMIT 1
                """, arguments: cell) else { return false }
            return matches(try text(ActualSyncSQLiteValue(serialized: stored)))
        }
        return try held("transactions", id, "reconciled") { SQLiteValueCoercion.lenientBool($0) }
            && held("transactions", id, columns.account) { $0 == lock.accountID }
            && held("accounts", lock.accountID, "last_reconciled") { $0 == lock.reconciledDate }
    }

    private static func text(_ value: ActualSyncSQLiteValue) -> String {
        switch value {
        case .null: ""
        case .int(let value): String(value)
        case .double(let value): String(value)
        case .string(let value): value
        }
    }

    // MARK: Stored rows

    private struct StoredRow {
        let live: ReconciliationLiveState.Row
        let reconciledDate: String
    }

    private static func locks(
        _ ids: [String],
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> [String: TransactionLock] {
        try storedRows(ids, in: database, db: db).filter(\.value.live.isLocked).mapValues {
            TransactionLock(accountID: $0.live.accountID, reconciledDate: $0.reconciledDate)
        }
    }

    private static func liveState(
        accountID: String,
        transactionIDs: [String],
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> ReconciliationLiveState {
        ReconciliationLiveState(
            accountIsLive: try database.liveRowExists(table: "accounts", rowID: accountID, db: db),
            lastReconciled: try lastReconciled(accountID: accountID, in: database, db: db),
            rows: try storedRows(transactionIDs, in: database, db: db).mapValues(\.live),
            otherLineIDs: try otherLineIDs(of: transactionIDs, in: database, db: db)
        )
    }

    /// `body` once per chunk that fits SQLite's bound-variable limit.
    private static func forEachChunk(_ ids: [String], _ body: (_ ids: [String], _ marks: String) throws -> Void) rethrows {
        for start in stride(from: 0, to: ids.count, by: 500) {
            let chunk = Array(ids[start..<min(start + 500, ids.count)])
            try body(chunk, chunk.map { _ in "?" }.joined(separator: ","))
        }
    }

    private static func storedRows(
        _ ids: [String],
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> [String: StoredRow] {
        guard !ids.isEmpty, try database.tableExists("transactions", db: db) else { return [:] }
        let columns = try TransactionRowColumns.resolve(in: database, db: db)
        guard columns.hasReconciled else { return [:] }
        let hasDate = try hasReconciliationDate(in: database, db: db)
        var stored: [String: StoredRow] = [:]
        try forEachChunk(ids) { chunk, marks in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT t.id, t.\(columns.account) AS account, t.reconciled, t.amount,
                           \(columns.hasCleared ? "t.cleared" : "NULL") AS cleared,
                           \(columns.hasTombstone ? "t.tombstone" : "NULL") AS tombstone,
                           \(hasDate ? "a.last_reconciled" : "NULL") AS last_reconciled
                    FROM transactions t
                    \(hasDate ? "LEFT JOIN accounts a ON a.id = t.\(columns.account)" : "")
                    WHERE t.id IN (\(marks))
                    """,
                arguments: StatementArguments(chunk)
            )
            for row in rows {
                guard let id = SQLiteValueCoercion.text(row, "id") else { continue }
                stored[id] = StoredRow(
                    live: ReconciliationLiveState.Row(
                        accountID: SQLiteValueCoercion.text(row, "account") ?? "",
                        isLive: !(SQLiteValueCoercion.flag(row, "tombstone") ?? false),
                        isLocked: SQLiteValueCoercion.flag(row, "reconciled") ?? false,
                        facts: ReconciliationRowFacts(
                            amount: SQLiteValueCoercion.int(row, "amount"),
                            cleared: SQLiteValueCoercion.flag(row, "cleared") ?? false
                        )
                    ),
                    reconciledDate: SQLiteValueCoercion.text(row, "last_reconciled") ?? ""
                )
            }
        }
        return stored
    }

    /// Live split lines whose parent is one of `ids` and that are not among them.
    private static func otherLineIDs(
        of ids: [String],
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> [String] {
        guard !ids.isEmpty else { return [] }
        let columns = try TransactionRowColumns.resolve(in: database, db: db)
        guard columns.hasParentID else { return [] }
        var lines = Set<String>()
        try forEachChunk(ids) { chunk, marks in
            lines.formUnion(try String.fetchAll(
                db,
                sql: """
                    SELECT id FROM transactions
                    WHERE parent_id IN (\(marks)) AND \(database.predicateForLiveRows(columns: columns.all))
                    """,
                arguments: StatementArguments(chunk)
            ))
        }
        return lines.subtracting(ids).sorted()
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
