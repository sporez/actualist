import Foundation
import GRDB
import Testing
@testable import Actualist

extension LocalFirstActualStoreTests {
    @Test func oldBudgetOpenCreatesAccountGroupSchemaWithoutChangingAccounts() async throws {
        let fixtureURL = try makeSQLiteFixture()
        let database = try await TestDatabaseFixtures.openedDatabase(at: fixtureURL)
        let accounts = try await AccountSQL.fetchAccounts(in: database)
        let groups = try await AccountGroupSQL.fetchAccountGroups(in: database)

        #expect(try sqliteTables(at: fixtureURL).contains("account_groups"))
        #expect(try sqliteColumns("accounts", at: fixtureURL).contains("account_group_id"))
        #expect(accounts.map(\.id) == ["checking"])
        #expect(accounts.first?.accountGroupId == nil)
        #expect(groups.isEmpty)
    }

    @Test func initBackfillsStoredAccountGroupCRDTWithoutASecondPull() async throws {
        let fixtureURL = try makeSQLiteFixture(extraSQL: """
            INSERT INTO accounts VALUES ('savings', 'Savings', 0, 0, 0, 2);
            INSERT INTO messages_crdt (timestamp, dataset, row, column, value) VALUES
                ('2026-07-01T12:00:00.000Z-0000-remote', 'account_groups', 'cash', 'name', 'S:Cash'),
                ('2026-07-01T12:00:00.001Z-0000-remote', 'account_groups', 'cash', 'sort_order', 'N:16384'),
                ('2026-07-01T12:00:00.002Z-0000-remote', 'account_groups', 'cash', 'tombstone', 'N:0'),
                ('2026-07-01T12:00:01.000Z-0000-remote', 'accounts', 'checking', 'account_group_id', 'S:cash');
            """)
        let database = try await TestDatabaseFixtures.openedDatabase(at: fixtureURL)
        let accounts = Dictionary(
            uniqueKeysWithValues: try await AccountSQL.fetchAccounts(in: database).map { ($0.id, $0) }
        )
        let groups = try await AccountGroupSQL.fetchAccountGroups(in: database)

        #expect(try sqliteTables(at: fixtureURL).contains("account_groups"))
        #expect(groups.map(\.id) == ["cash"])
        #expect(groups.first?.name == "Cash")
        #expect(groups.first?.sortOrder == 16_384)
        #expect(accounts["checking"]?.accountGroupId == "cash")
        #expect(accounts["savings"]?.accountGroupId == nil)
    }

    @Test func initBackfillKeepsTheNewestAccountGroupMembership() async throws {
        let fixtureURL = try makeSQLiteFixture(extraSQL: """
            INSERT INTO messages_crdt (timestamp, dataset, row, column, value) VALUES
                ('2026-07-01T12:00:00.000Z-0000-remote', 'account_groups', 'cash', 'name', 'S:Cash'),
                ('2026-07-01T12:00:00.001Z-0000-remote', 'account_groups', 'credit', 'name', 'S:Credit'),
                ('2026-07-01T12:00:01.000Z-0000-remote', 'accounts', 'checking', 'account_group_id', 'S:cash'),
                ('2026-07-01T12:00:02.000Z-0000-remote', 'accounts', 'checking', 'account_group_id', 'S:credit');
            """)
        let database = try await TestDatabaseFixtures.openedDatabase(at: fixtureURL)
        let checking = try #require(
            try await AccountSQL.fetchAccounts(in: database).first { $0.id == "checking" }
        )

