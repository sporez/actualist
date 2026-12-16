import Foundation
import GRDB

/// This per-budget table is excluded from exports and sync. Neither a picker
/// suggestion nor a remote change can create a Wallet authorization.
enum WalletLinkSQL {
    static func links(scope: String, in database: isolated BudgetDatabase) throws -> [WalletLink] {
        try database.queue.read { db in
            guard try SQLiteSchema.tableExists("actualist_wallet_links", in: db) else { return [] }
            return try Data.fetchAll(db, sql: """
                SELECT payload FROM actualist_wallet_links WHERE scope = ? ORDER BY rowid
                """, arguments: [scope]).map { try JSONDecoder().decode(WalletLink.self, from: $0) }
        }
    }

    static func save(_ links: [WalletLink], scope: String, in database: isolated BudgetDatabase) throws {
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
    }

    static func remove(_ link: WalletLink, scope: String, in database: isolated BudgetDatabase) throws {
        try Task.checkCancellation()
        guard database.sessionWritesAllowed.load(ordering: .acquiring) else { throw CancellationError() }
        try database.queue.write { db in
            try db.execute(sql: "DELETE FROM actualist_wallet_links WHERE scope = ? AND id = ?",
                           arguments: [scope, link.id.uuidString])
        }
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
