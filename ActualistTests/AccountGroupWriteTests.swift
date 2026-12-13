import Foundation
import Testing
@testable import Actualist

extension LocalFirstActualStoreTests {
    @Test func budgetWithoutGroupsMigrationRowCanStillCreateGroups() async throws {
        let fixtureURL = try makeSQLiteFixture()
        let database = try await TestDatabaseFixtures.openedDatabase(at: fixtureURL, localNodeID: "node1")
        var builder = LocalFirstSyncMessageBuilder()

        // The stored `__migrations__` table is the snapshot from the last
        // upload, so a budget downloaded before that snapshot gained the
        // account-groups migration lacks the row even when every peer
        // supports groups. Writes rely on the backfilled schema instead.
        #expect(try sqliteTables(at: fixtureURL).contains("account_groups"))
        let created = try await AccountGroupSQL.createAccountGroupMessages(
            groupID: "cash",
            name: "Cash",
            builder: &builder,
            in: database
        )
        #expect(try await database.commitLocalSyncMessagesAndEnqueue(created).appliedCount == created.count)
        #expect(try await AccountGroupSQL.fetchAccountGroups(in: database).map(\.id) == ["cash"])
    }

    @Test func createAccountGroupAppendsSortOrderAndRejectsDuplicates() async throws {
        let database = try await makeWritableAccountGroupDatabase()
        var builder = LocalFirstSyncMessageBuilder()

        let created = try await AccountGroupSQL.createAccountGroupMessages(
            groupID: "cash",
            name: "Cash",
            builder: &builder,
            in: database
        )
        #expect(try await database.commitLocalSyncMessagesAndEnqueue(created).appliedCount == created.count)

        let groups = try await AccountGroupSQL.fetchAccountGroups(in: database)
        #expect(groups.map(\.id) == ["cash"])
        #expect(groups.first?.name == "Cash")
        #expect(groups.first?.sortOrder == 16_384)

        await #expect(
            throws: LocalFirstError.refusedChange("An account group named Cash already exists.")
        ) {
            _ = try await AccountGroupSQL.createAccountGroupMessages(
                groupID: "cash-2",
                name: "cash",
                builder: &builder,
                in: database
            )
        }
    }

    @Test func createAccountGroupReusesATombstonedNameWithANewID() async throws {
        let database = try await makeWritableAccountGroupDatabase()
        var builder = LocalFirstSyncMessageBuilder()
        let created = try await AccountGroupSQL.createAccountGroupMessages(
            groupID: "cash",
            name: "Cash",
            builder: &builder,
            in: database
        )
        _ = try await database.commitLocalSyncMessagesAndEnqueue(created)
        let deleted = try await AccountGroupSQL.deleteAccountGroupMessages(
            groupID: "cash",
            builder: &builder,
            in: database
        )
        _ = try await database.commitLocalSyncMessagesAndEnqueue(deleted)

        let recreated = try await AccountGroupSQL.createAccountGroupMessages(
            groupID: "cash-new",
            name: "Cash",
            builder: &builder,
            in: database
        )
        _ = try await database.commitLocalSyncMessagesAndEnqueue(recreated)
        let groups = try await AccountGroupSQL.fetchAccountGroups(in: database)
        #expect(groups.map(\.id) == ["cash-new"])
    }

    @Test func shoveSortOrdersMatchesActualMidpointAndAppend() {
        let items = [
            ActualSortOrder.Item(id: "a", sortOrder: 16_384),
            ActualSortOrder.Item(id: "b", sortOrder: 32_768),
            ActualSortOrder.Item(id: "c", sortOrder: 49_152)
        ]
        let beforeA = ActualSortOrder.shove(items: items, targetID: "a")
        #expect(beforeA.sortOrder == 8_192)
        #expect(beforeA.updates.isEmpty)

        let append = ActualSortOrder.shove(items: items, targetID: nil)
        #expect(append.sortOrder == 65_536)
        #expect(append.updates.isEmpty)
    }

    @Test func shoveSortOrdersHandlesEmptyAndCrowdedGaps() {
        #expect(ActualSortOrder.shove(items: [], targetID: nil).sortOrder == 16_384)

        let crowded = [
            ActualSortOrder.Item(id: "a", sortOrder: 1),
            ActualSortOrder.Item(id: "b", sortOrder: 2),
            ActualSortOrder.Item(id: "c", sortOrder: 3)
        ]
        let result = ActualSortOrder.shove(items: crowded, targetID: "b")
        #expect(result.sortOrder == 1.5)
        #expect(result.updates == [
            ActualSortOrder.Item(id: "b", sortOrder: 16_386),
            ActualSortOrder.Item(id: "c", sortOrder: 32_770)
        ])
    }

    private func makeWritableAccountGroupDatabase(extraSQL: String = "") async throws -> BudgetDatabase {
        try await TestDatabaseFixtures.openedDatabase(
            at: try makeSQLiteFixture(extraSQL: """
                \(Self.accountGroupMigrationSQL)
                \(extraSQL)
                """),
            localNodeID: "node1"
        )
    }

    private static let accountGroupMigrationSQL = """
        CREATE TABLE IF NOT EXISTS __migrations__ (id INTEGER PRIMARY KEY);
        INSERT INTO __migrations__ (id) VALUES (1787013118115);
        """
}
