import Foundation
import GRDB
import Testing
@testable import Actualist

/// `AccountSQL.isOpenAccount`: the check schedule editing, schedule
/// conversion, schedule posting and transaction creation share.
struct AccountOpenCheckTests {
    private func database(_ sql: String) throws -> DatabaseQueue {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "ActualistOpenAccount-\(UUID().uuidString).sqlite")
        let queue = try DatabaseQueue(path: url.path)
        try queue.write { db in try db.execute(sql: sql) }
        return queue
    }

    @Test func onlyAnOpenLiveAccountIsOpen() throws {
        let queue = try database("""
            CREATE TABLE accounts (id TEXT PRIMARY KEY, name TEXT, closed INTEGER, tombstone INTEGER);
            INSERT INTO accounts VALUES ('open', 'Open', 0, 0), ('closed', 'Closed', 1, 0),
                ('deleted', 'Deleted', 0, 1), ('unset', 'Unset', NULL, NULL);
            """)
        let columns: Set<String> = ["id", "name", "closed", "tombstone"]
        let open = try queue.read { db in
            try ["open", "closed", "deleted", "unset", "missing"].filter {
                try AccountSQL.isOpenAccount($0, columns: columns, db: db)
            }
        }
        #expect(open == ["open", "unset"])
    }

    @Test func missingColumnsCountAsOpenAndLive() throws {
        let queue = try database("""
            CREATE TABLE accounts (id TEXT PRIMARY KEY, name TEXT);
            INSERT INTO accounts VALUES ('plain', 'Plain');
            """)
        let isOpen = try queue.read { db in
            try AccountSQL.isOpenAccount("plain", columns: ["id", "name"], db: db)
        }
        #expect(isOpen)
    }
}
