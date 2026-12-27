import Foundation
import GRDB

enum BankSyncRunSQL {
    static func commitBankSyncMessages(
        _ messages: [ActualSyncDecodedMessage],
        expectedLink: BankSyncLinkIdentity,
        firstSyncLegIDs: Set<String>? = nil,
        pendingNewTransactions: PendingNewTransactionCommit? = nil,
        expectedAbsentImportedIDs: ImportedIDAbsence? = nil,
        expectedMatchedRows: MatchedRowsUnchanged? = nil,
        in database: isolated BudgetDatabase
    ) throws -> LocalCommitResult<Void> {
        try Task.checkCancellation()
        return try database.commitLocalPlan { db in
            try database.validateLocalCommit(.init(
                mode: nil, bankLink: expectedLink, reconciledMutation: nil, templateRevision: nil, hold: nil,
                absentImportedIDs: expectedAbsentImportedIDs, matchedRows: expectedMatchedRows
            ), drafts: messages, action: nil, db: db)
            if let firstSyncLegIDs {
                // Use the same local-day cutoff as bankSyncOldestLiveTransactionDayID.
                let columns = try database.columnSet(for: "transactions", db: db)
                let split = TransactionSplitQueryExpressions(columns: columns)
                let liveIDs = try String.fetchAll(db, sql: """
                    SELECT id FROM transactions
                    WHERE \(split.account) = ? AND \(database.predicateForLiveRows(columns: columns)) AND date <= ?
                    """, arguments: [expectedLink.accountID, Int(BankSyncAmounts.todayDayID())])
                    + BankSyncLinkSQL.openingBalanceRowIDs(accountID: expectedLink.accountID, in: database, db: db)
                guard liveIDs.allSatisfy(firstSyncLegIDs.contains) else {
                    throw LocalFirstError.importedTransactionConflict
                }
            }
            return BudgetDatabase.LocalCommitPlan(
                drafts: messages, action: nil, outcome: (), pendingNewTransactions: pendingNewTransactions
            )
        }
    }

    /// Post-apply completion metadata. Successful downloads replace or clear
    /// current bank-balance evidence and advance `last_sync`; failed downloads
    /// preserve both while recording their status.
    static func makeBankSyncCompletionMessages(
        accountID: String,
        lastSyncEpochMilliseconds: Int64?,
        status: ActualBankSyncDurableStatus,
        balanceDisposition: BankSyncReview.BalanceDisposition,
        builder: inout LocalFirstSyncMessageBuilder,
        in database: isolated BudgetDatabase
    ) throws -> [ActualSyncDecodedMessage] {
        try database.queue.read { db in
            let columns = try database.columnSet(for: "accounts", db: db)
            var messages: [ActualSyncDecodedMessage] = []
            if columns.contains("bank_sync_status") {
                messages.append(try builder.makeMessage(
                    dataset: "accounts",
                    row: accountID,
                    column: "bank_sync_status",
                    value: .string(status.rawValue)
                ))
            }
            if let lastSyncEpochMilliseconds, columns.contains("last_sync") {
                messages.append(try builder.makeMessage(
                    dataset: "accounts",
                    row: accountID,
                    column: "last_sync",
                    value: .string(String(lastSyncEpochMilliseconds))
                ))
            }
            if columns.contains("balance_current") {
                switch balanceDisposition {
                case .set(let minorUnits):
                    messages.append(try builder.makeMessage(
                        dataset: "accounts",
                        row: accountID,
                        column: "balance_current",
                        value: .int(Int64(minorUnits))
                    ))
                case .clear:
                    messages.append(try builder.makeMessage(
                        dataset: "accounts",
                        row: accountID,
                        column: "balance_current",
                        value: .null
                    ))
                case .preserve:
                    break
                }
            }
            return messages
        }
    }

