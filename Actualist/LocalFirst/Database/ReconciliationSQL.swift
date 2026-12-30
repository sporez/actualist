import Foundation
import GRDB

enum ReconciliationSQL {
    static func accountReconciliationSnapshot(accountID: String, in database: isolated BudgetDatabase) throws -> AccountReconciliationSnapshot {
        let requestedAccountID = accountID.trimmingCharacters(in: .whitespacesAndNewlines)
        return try database.queue.read { db in
            guard !requestedAccountID.isEmpty,
                  try database.tableExists("accounts", db: db) else {
                return unavailableReconciliationSnapshot(
                    accountID: requestedAccountID,
                    reason: .missingAccountSchema
                )
            }

            let accountColumns = try database.columnSet(for: "accounts", db: db)
            guard accountColumns.isSuperset(of: ["id", "name"]) else {
                return unavailableReconciliationSnapshot(
                    accountID: requestedAccountID,
                    reason: .missingAccountSchema
                )
            }

            let accountRow = try Row.fetchOne(
                db,
                sql: """
                    SELECT name,
                           \(database.column("balance_current", fallback: "NULL", columns: accountColumns)) AS balance_current,
                           \(database.column("last_reconciled", fallback: "NULL", columns: accountColumns)) AS last_reconciled
                    FROM accounts
                    WHERE id = ? AND \(database.predicateForLiveRows(columns: accountColumns))
                    LIMIT 1
                    """,
                arguments: [requestedAccountID]
            )
            guard let accountRow else {
                return unavailableReconciliationSnapshot(
                    accountID: requestedAccountID,
                    reason: .accountNotFound
                )
            }

            let accountName = accountRow["name"] as String? ?? ""
            guard accountColumns.contains("last_reconciled") else {
                return unavailableReconciliationSnapshot(
                    accountID: requestedAccountID,
                    accountName: accountName,
                    reason: .missingLastReconciledColumn
                )
            }
            guard try database.tableExists("transactions", db: db) else {
                return unavailableReconciliationSnapshot(
                    accountID: requestedAccountID,
                    accountName: accountName,
                    reason: .missingTransactionSchema
                )
            }

            let transactionColumns = try database.columnSet(for: "transactions", db: db)
            guard transactionColumns.contains("amount"),
                  transactionColumns.contains("cleared"),
                  transactionColumns.contains("reconciled"),
                  TransactionRowColumns.account(in: transactionColumns) != nil else {
                return unavailableReconciliationSnapshot(
                    accountID: requestedAccountID,
                    accountName: accountName,
                    reason: .missingTransactionSchema
                )
            }

            let split = TransactionSplitQueryExpressions(columns: transactionColumns)
            let workingBalance = try reconciliationBalance(
                accountID: requestedAccountID,
                split: split,
                splitMode: .inline,
                clearedOnly: false,
                db: db
            )
            let clearedBalance = try reconciliationBalance(
                accountID: requestedAccountID,
                split: split,
                splitMode: .none,
                clearedOnly: true,
                db: db
            )

            return AccountReconciliationSnapshot(
                accountID: requestedAccountID,
                accountName: accountName,
                workingBalance: workingBalance,
                clearedBalance: clearedBalance,
                lastSyncedBalance: SQLiteValueCoercion.exactInt(accountRow["balance_current"]),
                lastReconciledMilliseconds: SQLiteValueCoercion.exactInt64(accountRow["last_reconciled"]),
                capability: .available
            )
        }
    }

