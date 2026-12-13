import Foundation
import Testing
@testable import Actualist

/// Commits, undo and remote applies report the tables they wrote.
@MainActor
struct BudgetDataChangeTests {
    private static let remoteTime = "2026-07-04T12:00:00.000Z-0000-00000000000000cc"
    private static let earlierTime = "2026-07-04T11:00:00.000Z-0000-00000000000000cc"

    /// Two categorized rows of one payee, so categorizing the third teaches a rule.
    private static let learningSQL = """
        CREATE TABLE payees (id TEXT PRIMARY KEY, name TEXT, tombstone INTEGER, learn_categories INTEGER DEFAULT 1);
        CREATE TABLE payee_mapping (id TEXT PRIMARY KEY, targetId TEXT);
        CREATE TABLE rules (id TEXT PRIMARY KEY, conditions TEXT, actions TEXT, tombstone INTEGER);
        ALTER TABLE transactions ADD COLUMN description TEXT;
        INSERT INTO payees (id, name, tombstone) VALUES ('coffee', 'Coffee Shop', 0);
        INSERT INTO payee_mapping VALUES ('coffee', 'coffee');
        INSERT INTO transactions (id, acct, date, amount, category, description) VALUES
            ('past-1', 'checking', 20260301, -900, 'groceries', 'coffee'),
            ('past-2', 'checking', 20260302, -800, 'groceries', 'coffee'),
            ('new', 'checking', 20260305, -700, NULL, 'coffee');
        """

    private func makeDatabase() async throws -> BudgetDatabase {
        let url = try LocalFirstActualStoreTests().makeSQLiteFixture(extraSQL: Self.learningSQL)
        return try await TestDatabaseFixtures.openedDatabase(at: url, localNodeID: "node1")
    }

    private static func message(
        _ dataset: String, _ column: String, _ value: String, row: String = "checking", at timestamp: String = remoteTime
    ) -> ActualSyncDecodedMessage {
        ActualSyncDecodedMessage(
            timestamp: timestamp, dataset: dataset, row: row, column: column, serializedValue: value
        )
    }

    /// Categorizes the third row, which also records History, teaches a rule and marks the row as new.
    private func categorize(in database: BudgetDatabase) async throws -> LocalCommitResult<Void> {
        let row = LocalFirstActualStoreTests().makeTransaction(id: "new", category: nil, payee: "coffee", date: "2026-03-05")
        return try await database.commitLocalSyncMessagesAndEnqueue(
            [Self.message("transactions", "category", "S:groceries", row: "new")],
            actionLogCommit: ActionLogCommit(
                descriptor: try CategorizeSelection([row], categoryID: "groceries").descriptor,
                source: .ui, actionID: "categorize", learningTransactionIDs: ["new"]
            ),
            pendingNewTransactions: PendingNewTransactionCommit(
                transactionIDsByAccount: ["checking": ["new"]], source: .bankSync, notificationID: nil
            )
        )
    }

    @Test func aLocalCommitReportsEveryTableItWrote() async throws {
        let change = try await categorize(in: makeDatabase()).change

        #expect(change.scope == .tables)
        #expect(change.tables == [
            "transactions", "rules", "actualist_action_log", "actualist_pending_new_transactions"
        ])
    }

    @Test func anUndoReportsEveryTableItWrote() async throws {
        let database = try await makeDatabase()
        _ = try await categorize(in: database)
        let record = try #require(try await ActionLogStorageSQL.actionLogRecord(id: "categorize", in: database))

        let change = try await database.commitActionUndo(record: record).change

        #expect(change.scope == .tables)
        #expect(change.tables == ["transactions", "rules", "actualist_action_log"])
    }

    @Test func aRemoteApplyReportsWrittenTablesAndTreatsAnUnknownOneAsTheWholeBudget() async throws {
        let database = try await makeDatabase()

        let known = try await database.applyRemoteSyncMessagesTrackingInserts([
            Self.message("accounts", "name", "S:Everyday"),
            Self.message("payees", "name", "S:Cafe", row: "coffee", at: Self.earlierTime)
        ]).change
        let unknown = try await database.applyRemoteSyncMessagesTrackingInserts([
            Self.message("future_table", "name", "S:New")
        ]).change

        #expect(known == BudgetDataChange(tables: ["accounts", "payees"], scope: .tables))
        #expect(unknown.scope == .wholeBudget)
    }

    enum Unchanged: CaseIterable, Sendable {
        case emptyCommit, duplicate, superseded, reserved, unreadable, unapplied, missingTable, missingColumn
    }

    @Test(arguments: Unchanged.allCases)
    func aWriteThatChangesNoTableReportsNoChange(_ kind: Unchanged) async throws {
        let database = try await makeDatabase()
        let applied = Self.message("accounts", "name", "S:Everyday")
        _ = try await database.applyRemoteSyncMessagesTrackingInserts([applied])

        let message: ActualSyncDecodedMessage
        switch kind {
        case .emptyCommit:
            #expect(try await database.commitLocalSyncMessagesAndEnqueue([]).change == .none)
            return
        case .duplicate: message = applied
        case .superseded: message = Self.message("accounts", "name", "S:Older", at: Self.earlierTime)
        case .reserved: message = Self.message("actualist_outbox", "dataset", "S:x")
        case .unreadable: message = Self.message("accounts", "closed", "X:?")
        case .unapplied: message = Self.message("prefs", "value", "S:x")
        case .missingTable: message = Self.message("tags", "tag", "S:x")
        case .missingColumn: message = Self.message("accounts", "added_later", "S:x")
        }

        #expect(try await database.applyRemoteSyncMessagesTrackingInserts([message]).change == .none)
    }
}
