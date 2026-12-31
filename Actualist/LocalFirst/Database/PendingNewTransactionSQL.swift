import Foundation
import GRDB

enum PendingNewTransactionSource: String, Sendable {
    case remoteSync
    case bankSync
    case legacySettings
}

struct PendingNewTransactionCommit: Sendable {
    let transactionIDsByAccount: [String: [String]]
    let source: PendingNewTransactionSource
    let notificationID: String?
    let notificationAlreadyAcknowledged: Bool

    init(
        transactionIDsByAccount: [String: [String]],
        source: PendingNewTransactionSource,
        notificationID: String?,
        notificationAlreadyAcknowledged: Bool = false
    ) {
        self.transactionIDsByAccount = transactionIDsByAccount
        self.source = source
        self.notificationID = notificationID
        self.notificationAlreadyAcknowledged = notificationAlreadyAcknowledged
    }
}

enum PendingNewTransactionSQL {
    private static let pendingNewTransactionLegacyMigration = "pending-new-transactions-legacy-settings-v1"

    struct PendingNewTransactionDelivery: Equatable, Sendable {
        let notificationID: String
        let transactionIDs: [String]
    }

    static func preparePendingNewTransactionSchema(in queue: DatabaseQueue) throws {
        try queue.write { db in
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS actualist_pending_new_transactions (
                    transaction_id TEXT PRIMARY KEY,
                    account_id TEXT NOT NULL,
                    source TEXT NOT NULL,
                    detected_at REAL NOT NULL,
                    notification_id TEXT,
                    notification_acknowledged_at REAL,
                    reviewed_at REAL
                )
                """)
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS actualist_pending_new_transactions_review
                ON actualist_pending_new_transactions(reviewed_at, account_id)
                """)
            try db.execute(sql: """
                CREATE INDEX IF NOT EXISTS actualist_pending_new_transactions_delivery
                ON actualist_pending_new_transactions(notification_acknowledged_at, reviewed_at, detected_at)
                """)
        }
    }

    static func recordPendingNewTransactions(_ commit: PendingNewTransactionCommit, in database: isolated BudgetDatabase) throws {
        guard !commit.transactionIDsByAccount.isEmpty else { return }
        try database.queue.write { db in
            guard database.sessionWritesAllowed.load(ordering: .acquiring) else { throw CancellationError() }
            try recordPendingNewTransactions(commit, in: database, db: db)
        }
    }

    #if DEBUG
    /// Settings → Developer only. A review is kept for good, so nothing a sync observes can make a
    /// transaction new twice; this forgets the reviews of the chosen ones first. They are recorded as
    /// already delivered, so no alert follows. Every other marker stays as it is, delivered or not.
    /// Unless each one is still live in the account it was chosen from, nothing is written.
    static func recordChosenAsNew(_ transactionIDsByAccount: [String: [String]], in database: isolated BudgetDatabase) throws {
        try database.queue.write { db in
            guard database.sessionWritesAllowed.load(ordering: .acquiring) else { throw CancellationError() }
            let columns = try database.columnSet(for: "transactions", db: db)
            let split = TransactionSplitQueryExpressions(columns: columns)
            let accounts = try EntityNameMapSQL.names(table: "accounts", liveOnly: true, in: database, db: db)
            for (accountID, transactionIDs) in transactionIDsByAccount {
                for transactionID in transactionIDs {
                    let isLive = try Bool.fetchOne(
                        db,
                        sql: """
                            SELECT 1 FROM transactions t \(split.parentJoin())
                            WHERE t.id = ? AND \(split.qualifiedAccount) = ? AND \(split.liveEffectivePredicate())
                            """,
                        arguments: [transactionID, accountID]
                    ) ?? false
                    guard isLive, accounts[accountID] != nil else { throw NewMarkerError.transactionsChanged }
                    try db.execute(
                        sql: "DELETE FROM actualist_pending_new_transactions WHERE transaction_id = ? AND reviewed_at IS NOT NULL",
                        arguments: [transactionID]
                    )
                }
            }
            try recordPendingNewTransactions(.init(
                transactionIDsByAccount: transactionIDsByAccount, source: .remoteSync,
                notificationID: nil, notificationAlreadyAcknowledged: true
            ), in: database, db: db)
        }
    }
    #endif

    static func migrateLegacyPendingNewTransactions(_ transactionIDsByAccount: [String: [String]], in database: isolated BudgetDatabase) throws {
        try database.queue.write { db in
            guard database.sessionWritesAllowed.load(ordering: .acquiring) else { throw CancellationError() }
            try migrateLegacyPendingNewTransactions(transactionIDsByAccount, in: database, db: db)
        }
    }

    private static func migrateLegacyPendingNewTransactions(
        _ transactionIDsByAccount: [String: [String]],
        in database: isolated BudgetDatabase,
        db: Database
    ) throws {
        guard !(try BudgetDatabase.localMigrationApplied(
            Self.pendingNewTransactionLegacyMigration,
            in: db
        )) else { return }
        if !transactionIDsByAccount.isEmpty {
            try recordPendingNewTransactions(.init(
                transactionIDsByAccount: transactionIDsByAccount,
                source: .legacySettings,
                notificationID: nil,
                notificationAlreadyAcknowledged: true
            ), in: database, db: db)
        }
        try BudgetDatabase.recordLocalMigration(Self.pendingNewTransactionLegacyMigration, in: db)
    }

    @discardableResult
    static func recordPendingNewTransactions(
        _ commit: PendingNewTransactionCommit,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> BudgetDataChange {
        var change = BudgetDataChange.none
        let now = Date().timeIntervalSince1970
        let acknowledgedAt: Double? = commit.notificationAlreadyAcknowledged ? now : nil
        for (accountID, transactionIDs) in commit.transactionIDsByAccount {
            for transactionID in Set(transactionIDs) where !transactionID.isEmpty {
                // A reviewed row is a durable tombstone. Re-observing the same
                // transaction must never make it new again.
                try db.execute(
                    sql: """
                        INSERT OR IGNORE INTO actualist_pending_new_transactions
                            (transaction_id, account_id, source, detected_at, notification_id,
                             notification_acknowledged_at, reviewed_at)
                        VALUES (?, ?, ?, ?, ?, ?, NULL)
                        """,
                    arguments: [
                        transactionID,
                        accountID,
                        commit.source.rawValue,
                        now,
                        commit.notificationID,
                        acknowledgedAt
                    ]
                )
                if db.changesCount > 0 { change.insert(table: "actualist_pending_new_transactions") }
            }
        }
        return change
    }

    // A deletion (including an account deletion) can outlive its alert.
    // Both badge and delivery must see the same set of live transactions.
    private static func pendingRows(in database: isolated BudgetDatabase, db: Database) throws -> String {
        let columns = try database.columnSet(for: "transactions", db: db)
        return """
            FROM actualist_pending_new_transactions p
            JOIN transactions t ON t.id = p.transaction_id
            WHERE p.reviewed_at IS NULL AND \(database.predicateForLiveRows(columns: columns, tableAlias: "t"))
            """
    }

    static func pendingNewTransactionIDsByAccount(in database: isolated BudgetDatabase) throws -> [String: [String]] {
        try database.queue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT p.transaction_id, p.account_id
                \(try pendingRows(in: database, db: db))
                ORDER BY account_id, transaction_id
                """)
            return rows.reduce(into: [String: [String]]()) { result, row in
                guard let transactionID: String = row["transaction_id"],
                      let accountID: String = row["account_id"] else { return }
                result[accountID, default: []].append(transactionID)
            }
        }
    }

    static func pendingNewTransactionDelivery(in database: isolated BudgetDatabase) throws -> PendingNewTransactionDelivery? {
        try database.queue.read { db in
            let pending = try pendingRows(in: database, db: db)
            guard let notificationID = try String.fetchOne(db, sql: """
                SELECT notification_id
                \(pending)
                  AND notification_acknowledged_at IS NULL
                  AND notification_id IS NOT NULL
                ORDER BY detected_at, notification_id
                LIMIT 1
                """) else { return nil }
            let transactionIDs = try String.fetchAll(db, sql: """
                SELECT transaction_id
                \(pending)
                  AND notification_acknowledged_at IS NULL
                  AND notification_id IS NOT NULL
                ORDER BY transaction_id
                """)
            return PendingNewTransactionDelivery(
                notificationID: notificationID,
                transactionIDs: transactionIDs
            )
        }
    }

    static func acknowledgePendingNewTransactionDelivery(_ transactionIDs: [String], in database: isolated BudgetDatabase) throws {
        guard !transactionIDs.isEmpty else { return }
        let acknowledgedAt = Date().timeIntervalSince1970
        try database.queue.write { db in
            guard database.sessionWritesAllowed.load(ordering: .acquiring) else { throw CancellationError() }
            for transactionID in transactionIDs {
                try db.execute(
                    sql: """
                        UPDATE actualist_pending_new_transactions
                        SET notification_acknowledged_at = COALESCE(notification_acknowledged_at, ?)
                        WHERE transaction_id = ?
                        """,
                    arguments: [acknowledgedAt, transactionID]
                )
            }
        }
    }

    static func suppressPendingNewTransactionDeliveries(in database: isolated BudgetDatabase) throws {
        try database.queue.write { db in
            guard database.sessionWritesAllowed.load(ordering: .acquiring) else { throw CancellationError() }
            try db.execute(
                sql: """
                    UPDATE actualist_pending_new_transactions
                    SET notification_acknowledged_at = COALESCE(notification_acknowledged_at, ?)
                    WHERE notification_acknowledged_at IS NULL
                    """,
                arguments: [Date().timeIntervalSince1970]
            )
        }
    }

    static func transactionIDs(
        _ ids: Set<String>,
        hiddenBy query: TransactionFeedQuery,
        in database: isolated BudgetDatabase
    ) throws -> Set<String> {
        try database.queue.read { db in
            try TransactionQuerySQL.transactionIDs(ids, hiddenBy: query, in: database, db: db)
        }
    }

    /// `hiddenBy` limits the review to the IDs that filter still hides, decided in the write itself so
    /// a transaction that came to match it keeps its marker.
    static func migrateLegacyAndReviewPendingNewTransactions(
        _ legacyTransactionIDsByAccount: [String: [String]],
        transactionIDs: Set<String>,
        accountID: String?,
        hiddenBy query: TransactionFeedQuery? = nil,
        in database: isolated BudgetDatabase
    ) throws -> Int {
        try database.queue.write { db in
            guard database.sessionWritesAllowed.load(ordering: .acquiring) else { throw CancellationError() }
            try migrateLegacyPendingNewTransactions(legacyTransactionIDsByAccount, in: database, db: db)
            let reviewedAt = Date().timeIntervalSince1970
            var reviewedCount = 0
            let transactionIDs = try query.map {
                try TransactionQuerySQL.transactionIDs(transactionIDs, hiddenBy: $0, in: database, db: db)
            } ?? transactionIDs
            for transactionID in transactionIDs where !transactionID.isEmpty {
                if let accountID {
                    try db.execute(
                        sql: """
                            UPDATE actualist_pending_new_transactions
                            SET reviewed_at = COALESCE(reviewed_at, ?)
                            WHERE reviewed_at IS NULL AND transaction_id = ? AND account_id = ?
                            """,
                        arguments: [reviewedAt, transactionID, accountID]
                    )
                } else {
                    try db.execute(
                        sql: """
                            UPDATE actualist_pending_new_transactions
                            SET reviewed_at = COALESCE(reviewed_at, ?)
                            WHERE reviewed_at IS NULL AND transaction_id = ?
                            """,
                        arguments: [reviewedAt, transactionID]
                    )
                }
                reviewedCount += db.changesCount
            }
            return reviewedCount
        }
    }
}