    static func createReconciliationAdjustment(
        accountID: String,
        targetBalance: Int,
        now: Date,
        transactionID: String = UUID().uuidString,
        in database: isolated BudgetDatabase
    ) throws -> AccountReconciliationDatabaseWrite {
        let snapshot = try requireReconciliationSnapshot(accountID: accountID, in: database)
        let calculation = AccountReconciliationCalculation(
            targetBalance: targetBalance,
            clearedBalance: snapshot.clearedBalance
        )
        guard let difference = calculation.difference else {
            throw AccountReconciliationCommandError.differenceOverflow
        }
        guard difference != 0 else {
            throw AccountReconciliationCommandError.alreadyBalanced
        }

        var draft = TransactionDraft(
            accountID: snapshot.accountID,
            date: now,
            amountMinorUnits: difference,
            payeeID: nil,
            payeeName: "",
            categoryID: nil,
            notes: "Reconciliation balance adjustment",
            cleared: true,
            isTransfer: false,
            sortOrder: now.timeIntervalSince1970 * 1_000
        )
        let preview = try RulePreviewSQL.previewRules(for: draft, in: database)
        if preview.deletesTransaction {
            return AccountReconciliationDatabaseWrite(
                changed: ChangedResources(accounts: [], months: [], transactions: []),
                committed: false,
                change: .none
            )
        }
        let defaultNotes = draft.notes
        draft = TransactionRulePreviewProjection.applying(preview, to: draft)
        // A rule that clears notes (nil, or "" since rules store an empty note
        // as Actual does) keeps the default adjustment note (intended OP-17).
        if (draft.notes ?? "").isEmpty, (preview.notes ?? "").isEmpty {
            draft = draft.withNotes(defaultNotes)
        }

        var builder = LocalFirstSyncMessageBuilder()
        let write: BudgetDatabase.TransactionWriteResult
        let graph: BudgetTransactionGraph
        if draft.isSplit {
            write = try SplitFamilySQL.createSplitFamilyWrite(
                draft: draft,
                parentTransactionID: transactionID,
                payeeID: draft.payeeID,
                builder: &builder,
                in: database
            )
            graph = .split(childIDs: write.affectedTransactionIDs.filter { $0 != transactionID })
        } else if let payeeID = draft.payeeID,
                  try reconciliationTransferDestination(payeeID: payeeID, in: database) != nil {
            let transfer = try TransactionCreationSQL.createTransferTransactionMessages(
                draft: draft,
                sourceTransactionID: transactionID,
                payeeID: payeeID,
                builder: &builder,
                in: database
            )
            write = BudgetDatabase.TransactionWriteResult(
                messages: transfer.messages,
                affectedAccountIDs: [draft.accountID, transfer.destinationAccountID],
                affectedTransactionIDs: [transactionID, transfer.pairedTransactionID]
            )
            graph = .transfer(pairedID: transfer.pairedTransactionID)
        } else {
            write = try reconciliationSimpleTransactionWrite(
                draft: draft,
                transactionID: transactionID,
                builder: &builder,
                in: database
            )
            graph = .simple
        }
        let affectedAccounts = Set(write.affectedAccountIDs + [snapshot.accountID, draft.accountID])
        let affectedTransactions = Set(write.affectedTransactionIDs + [transactionID])
        let change = try database.commitUserAction(
            write.messages,
            descriptor: .createTransaction(CreateTransactionDescriptor(
                month: draft.month.rawValue,
                amount: draft.amountMinorUnits,
                payeeName: nil,
                categoryID: draft.categoryID,
                primaryTransactionID: transactionID,
                transactionIDs: affectedTransactions.sorted(),
                graph: graph,
                createdPayeeID: nil
            )),
            source: .ui,
            now: now
        ).change
        return AccountReconciliationDatabaseWrite(
            changed: ChangedResources(
                accounts: affectedAccounts.sorted(),
                months: [draft.month.rawValue],
                transactions: affectedTransactions.sorted()
            ),
            committed: true,
            change: change
        )
    }

