import Foundation
import GRDB

extension WalletAccessError: LocalCommitPassthroughError {}

/// This per-budget table is excluded from exports and sync. Neither a picker
/// suggestion nor a remote change can create a Wallet authorization.
enum WalletLinkSQL {
    private static let linkChange = BudgetDataChange(tables: ["actualist_wallet_links"], scope: .tables)

    static func links(
        scope: String, in database: isolated BudgetDatabase
    ) throws -> (links: [WalletLink], currency: BudgetCurrency) {
        try database.queue.read { db in
            let currency = try BudgetCurrencySQL.budgetCurrency(in: database, db: db)
            guard try SQLiteSchema.tableExists("actualist_wallet_links", in: db) else { return ([], currency) }
            let links = try Data.fetchAll(db, sql: """
                SELECT payload FROM actualist_wallet_links WHERE scope = ? ORDER BY rowid
                """, arguments: [scope]).map { try JSONDecoder().decode(WalletLink.self, from: $0) }
            return (links, currency)
        }
    }

    /// Checked inside the SimpleFIN link commit, including when two sheets
    /// were opened before either of them saved its selection.
    static func requireUnoccupied(accountID: String, scope: String?, db: Database) throws {
        guard try SQLiteSchema.tableExists("actualist_wallet_links", in: db) else { return }
        if try Int.fetchOne(db, sql: """
            SELECT 1 FROM actualist_wallet_links WHERE destination = ? AND (? IS NULL OR scope = ?) LIMIT 1
            """, arguments: [accountID, scope, scope]) != nil {
            throw WalletAccessError.destinationChanged
        }
    }

    static func save(_ links: [WalletLink], scope: String, in database: isolated BudgetDatabase) throws -> BudgetDataChange {
        try Task.checkCancellation()
        guard database.sessionWritesAllowed.load(ordering: .acquiring) else { throw CancellationError() }
        try database.queue.write { db in
            try db.execute(sql: """
                CREATE TABLE IF NOT EXISTS actualist_wallet_links (
                    scope TEXT NOT NULL, id TEXT PRIMARY KEY, source TEXT NOT NULL,
                    destination TEXT NOT NULL, payload BLOB NOT NULL,
                    UNIQUE(scope, source), UNIQUE(scope, destination)
                )
                """)
            for link in links {
                try validateDestination(link, in: database, db: db)
                try db.execute(sql: """
                    INSERT OR IGNORE INTO actualist_wallet_links(scope, id, source, destination, payload)
                    VALUES (?, ?, ?, ?, ?)
                    """, arguments: [scope, link.id.uuidString, link.source.id.uuidString,
                                     link.accountID, try JSONEncoder().encode(link)])
                guard db.changesCount == 1 else { throw WalletAccessError.destinationChanged }
            }
        }
        return linkChange
    }

    static func remove(_ link: WalletLink, scope: String, in database: isolated BudgetDatabase) throws -> BudgetDataChange {
        try Task.checkCancellation()
        guard database.sessionWritesAllowed.load(ordering: .acquiring) else { throw CancellationError() }
        return try database.queue.write { db in
            try db.execute(sql: "DELETE FROM actualist_wallet_links WHERE scope = ? AND id = ?",
                           arguments: [scope, link.id.uuidString])
            return db.changesCount == 0 ? .none : linkChange
        }
    }

    /// Called only inside the local account deletion transaction.
    static func removeDestination(_ accountID: String, scope: String, db: Database) throws -> BudgetDataChange {
        guard try SQLiteSchema.tableExists("actualist_wallet_links", in: db) else { return .none }
        try db.execute(sql: "DELETE FROM actualist_wallet_links WHERE scope = ? AND destination = ?",
                       arguments: [scope, accountID])
        return db.changesCount == 0 ? .none : linkChange
    }

    private static func current(_ link: WalletLink, scope: String, db: Database) throws -> WalletLink {
        guard let payload = try Data.fetchOne(db, sql: """
            SELECT payload FROM actualist_wallet_links WHERE scope = ? AND id = ?
            """, arguments: [scope, link.id.uuidString]) else { throw WalletAccessError.destinationChanged }
        return try JSONDecoder().decode(WalletLink.self, from: payload)
    }