        #expect(checking.accountGroupId == "credit")
    }

    @Test func migratedSchemaAppliesInboundGroupAndMembershipMessages() async throws {
        let fixtureURL = try makeMigratedAccountGroupFixture()
        let database = try await TestDatabaseFixtures.openedDatabase(at: fixtureURL)
        let name = ActualSyncDecodedMessage(
            timestamp: "2026-07-04T12:34:56.789Z-0000-remote",
            dataset: "account_groups",
            row: "cash",
            column: "name",
            serializedValue: LocalFirstSyncValue.string("Cash").serialized
        )
        let sortOrder = ActualSyncDecodedMessage(
            timestamp: "2026-07-04T12:34:56.790Z-0000-remote",
            dataset: "account_groups",
            row: "cash",
            column: "sort_order",
            serializedValue: LocalFirstSyncValue.double(24_576.5).serialized
        )
        let membership = ActualSyncDecodedMessage(
            timestamp: "2026-07-04T12:34:57.789Z-0000-remote",
            dataset: "accounts",
            row: "checking",
            column: "account_group_id",
            serializedValue: LocalFirstSyncValue.string("cash").serialized
        )

        let appliedCount = try await database.applyRemoteSyncMessages([name, sortOrder, membership])
        let groups = try await AccountGroupSQL.fetchAccountGroups(in: database)
        let checking = try #require(
            try await AccountSQL.fetchAccounts(in: database).first { $0.id == "checking" }
        )

        #expect(appliedCount == 3)
        #expect(try await database.latestSyncTimestamp() == membership.timestamp)
        #expect(groups.map(\.id) == ["cash"])
        #expect(groups.first?.sortOrder == 24_576.5)
        #expect(checking.accountGroupId == "cash")
    }

    @Test func tombstoneAndClearedMembershipHideTheGroupAndUngroupThatAccount() async throws {
        let fixtureURL = try makeSQLiteFixture(extraSQL: """
            INSERT INTO accounts VALUES ('savings', 'Savings', 0, 0, 0, 2);
            INSERT INTO messages_crdt (timestamp, dataset, row, column, value) VALUES
                ('2026-07-01T12:00:00.000Z-0000-remote', 'account_groups', 'cash', 'name', 'S:Cash'),
                ('2026-07-01T12:00:00.001Z-0000-remote', 'account_groups', 'cash', 'tombstone', 'N:0'),
                ('2026-07-01T12:00:01.000Z-0000-remote', 'accounts', 'checking', 'account_group_id', 'S:cash'),
                ('2026-07-01T12:00:01.001Z-0000-remote', 'accounts', 'savings', 'account_group_id', 'S:cash'),
                ('2026-07-01T12:00:02.000Z-0000-remote', 'accounts', 'checking', 'account_group_id', '0:'),
                ('2026-07-01T12:00:03.000Z-0000-remote', 'account_groups', 'cash', 'tombstone', 'N:1');
            """)
        let database = try await TestDatabaseFixtures.openedDatabase(at: fixtureURL)
        let accounts = Dictionary(
            uniqueKeysWithValues: try await AccountSQL.fetchAccounts(in: database).map { ($0.id, $0) }
        )
        let groups = try await AccountGroupSQL.fetchAccountGroups(in: database)

        #expect(groups.isEmpty)
        #expect(accounts["checking"]?.accountGroupId == nil)
        #expect(accounts["savings"]?.accountGroupId == "cash")
    }

    @Test func membershipForAMissingAccountDoesNotInsertAGhostAccount() async throws {
        let fixtureURL = try makeSQLiteFixture(extraSQL: """
            INSERT INTO messages_crdt (timestamp, dataset, row, column, value) VALUES
                ('2026-07-01T12:00:01.000Z-0000-remote', 'accounts', 'missing', 'account_group_id', 'S:cash');
            """)
        let database = try await TestDatabaseFixtures.openedDatabase(at: fixtureURL)
        let accounts = try await AccountSQL.fetchAccounts(in: database)

        #expect(accounts.map(\.id) == ["checking"])
        #expect(accounts.contains { $0.id == "missing" } == false)
    }

    @Test func storeDefersAccountCachesUntilThePostLaunchWarmup() async throws {
        let bundle = try await makeOpenedWritableStoreBundle(
            additionalFixtureSQL: """
                INSERT INTO messages_crdt (timestamp, dataset, row, column, value) VALUES
                    ('2026-07-01T12:00:00.000Z-0000-remote', 'account_groups', 'cash', 'name', 'S:Cash'),
                    ('2026-07-01T12:00:00.001Z-0000-remote', 'account_groups', 'cash', 'sort_order', 'N:16384'),
                    ('2026-07-01T12:00:00.002Z-0000-remote', 'account_groups', 'cash', 'tombstone', 'N:0'),
                    ('2026-07-01T12:00:01.000Z-0000-remote', 'accounts', 'checking', 'account_group_id', 'S:cash');
                """
        )
        // Opening a budget must not compute balances or account groups before the
        // restored Budget is on screen.
        #expect(bundle.store.accounts.cachedAccountDisplays == nil)
        #expect(bundle.store.session?.accounts.groups == nil)
        #expect(bundle.store.payees.cachedPayeeManagementSnapshot(budgetID: "group-1") == nil)

        // A later group read must not supersede the first account read.
        let initial = try await parkedRead(.accounts, on: bundle.store, read: {
            await bundle.store.budgetLaunch.warmLaunchCaches(budgetID: "group-1")
        }) {
            try await bundle.store.cacheCoherence.apply(
                BudgetDataChange(tables: ["account_groups"], scope: .tables),
                database: bundle.store.requireDatabase(for: "group-1"), budgetID: "group-1"
            )
            #expect(bundle.store.accounts.cachedAccountDisplays == nil)
            #expect(bundle.store.accounts.accountGroups(budgetID: "group-1").first?.id == "cash")
        }
        try initial.get()

        let groups = bundle.store.accounts.accountGroups(budgetID: "group-1")
        let checking = try #require(
            bundle.store.accounts.accountDisplays(budgetID: "group-1").map(\.account).first { $0.id == "checking" }
        )

        #expect(groups.map(\.id) == ["cash"])
        #expect(groups.first?.name == "Cash")
        #expect(checking.accountGroupId == "cash")
        #expect(bundle.store.payees.cachedPayeeManagementSnapshot(budgetID: "group-1")?.payees
            .first { $0.transferAccountID == "checking" }?.displayName == "Checking")

        let staleDisplays = try await parkedRead(.accounts, on: bundle.store, read: {
            await bundle.store.budgetLaunch.warmLaunchCaches(budgetID: "group-1")
        }) {
            try await bundle.store.accounts.moveAccountToGroupAndRefresh(
                budgetID: "group-1", accountID: "checking", groupID: nil
            )
        }
        try staleDisplays.get()
        let moved = try #require(bundle.store.accounts.accountDisplays(budgetID: "group-1").first { $0.id == "checking" })
        #expect(moved.account.accountGroupId == nil)

        // A group-only change supersedes the warmup read without reloading balances.
        let late = try await parkedRead(.accountGroups, on: bundle.store, read: {
            await bundle.store.budgetLaunch.warmLaunchCaches(budgetID: "group-1")
        }) {
            try await bundle.store.accounts.renameAccountGroupAndRefresh(
                budgetID: "group-1", groupID: "cash", name: "Daily"
            )
        }
        try late.get()
        #expect(bundle.store.accounts.accountGroups(budgetID: "group-1").first?.name == "Daily")
    }

    @Test func accountGroupCompatibilityReplaysOncePerFile() async throws {
        let fixtureURL = try makeSQLiteFixture(extraSQL: """
            INSERT INTO messages_crdt (timestamp, dataset, row, column, value) VALUES
                ('2026-07-01T12:00:00.000Z-0000-remote', 'account_groups', 'cash', 'name', 'S:Cash'),
                ('2026-07-01T12:00:01.000Z-0000-remote', 'accounts', 'checking', 'account_group_id', 'S:cash');
            """)
        let database = try await TestDatabaseFixtures.openedDatabase(at: fixtureURL)
        let migrated = try #require(
            try await AccountSQL.fetchAccounts(in: database).first { $0.id == "checking" }
        )
        #expect(migrated.accountGroupId == "cash")

        // Change the physical row after the migration. A second open must not
        // rescan the historical CRDT and put the old value back.
        let queue = try DatabaseQueue(path: fixtureURL.path)
        try await queue.write { db in
            try db.execute(sql: "UPDATE accounts SET account_group_id = NULL WHERE id = 'checking'")
        }

        let reopened = try await TestDatabaseFixtures.openedDatabase(at: fixtureURL)
        let afterReopen = try #require(
            try await AccountSQL.fetchAccounts(in: reopened).first { $0.id == "checking" }
        )
        #expect(afterReopen.accountGroupId == nil)
    }

    @Test func accountGroupSchemaIsStillEnsuredAfterTheReplayMigration() async throws {
        let fixtureURL = try makeSQLiteFixture(extraSQL: """
            CREATE TABLE account_groups (
                id TEXT PRIMARY KEY,
                name TEXT,
                sort_order REAL,
                tombstone INTEGER DEFAULT 0
            );
            CREATE TABLE actualist_local_migrations (
                name TEXT PRIMARY KEY,
                applied_at TEXT NOT NULL
            );
            INSERT INTO actualist_local_migrations (name, applied_at)
                VALUES ('account-group-compatibility-v1', '0');
            """)
        // A recorded migration must not stop the physical schema from being
        // ensured: older imports still need the column before any read.
        _ = try await TestDatabaseFixtures.openedDatabase(at: fixtureURL)

        #expect(try sqliteColumns("accounts", at: fixtureURL).contains("account_group_id"))
    }

    @Test func storeReloadAfterRemoteGroupApplyRefreshesBothCaches() async throws {
        let store = try await makeOpenedWritableStore()
        let database = try #require(store.database)
        let messages = [
            ActualSyncDecodedMessage(
                timestamp: "2026-07-04T12:34:56.789Z-0000-remote",
                dataset: "account_groups",
                row: "cash",
                column: "name",
                serializedValue: LocalFirstSyncValue.string("Cash").serialized
            ),
            ActualSyncDecodedMessage(
                timestamp: "2026-07-04T12:34:56.790Z-0000-remote",
                dataset: "account_groups",
                row: "cash",
                column: "sort_order",
                serializedValue: LocalFirstSyncValue.int(16_384).serialized
            ),
            ActualSyncDecodedMessage(
                timestamp: "2026-07-04T12:34:57.789Z-0000-remote",
                dataset: "accounts",
                row: "checking",
                column: "account_group_id",
                serializedValue: LocalFirstSyncValue.string("cash").serialized
            )
        ]

        #expect(try await database.applyRemoteSyncMessages(messages) == 3)
        try await store.accounts.refreshAccountsWithBalances(budgetID: "group-1")

        #expect(store.accounts.accountGroups(budgetID: "group-1").map(\.id) == ["cash"])
        #expect(
            store.accounts.accountDisplays(budgetID: "group-1")
                .first { $0.account.id == "checking" }?
                .account.accountGroupId == "cash"
        )
    }

    private func makeMigratedAccountGroupFixture() throws -> URL {
        try makeSQLiteFixture(extraSQL: """
            CREATE TABLE account_groups (
                id TEXT PRIMARY KEY,
                name TEXT,
                sort_order REAL,
                tombstone INTEGER DEFAULT 0
            );
            ALTER TABLE accounts ADD COLUMN account_group_id TEXT DEFAULT NULL;
            """)
    }
}