    static func finishReconciliation(
        accountID: String,
        targetBalance: Int,
        now: Date,
        in database: isolated BudgetDatabase
    ) throws -> AccountReconciliationDatabaseWrite {
        let snapshot = try requireReconciliationSnapshot(accountID: accountID, in: database)
        let calculation = AccountReconciliationCalculation(
            targetBalance: targetBalance,
            clearedBalance: snapshot.clearedBalance
        )
        guard calculation.difference != nil else {
            throw AccountReconciliationCommandError.differenceOverflow
        }
        guard calculation.canLockTransactions else {
            throw AccountReconciliationCommandError.balanceChanged
        }

        let rows = try reconciliationRows(
            accountID: snapshot.accountID,
            reconciled: false,
            clearedOnly: true,
            in: database
        )
        let dateStep = dateAction(snapshot, now: now)
        var builder = LocalFirstSyncMessageBuilder()
        var messages = try rows.map {
            try builder.makeMessage(
                dataset: "transactions",
                row: $0.id,
                column: "reconciled",
                value: .bool(true)
            )
        }
        messages.append(try lastReconciledMessage(
            accountID: snapshot.accountID,
            now: now,
            builder: &builder
        ))
        // The lock and the date are written together. A Done that locks nothing is one undo step,
        // as in Actual.
        let change = try database.commitLocalPlan(now: now) { _ in
            rows.isEmpty
                ? BudgetDatabase.LocalCommitPlan(drafts: messages, action: dateStep, outcome: ())
                : BudgetDatabase.LocalCommitPlan(
                    drafts: messages, action: lockAction(.lock, rows: rows, snapshot: snapshot),
                    laterAction: dateStep, outcome: ()
                )
        }.change
        return AccountReconciliationDatabaseWrite(
            changed: ChangedResources(
                accounts: [snapshot.accountID],
                months: Set(rows.map(\.month)).sorted(),
                transactions: rows.map(\.id).sorted()
            ),
            committed: true,
            change: change
        )
    }

    static func exitReconciliation(
        accountID: String,
        now: Date,
        in database: isolated BudgetDatabase
    ) throws -> AccountReconciliationDatabaseWrite {
        let snapshot = try requireReconciliationSnapshot(accountID: accountID, in: database)
        var builder = LocalFirstSyncMessageBuilder()
        let message = try lastReconciledMessage(
            accountID: snapshot.accountID,
            now: now,
            builder: &builder
        )
        let change = try database.commitUserAction(
            [message], descriptor: dateAction(snapshot, now: now).descriptor, source: .ui, now: now
        ).change
        return AccountReconciliationDatabaseWrite(
            changed: ChangedResources(
                accounts: [snapshot.accountID],
                months: [],
                transactions: []
            ),
            committed: true,
            change: change
        )
    }

    static func unlockReconciledTransaction(
        accountID: String,
        transactionID: String,
        now: Date,
        in database: isolated BudgetDatabase
    ) throws -> AccountReconciliationDatabaseWrite {
        let snapshot = try requireReconciliationSnapshot(accountID: accountID, in: database)
        let rows = try reconciliationFamilyRows(
            accountID: snapshot.accountID,
            transactionID: transactionID,
            in: database
        )
        guard !rows.isEmpty else {
            throw AccountReconciliationCommandError.transactionNotFound
        }
        let reconciledRows = rows.filter(\.reconciled)
        guard !reconciledRows.isEmpty else {
            return AccountReconciliationDatabaseWrite(
                changed: ChangedResources(accounts: [], months: [], transactions: []),
                committed: false,
                change: .none
            )
        }

        var builder = LocalFirstSyncMessageBuilder()
        let messages = try reconciledRows.map {
            try builder.makeMessage(
                dataset: "transactions",
                row: $0.id,
                column: "reconciled",
                value: .bool(false)
            )
        }
        let change = try database.commitUserAction(
            messages, descriptor: lockAction(.unlock, rows: reconciledRows, snapshot: snapshot).descriptor,
            source: .ui, now: now
        ).change
        return AccountReconciliationDatabaseWrite(
            changed: ChangedResources(
                accounts: [snapshot.accountID],
                months: Set(rows.map(\.month)).sorted(),
                transactions: reconciledRows.map(\.id).sorted()
            ),
            committed: true,
            change: change
        )
    }

    private static func lockAction(
        _ operation: ReconciliationBudgetOperation,
        rows: [ReconciliationRow],
        snapshot: AccountReconciliationSnapshot
    ) -> ActionLogCommit {
        ActionLogCommit(
            descriptor: .reconciliation(ReconciliationActionDescriptor(
                operation: operation, accountID: snapshot.accountID, accountName: snapshot.accountName,
                transactionIDs: rows.map(\.id).sorted(), transactionCount: Set(rows.map(\.rootID)).count
            )),
            source: .ui, actionID: UUID().uuidString
        )
    }

