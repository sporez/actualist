import Foundation
import GRDB
import Testing
@testable import Actualist

/// Small session/reload/key hygiene regressions from the audit's Phase 2 lane A.
extension LocalFirstActualStoreTests {
    @Test func staleDatabaseCannotOverwriteTheActionLogDiagnosticSnapshot() async throws {
        let store = try await makeOpenedWritableStore()
        let history = store.history
        let database = try store.requireDatabase(for: "group-1")
        let late = try await parkedRead(.actionLogDiagnostics, on: store, read: {
            await store.budgetLaunch.warmLaunchCaches(budgetID: "group-1")
        }) {
            try await assignGroceries(store, budgeted: 62_500)
            #expect(history.actionLogDiagnosticStats().count == 1)
        }
        try late.get()
        #expect(history.actionLogDiagnosticStats().count == 1)
        let staleDatabase = try await TestDatabaseFixtures.openedDatabase(at: makeSQLiteFixture(), localNodeID: "stale-node")
        await history.refreshActionLogDiagnosticSnapshot(database: staleDatabase)
        #expect(history.actionLogDiagnosticStats().count == 1)

        // Break the timestamp query after an earlier successful read has fetched its row.
        let earlier = try await parkedRead(.actionLogDiagnostics, on: store, read: {
            await history.refreshActionLogDiagnosticSnapshot(database: database)
        }) {
            try await database.queue.write { db in
                try db.execute(sql: "ALTER TABLE actualist_action_log RENAME COLUMN created_at TO missing_timestamp")
            }
            await store.budgetLaunch.warmLaunchCaches(budgetID: "group-1")
            #expect(history.actionLogDiagnosticStats().count == 1)
            await history.refreshActionLogDiagnosticSnapshot(database: database)
            #expect(history.actionLogDiagnosticStats().count == 0)
        }
        try earlier.get()
        #expect(history.actionLogDiagnosticStats().count == 1)
    }

    @Test func pullWithoutAConfiguredSessionThrowsInsteadOfReportingSuccess() async throws {
        let database = try await TestDatabaseFixtures.openedDatabase(at: makeSQLiteFixture(), localNodeID: "node")
        let client = SyncClient()

        await #expect(throws: LocalFirstError.budgetNotOpened) {
            _ = try await client.pullAndApply(
                database: database,
                client: FixedResponseSyncTransport(responseData: Data()),
                token: "token",
                sessionIsCurrent: { true }
            )
        }
    }

    @Test func undoReloadsTheBudgetCachesOnce() async throws {
        let store = try await makeOpenedWritableStore()
        _ = try await store.budget.assignCategoryBudgetAndRefresh(expectedMode: nil,
            categoryID: "groceries",
            budgeted: 62_500,
            budgetID: "group-1",
            month: "2026-07"
        ) {}
        let row = try #require(try await store.history.recentBudgetActions(budgetID: "group-1").first)
        let cache = try #require(store.session?.budgetMonth)
        let readGenerationBefore = cache.readGeneration

        try await store.history.undoBudgetActionAndRefresh(actionID: row.id, budgetID: "group-1")

        // The budget-month refresh advances `readGeneration` once per apply.
        #expect(cache.readGeneration == readGenerationBefore &+ 1)
    }

    @Test func remoteRowsWhoseDatasetAndRowConcatenateIdenticallyBothInsert() async throws {
        let url = try makeSQLiteFixture(extraSQL: Self.collidingTablesSQL)
        let database = try await TestDatabaseFixtures.openedDatabase(at: url, localNodeID: "node")

        _ = try await database.applyRemoteSyncMessages(Self.collidingMessages())

        #expect(try collidingRowCounts(url) == [1, 1])
    }

    @Test func localRowsWhoseDatasetAndRowConcatenateIdenticallyBothInsert() async throws {
        let url = try makeSQLiteFixture(extraSQL: Self.collidingTablesSQL)
        let database = try await TestDatabaseFixtures.openedDatabase(at: url, localNodeID: "node")

        _ = try await database.commitLocalSyncMessagesAndEnqueue(Self.collidingMessages())

        #expect(try collidingRowCounts(url) == [1, 1])
    }

    private static let collidingTablesSQL = """
        CREATE TABLE a (id TEXT PRIMARY KEY, x TEXT);
        CREATE TABLE ab (id TEXT PRIMARY KEY, x TEXT);
        """

    /// ("ab", "c") and ("a", "bc") concatenate to the same "abc".
    private static func collidingMessages() -> [ActualSyncDecodedMessage] {
        [
            ActualSyncDecodedMessage(
                timestamp: "2026-07-04T12:34:56.789Z-0000-0123456789abcdef",
                dataset: "ab", row: "c", column: "x",
                serializedValue: LocalFirstSyncValue.string("first").serialized
            ),
            ActualSyncDecodedMessage(
                timestamp: "2026-07-04T12:34:56.790Z-0000-0123456789abcdef",
                dataset: "a", row: "bc", column: "x",
                serializedValue: LocalFirstSyncValue.string("second").serialized
            )
        ]
    }

    private func collidingRowCounts(_ url: URL) throws -> [Int] {
        let queue = try DatabaseQueue(path: url.path)
        return try queue.read { db in
            [
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM ab WHERE id = 'c'") ?? -1,
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM a WHERE id = 'bc'") ?? -1
            ]
        }
    }
}