    /// A mounted screen can predate a background result. Start from the
    /// latest status, but never follow a replacement authorization.
    static func consent(
        _ link: WalletLink, scope: String, in database: isolated BudgetDatabase
    ) throws -> WalletLink {
        try database.queue.read { db in
            let saved = try current(link, scope: scope, db: db)
            guard saved.id == link.id, saved.source == link.source,
                  saved.accountID == link.accountID, saved.cutoff == link.cutoff else {
                throw WalletAccessError.destinationChanged
            }
            try validateDestination(saved, in: database, db: db)
            return saved
        }
    }

    /// Once a download has begun its exact baseline protects against a
    /// concurrent commit, including a successful run without new activity.
    private static func requireCurrent(_ link: WalletLink, scope: String, db: Database) throws {
        guard try current(link, scope: scope, db: db) == link else { throw WalletAccessError.destinationChanged }
    }

    static func validate(_ link: WalletLink, scope: String, in database: isolated BudgetDatabase) throws {
        try database.queue.read { db in
            try requireCurrent(link, scope: scope, db: db)
            try validateDestination(link, in: database, db: db)
        }
    }

    static func recordFailure(
        _ error: WalletAccessError, for link: WalletLink, scope: String, in database: isolated BudgetDatabase
    ) throws -> BudgetDataChange {
        try Task.checkCancellation()
        guard database.sessionWritesAllowed.load(ordering: .acquiring) else { throw CancellationError() }
        try database.queue.write { db in
            try requireCurrent(link, scope: scope, db: db)
            var failed = link
            failed.result = error.errorDescription
            try update(failed, db: db)
        }
        return linkChange
    }

    private static func update(_ link: WalletLink, db: Database) throws {
        try db.execute(sql: "UPDATE actualist_wallet_links SET payload = ? WHERE id = ?",
                       arguments: [try JSONEncoder().encode(link), link.id.uuidString])
    }

    static func commit(
        _ messages: [ActualSyncDecodedMessage], link: WalletLink, scope: String, syncDate: Date, summary: String,
        openingBalance: Bool, importPending: Bool, absent: ImportedIDAbsence, matched: MatchedRowsUnchanged,
        pending: PendingNewTransactionCommit?, in database: isolated BudgetDatabase
    ) throws -> BudgetDataChange {
        try Task.checkCancellation()
        let commit = try database.commitLocalPlan { db in
            try Task.checkCancellation()
            try requireCurrent(link, scope: scope, db: db)
            try validateDestination(link, in: database, db: db)
            let preference = try SyncedPreferences.value(
                SyncedPreferenceKey("sync-import-pending-\(link.accountID)"), in: database, db: db
            )
            guard ((preference ?? "true") == "true") == importPending else {
                throw LocalFirstError.importedTransactionConflict
            }
            if openingBalance {
                let columns = try database.columnSet(for: "transactions", db: db)
                let split = TransactionSplitQueryExpressions(columns: columns)
                guard try Int.fetchOne(db, sql: """
                    SELECT 1 FROM transactions
                    WHERE \(split.account) = ? AND \(database.predicateForLiveRows(columns: columns)) LIMIT 1
                    """, arguments: [link.accountID]) == nil else {
                    throw LocalFirstError.importedTransactionConflict
                }
            }
            try database.validateLocalCommit(.init(
                mode: nil, bankLink: nil, reconciledMutation: nil, templateRevision: nil,
                hold: nil, absentImportedIDs: absent, matchedRows: matched
            ), drafts: messages, action: nil, db: db)
            var saved = link
            saved.lastSync = syncDate
            saved.result = summary
            try update(saved, db: db)
            return BudgetDatabase.LocalCommitPlan(
                drafts: messages, action: nil, outcome: (), pendingNewTransactions: pending
            )
        }
        return commit.change.union(linkChange)
    }

    private static func validateDestination(
        _ link: WalletLink, in database: isolated BudgetDatabase, db: Database
    ) throws {
        let columns = try database.columnSet(for: "accounts", db: db)
        guard try AccountSQL.isOpenAccount(link.accountID, columns: columns, db: db),
              let row = try Row.fetchOne(db, sql: "SELECT * FROM accounts WHERE id = ?", arguments: [link.accountID]),
              !["bank", "account_id", "account_sync_source", "bank_sync_source"].contains(where: {
                  columns.contains($0) && SQLiteValueCoercion.text(row, $0)?.isEmpty == false
              }) else { throw WalletAccessError.destinationChanged }
        guard try BudgetCurrencySQL.budgetCurrency(in: database, db: db).accepts(link.source.currency) else {
            throw WalletAccessError.currency
        }
    }
}
