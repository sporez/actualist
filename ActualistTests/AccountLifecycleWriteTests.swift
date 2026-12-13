import Foundation
import Testing
@testable import Actualist

@MainActor
struct AccountLifecycleWriteTests {
    private let support = LocalFirstActualStoreTests()

    @Test func renameRejectsChangedReviewButAppliesExactAndCaseVariantDuplicates() async throws {
        let database = try await TestDatabaseFixtures.openedDatabase(at: support.makeSQLiteFixture(extraSQL: """
            INSERT INTO accounts VALUES ('savings', 'Savings', 0, 0, 0, 2);
            """), localNodeID: "lifecycle-test")

        // Actual's rename writes a duplicate name; only the rename sheet's draft check refuses it.
        let exact = try await AccountLifecycleCommitSQL.commitAccountLifecycleMutation(
            .rename(AccountRenameCommand(
                accountID: "checking",
                expectedCurrentName: "Checking",
                newName: "Savings"
            )),
            in: database
        ).outcome
        guard case .applied(let exactOutcome) = exact else {
            Issue.record("Expected an applied exact-duplicate rename")
            return
        }
        #expect(exactOutcome.account.name == "Savings")
        _ = try await AccountLifecycleCommitSQL.commitAccountLifecycleMutation(
            .rename(AccountRenameCommand(
                accountID: "checking",
                expectedCurrentName: "Savings",
                newName: "Checking"
            )),
            in: database
        )

        let caseVariant = try await AccountLifecycleCommitSQL.commitAccountLifecycleMutation(
            .rename(AccountRenameCommand(
                accountID: "checking",
                expectedCurrentName: "Checking",
                newName: "savings"
            )),
            in: database
        ).outcome
        guard case .applied = caseVariant else {
            Issue.record("Expected an applied case-variant rename")
            return
        }

        _ = try await database.applyRemoteSyncMessages([
            peerMessage(column: "name", value: "S:Peer Name")
        ])
        await #expect(throws: AccountLifecycleCommandError.reviewChanged) {
            try await AccountLifecycleCommitSQL.commitAccountLifecycleMutation(.rename(AccountRenameCommand(
                accountID: "checking",
                expectedCurrentName: "Checking",
                newName: "Local Name"
            )),
            in: database)
        }
    }

    @Test func reopenCommitsOnlyClosedCellAndPeerCompletedReopenWritesAgain() async throws {
        let database = try await TestDatabaseFixtures.openedDatabase(at: support.makeSQLiteFixture(extraSQL: """
            UPDATE accounts SET closed = 1 WHERE id = 'checking';
            """), localNodeID: "lifecycle-test")
        let command = AccountReopenCommand(accountID: "checking", expectedClosed: true)
        let result = try await AccountLifecycleCommitSQL.commitAccountLifecycleMutation(.reopen(command), in: database).outcome

        guard case .applied(let outcome) = result else {
            Issue.record("Expected a committed reopen")
            return
        }
        let messages = try await database.pendingLocalSyncMessages().map(\.message)
        #expect(messages.count == 1)
        #expect(messages.first?.dataset == "accounts")
        #expect(messages.first?.row == "checking")
        #expect(messages.first?.column == "closed")
        #expect(messages.first?.serializedValue == "N:0")
        #expect(!outcome.account.isClosed)

        let peerDatabase = try await TestDatabaseFixtures.openedDatabase(at: support.makeSQLiteFixture(extraSQL: """
            UPDATE accounts SET closed = 1 WHERE id = 'checking';
            """), localNodeID: "lifecycle-peer")
        _ = try await peerDatabase.applyRemoteSyncMessages([
            peerMessage(column: "closed", value: "N:0")
        ])
        let decision = try await AccountLifecycleCommitSQL.commitAccountLifecycleMutation(.reopen(command), in: peerDatabase).outcome
        // Actual writes closed = 0 even when the account is already open.
        guard case .applied(let peerOutcome) = decision else {
            Issue.record("Expected a peer-completed reopen to write again")
            return
        }
        #expect(!peerOutcome.account.isClosed)
        let peerMessages = try await peerDatabase.pendingLocalSyncMessages().map(\.message)
        #expect(peerMessages.count == 1)
        #expect(peerMessages.first?.column == "closed")
        #expect(peerMessages.first?.serializedValue == "N:0")
    }

    private func peerMessage(column: String, value: String) -> ActualSyncDecodedMessage {
        ActualSyncDecodedMessage(
            timestamp: "\(SyncTimestamp.wallTimeString(for: Date().addingTimeInterval(60)))-0000-peer000000000000",
            dataset: "accounts",
            row: "checking",
            column: column,
            serializedValue: value
        )
    }
}
