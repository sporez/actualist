import Foundation
import GRDB
import Testing
@testable import Actualist

/// `PayeeDisplayName` and `EntityNameMapSQL`, the shared name owners.
struct NameOwnerTests {
    @Test func aTransferPayeeShowsItsAccountsNameAndIsUnlistedWithoutOne() {
        #expect(PayeeDisplayName.resolve(storedName: "Coffee", isTransfer: false, liveAccountName: nil) == "Coffee")
        #expect(PayeeDisplayName.resolve(storedName: "Old", isTransfer: true, liveAccountName: "Savings") == "Savings")
        #expect(PayeeDisplayName.resolve(storedName: "Old", isTransfer: true, liveAccountName: nil) == nil)
    }

    @Test func nameMapsReadLiveOrAllRowsAndTolerateMissingColumns() async throws {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "ActualistNameMaps-\(UUID().uuidString).sqlite")
        let queue = try DatabaseQueue(path: url.path)
        try await queue.write { db in
            try db.execute(sql: """
                CREATE TABLE accounts (id TEXT PRIMARY KEY, name TEXT, tombstone INTEGER);
                INSERT INTO accounts VALUES ('live', 'Live', 0), ('deleted', 'Deleted', 1), ('unnamed', NULL, 0);
                CREATE TABLE category_groups (id TEXT PRIMARY KEY);
                """)
        }
        let database = try await TestDatabaseFixtures.openedDatabase(at: url)

        let maps = try await Self.maps(in: database)

        #expect(maps.live == ["live": "Live", "unnamed": ""])
        #expect(maps.all == ["live": "Live", "deleted": "Deleted", "unnamed": ""])
        #expect(maps.noNameColumn.isEmpty)
        #expect(maps.noTable.isEmpty)
    }

    private static func maps(
        in database: isolated BudgetDatabase
    ) throws -> (live: [String: String], all: [String: String], noNameColumn: [String: String], noTable: [String: String]) {
        try database.queue.read { db in
            (
                try EntityNameMapSQL.names(table: "accounts", liveOnly: true, in: database, db: db),
                try EntityNameMapSQL.names(table: "accounts", liveOnly: false, in: database, db: db),
                try EntityNameMapSQL.names(table: "category_groups", liveOnly: false, in: database, db: db),
                try EntityNameMapSQL.names(table: "payees", liveOnly: false, in: database, db: db)
            )
        }
    }
}