    /// Income category for a starting-balance row: the one named Starting
    /// Balances, else the first income category (`getStartingBalancePayee`,
    /// accounts/payees.ts). `nil` when the budget has no live income category.
    private static func bankSyncIncomeCategoryID(in database: isolated BudgetDatabase) throws -> String? {
        try database.queue.read { db in
            guard try database.tableExists("categories", db: db) else { return nil }
            let columns = try database.columnSet(for: "categories", db: db)
            let order = columns.contains("sort_order") ? "sort_order" : "lower(name)"
            return try String.fetchOne(
                db,
                sql: """
                    SELECT id FROM categories
                    WHERE is_income = 1 AND \(database.predicateForLiveRows(columns: columns))
                    ORDER BY lower(name) = 'starting balances' DESC, \(order) LIMIT 1
                    """
            )
        }
    }

    // MARK: - Message builders (Phase 3)

    /// Opening-balance row: Starting Balance payee, income category only for
    /// on-budget accounts, rules skipped (`applyRules: false`), and the
    /// `starting_balance_flag` marker when the schema carries it.
    static func makeBankSyncOpeningBalanceMessages(
        transactionID: String,
        accountID: String,
        openingBalance: BankSyncReconciliation.OpeningBalance,
        onBudget: Bool,
        sortOrder: Double,
        builder: inout LocalFirstSyncMessageBuilder,
        in database: isolated BudgetDatabase
    ) throws -> [ActualSyncDecodedMessage] {
        let (payeeID, payeeMessages) = try TransactionCreationSQL.resolveOrCreatePayeeMessages(
            selectedPayeeID: nil,
            payeeName: "Starting Balance",
            builder: &builder,
            in: database
        )
        guard let date = BankSyncAmounts.date(fromDayID: openingBalance.dayID) else {
            throw LocalFirstError.invalidLocalWrite("invalid opening balance date")
        }
        var draft = TransactionDraft(
            accountID: accountID,
            date: date,
            amountMinorUnits: openingBalance.amountMinorUnits,
            payeeID: payeeID,
            payeeName: "Starting Balance",
            categoryID: onBudget ? try bankSyncIncomeCategoryID(in: database) : nil,
            notes: nil,
            cleared: true,
            isTransfer: false
        )
        draft.sortOrder = sortOrder
        let transactionMessages = try TransactionCreationSQL.createSimpleTransactionMessages(
            draft,
            transactionID: transactionID,
            payeeID: payeeID,
            allowsZeroAmount: true,
            builder: &builder,
            in: database
        )
        let flagMessage: [ActualSyncDecodedMessage] = try database.queue.read { db in
            let columns = try database.columnSet(for: "transactions", db: db)
            guard columns.contains("starting_balance_flag") else { return [] }
            return [try builder.makeMessage(
                dataset: "transactions",
                row: transactionID,
                column: "starting_balance_flag",
                value: .int(1)
            )]
        }
        return payeeMessages + transactionMessages + flagMessage
    }

    // Older versions upsert the same row without touching the optional column.
    // Pair its contents with the exact SQLite timestamp to reject a stale tally after a downgrade.
    private struct StoredTally: Codable {
        let finishedAt: Double
        let tally: BankSyncRunTally
    }

    /// Device-local record of the last finished Bank Sync run. The `actualist_`
    /// table is never part of CRDT sync, so the record stays on this device and
    /// with this budget.
    static func bankSyncLastRun(in database: isolated BudgetDatabase) throws -> BankSyncLastRun? {
        try database.queue.read { db in
            guard try database.tableExists("actualist_bank_sync_last_run", db: db),
                  let row = try Row.fetchOne(
                    db,
                    sql: "SELECT * FROM actualist_bank_sync_last_run WHERE id = 1"
                  ),
                  let finishedAt = row["finished_at"] as Double?,
                  let trigger = (row["trigger"] as String?).flatMap(BankSyncLastRun.Trigger.init(rawValue:)),
                  let summary = row["summary"] as String? else {
                return nil
            }
            let cell: DatabaseValue? = row["tally"]
            let tally: BankSyncRunTally?
            if case .blob(let data)? = cell?.storage,
               let stored = try? JSONDecoder().decode(StoredTally.self, from: data),
               stored.finishedAt == finishedAt, stored.tally.hasValidCounts(for: trigger) {
                tally = stored.tally
            } else {
                tally = nil
            }
            return BankSyncLastRun(
                finishedAt: Date(timeIntervalSince1970: finishedAt),
                trigger: trigger,
                summary: summary,
                // A table written before this column existed has no `failure` value.
                failure: (row["failure"] as String?).flatMap(BankSyncWholeRequestFailure.init(rawValue:)),
                tally: tally
            )
        }
    }