    private static func dateAction(_ snapshot: AccountReconciliationSnapshot, now: Date) -> ActionLogCommit {
        ActionLogCommit(
            descriptor: .reconciliation(ReconciliationActionDescriptor(
                operation: .date, accountID: snapshot.accountID, accountName: snapshot.accountName,
                newDate: storedDate(now)
            )),
            source: .ui, actionID: UUID().uuidString
        )
    }

    /// `last_reconciled` as Actual stores it: milliseconds, as text.
    private static func storedDate(_ now: Date) -> String {
        String(Int64(now.timeIntervalSince1970 * 1_000))
    }

    private struct ReconciliationRow {
        let id: String
        /// The split parent, or the row itself.
        let rootID: String
        let month: String
        let reconciled: Bool
    }

    private static func requireReconciliationSnapshot(
        accountID: String,
        in database: isolated BudgetDatabase
    ) throws -> AccountReconciliationSnapshot {
        let snapshot = try accountReconciliationSnapshot(accountID: accountID, in: database)
        if case .unavailable(let reason) = snapshot.capability {
            throw AccountReconciliationCommandError.unavailable(reason)
        }
        return snapshot
    }

    private static func reconciliationSimpleTransactionWrite(
        draft: TransactionDraft,
        transactionID: String,
        builder: inout LocalFirstSyncMessageBuilder,
        in database: isolated BudgetDatabase
    ) throws -> BudgetDatabase.TransactionWriteResult {
        try database.queue.read { db in
            let columns = try TransactionRowColumns.resolve(in: database, db: db)
            if try database.tableExists("accounts", db: db),
               try !database.liveRowExists(table: "accounts", rowID: draft.accountID, db: db) {
                throw LocalFirstError.invalidLocalWrite("missing account")
            }
            if let categoryID = draft.categoryID,
               try database.tableExists("categories", db: db),
               try !database.liveRowExists(table: "categories", rowID: categoryID, db: db) {
                throw LocalFirstError.invalidLocalWrite("missing category")
            }
            if let payeeID = draft.payeeID,
               try database.tableExists("payees", db: db),
               try !database.liveRowExists(table: "payees", rowID: payeeID, db: db) {
                throw LocalFirstError.invalidLocalWrite("missing payee")
            }
            let messages = try columns.rowMessages(
                rowID: transactionID,
                accountID: draft.accountID,
                dateValue: BudgetDatabase.actualDateValue(draft.date),
                amountMinorUnits: draft.amountMinorUnits,
                payeeID: draft.payeeID,
                categoryID: draft.categoryID,
                notes: draft.notes,
                cleared: draft.cleared,
                reconciled: false,
                isParent: false,
                parentID: nil,
                isChild: false,
                transferID: nil,
                sortOrder: draft.sortOrder,
                builder: &builder,
                scheduleID: draft.scheduleID,
                cells: .snapshot
            )
            return BudgetDatabase.TransactionWriteResult(
                messages: messages,
                affectedAccountIDs: [draft.accountID],
                affectedTransactionIDs: [transactionID]
            )
        }
    }

    private static func reconciliationTransferDestination(payeeID: String, in database: isolated BudgetDatabase) throws -> String? {
        try database.queue.read { db in
            try TransferSQL.transferAccountID(ifPayee: payeeID, in: database, db: db)
        }
    }

    private static func reconciliationRows(
        accountID: String,
        reconciled: Bool,
        clearedOnly: Bool,
        in database: isolated BudgetDatabase
    ) throws -> [ReconciliationRow] {
        try database.queue.read { db in
            let columns = try database.columnSet(for: "transactions", db: db)
            let split = TransactionSplitQueryExpressions(columns: columns)
            var conditions = [
                split.liveEffectivePredicate(),
                "\(split.qualifiedAccount) = ?",
                "\(split.qualifiedReconciled) = ?",
            ]
            if clearedOnly {
                conditions.append("\(split.qualifiedCleared) != 0")
            }
            return try Row.fetchAll(
                db,
                sql: """
                    SELECT t.id, \(split.effectiveParentID) AS parent_id, \(split.qualifiedDate) AS date,
                           \(split.qualifiedReconciled) AS reconciled
                    FROM transactions t
                    \(split.parentJoin())
                    WHERE \(conditions.joined(separator: " AND "))
                    """,
                arguments: [accountID, reconciled ? 1 : 0]
            ).compactMap(reconciliationRow)
        }
    }

