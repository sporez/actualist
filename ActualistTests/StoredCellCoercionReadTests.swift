import Foundation
import GRDB
import Testing
@testable import Actualist

/// Readers of Actual's tables take a flag or number cell through
/// `SQLiteValueCoercion`, so a cell stored as text (a hand-edited or migrated
/// budget) reads as a value instead of trapping in GRDB's typed decode.
@MainActor
struct StoredCellCoercionReadTests {
    private let fixtures = LocalFirstActualStoreTests()

    @Test func bankSyncMatchRowsReadTextFlagsAndNumbers() async throws {
        let bundle = try await fixtures.makeBankSyncStore(transport: .init())
        let database = try #require(bundle.store.database)
        let queue = await database.queue
        try await queue.write { db in
            try db.execute(sql: """
                INSERT INTO transactions (id, acct, date, amount, category, tombstone, is_parent, notes, cleared)
                VALUES ('text-cells', 'savings', 20260710, 'not a number', NULL, 0, 0, NULL, 'yes')
                """)
        }

        let rows = try await BankSyncMatchSQL.bankSyncExistingRows(
            accountID: "savings", window: 0...99_999_999, in: database
        )

        let row = try #require(rows.first { $0.id == "text-cells" })
        #expect(row.cleared)
        #expect(row.amountMinorUnits == 0)
    }

    @Test func linkedAccountsReadATextOffBudgetFlag() async throws {
        let bundle = try await fixtures.makeBankSyncStore(transport: .init())
        try await EnableBankingTestSupport.link(
            bundle.store, accountID: "savings", remoteAccountID: "eb-savings", bankName: "Bank"
        )
        let database = try #require(bundle.store.database)
        let queue = await database.queue
        try await queue.write { db in
            try db.execute(sql: "UPDATE accounts SET offbudget = 'yes' WHERE id = 'savings'")
        }

        let linked = try await BankSyncLinkSQL.bankSyncLinkedAccounts(in: database)

        #expect(linked.first { $0.id == "savings" }?.offbudget == true)
    }

    @Test func savedFiltersReadATextTombstone() async throws {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "ActualistSavedFilterCells-\(UUID().uuidString).sqlite")
        let queue = try DatabaseQueue(path: url.path)
        try await queue.write { db in
            try db.execute(sql: """
                CREATE TABLE transaction_filters (id TEXT, name TEXT, conditions TEXT, conditions_op TEXT, tombstone INTEGER);
                INSERT INTO transaction_filters VALUES ('deleted', 'Deleted', '[]', 'and', 'yes');
                INSERT INTO transaction_filters VALUES ('live', 'Live', '[]', 'and', 'no');
                """)
        }
        let database = try await TestDatabaseFixtures.openedDatabase(at: url)

        guard case .available(let filters) = try await SavedFilterSQL.fetchSavedTransactionFilters(in: database) else {
            Issue.record("Expected saved-filter capability")
            return
        }
        #expect(filters.first { $0.id == "deleted" }?.tombstone == true)
        #expect(filters.first { $0.id == "live" }?.tombstone == false)
    }
}