    /// The budget's synced `bank-sync-interval`, in minutes.
    static func bankSyncIntervalPreference(in database: isolated BudgetDatabase) throws -> String? {
        try database.queue.read { db in
            try SyncedPreferences.value(.bankSyncInterval, in: database, db: db)
        }
    }

    /// When a background run on this device last asked SimpleFIN for
    /// transactions. Kept beside the last run in the budget's local database
    /// and never synced.
    static func simpleFINBackgroundAttempt(in database: isolated BudgetDatabase) throws -> Date? {
        try database.queue.read { db in
            guard try database.tableExists("actualist_simplefin_background_attempt", db: db) else { return nil }
            return try Double.fetchOne(
                db,
                sql: "SELECT attempted_at FROM actualist_simplefin_background_attempt WHERE id = 1"
            ).map(Date.init(timeIntervalSince1970:))
        }
    }

    static func saveSimpleFINBackgroundAttempt(_ date: Date, in database: isolated BudgetDatabase) throws {
        try database.queue.write { db in
            guard database.sessionWritesAllowed.load(ordering: .acquiring) else { throw CancellationError() }
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS actualist_simplefin_background_attempt (
                    id INTEGER PRIMARY KEY CHECK (id = 1),
                    attempted_at REAL NOT NULL
                )
                """)
            // Invalidate the cached miss. Caching true here would survive a transaction rollback.
            database.tableExistsCache["actualist_simplefin_background_attempt"] = nil
            try db.execute(
                sql: """
                    INSERT INTO actualist_simplefin_background_attempt (id, attempted_at)
                    VALUES (1, ?)
                    ON CONFLICT(id) DO UPDATE SET attempted_at = excluded.attempted_at
                    """,
                arguments: [date.timeIntervalSince1970]
            )
        }
    }

    static func saveBankSyncLastRun(_ run: BankSyncLastRun, in database: isolated BudgetDatabase) throws {
        try database.queue.write { db in
            guard database.sessionWritesAllowed.load(ordering: .acquiring) else { throw CancellationError() }
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS actualist_bank_sync_last_run (
                    id INTEGER PRIMARY KEY CHECK (id = 1),
                    finished_at REAL NOT NULL,
                    trigger TEXT NOT NULL,
                    summary TEXT NOT NULL,
                    failure TEXT,
                    tally BLOB
                )
                """)
            let columns = try db.columns(in: "actualist_bank_sync_last_run").map(\.name)
            if !columns.contains("tally") {
                try db.execute(sql: "ALTER TABLE actualist_bank_sync_last_run ADD COLUMN tally BLOB")
            }
            if !columns.contains("failure") {
                try db.execute(sql: "ALTER TABLE actualist_bank_sync_last_run ADD COLUMN failure TEXT")
            }
            // Invalidate the cached miss. Caching true here would survive a transaction rollback.
            database.tableExistsCache["actualist_bank_sync_last_run"] = nil
            let finishedAt = run.finishedAt.timeIntervalSince1970
            let tally = try run.tally.map { try JSONEncoder().encode(StoredTally(finishedAt: finishedAt, tally: $0)) }
            try db.execute(
                sql: """
                    INSERT INTO actualist_bank_sync_last_run (id, finished_at, trigger, summary, failure, tally)
                    VALUES (1, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        finished_at = excluded.finished_at,
                        trigger = excluded.trigger,
                        summary = excluded.summary,
                        failure = excluded.failure,
                        tally = excluded.tally
                    """,
                arguments: [finishedAt, run.trigger.rawValue, run.summary, run.failure?.rawValue, tally]
            )
        }
    }
}