    private static func reconciliationFamilyRows(
        accountID: String,
        transactionID: String,
        in database: isolated BudgetDatabase
    ) throws -> [ReconciliationRow] {
        let requestedID = transactionID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !requestedID.isEmpty else { return [] }
        return try database.queue.read { db in
            let columns = try database.columnSet(for: "transactions", db: db)
            let split = TransactionSplitQueryExpressions(columns: columns)
            let target = try Row.fetchOne(
                db,
                sql: """
                    SELECT t.id, \(split.effectiveParentID) AS parent_id
                    FROM transactions t
                    \(split.parentJoin())
                    WHERE t.id = ?
                      AND \(split.qualifiedAccount) = ?
                      AND \(split.liveEffectivePredicate())
                    LIMIT 1
                    """,
                arguments: [requestedID, accountID]
            )
            guard let target else { return [] }
            let rootID = (target["parent_id"] as String?) ?? requestedID
            return try Row.fetchAll(
                db,
                sql: """
                    SELECT t.id, \(split.effectiveParentID) AS parent_id, \(split.qualifiedDate) AS date,
                           \(split.qualifiedReconciled) AS reconciled
                    FROM transactions t
                    \(split.parentJoin())
                    WHERE (t.id = ? OR \(split.effectiveParentID) = ?)
                      AND \(split.qualifiedAccount) = ?
                      AND \(split.liveEffectivePredicate())
                    """,
                arguments: [rootID, rootID, accountID]
            ).compactMap(reconciliationRow)
        }
    }

    private static func reconciliationRow(_ row: Row) -> ReconciliationRow? {
        guard let id = row["id"] as String?,
              let packedDate = SQLiteValueCoercion.exactInt(row["date"]) else {
            return nil
        }
        return ReconciliationRow(
            id: id,
            rootID: (row["parent_id"] as String?) ?? id,
            month: YearMonth.id(year: packedDate / 10_000, month: (packedDate / 100) % 100),
            reconciled: SQLiteValueCoercion.lenientBool(row["reconciled"])
        )
    }

    private static func lastReconciledMessage(
        accountID: String,
        now: Date,
        builder: inout LocalFirstSyncMessageBuilder
    ) throws -> ActualSyncDecodedMessage {
        try builder.makeMessage(
            dataset: "accounts",
            row: accountID,
            column: "last_reconciled",
            value: .string(storedDate(now))
        )
    }

    private static func reconciliationBalance(
        accountID: String,
        split: TransactionSplitQueryExpressions,
        splitMode: TransactionSplitQueryMode,
        clearedOnly: Bool,
        db: Database
    ) throws -> Int {
        var conditions = [
            split.liveEffectivePredicate(),
            split.splitModePredicate(splitMode),
            "\(split.qualifiedAccount) = ?",
        ]
        if clearedOnly {
            conditions.append("\(split.qualifiedCleared) != 0")
        }
        let row = try Row.fetchOne(
            db,
            sql: """
                SELECT SUM(\(split.qualifiedAmount)) AS balance
                FROM transactions t
                \(split.parentJoin())
                WHERE \(conditions.joined(separator: " AND "))
                """,
            arguments: [accountID]
        )
        return SQLiteValueCoercion.exactInt(row?["balance"]) ?? 0
    }

    private static func unavailableReconciliationSnapshot(
        accountID: String,
        accountName: String = "",
        reason: AccountReconciliationUnavailableReason
    ) -> AccountReconciliationSnapshot {
        AccountReconciliationSnapshot(
            accountID: accountID,
            accountName: accountName,
            workingBalance: 0,
            clearedBalance: 0,
            lastSyncedBalance: nil,
            lastReconciledMilliseconds: nil,
            capability: .unavailable(reason)
        )
    }
}
