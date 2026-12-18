import Foundation
import GRDB
import Testing
@testable import Actualist

@MainActor
struct LocalCommitPassthroughTests {
    private let fixtures = LocalFirstActualStoreTests()

    private struct NewPlanError: LocalCommitPassthroughError, Equatable {
        let detail: String
    }

    private func makeDatabase() async throws -> BudgetDatabase {
        try await TestDatabaseFixtures.openedDatabase(at: try fixtures.makeSQLiteFixture(), localNodeID: "node1")
    }

    private func commit(
        _ database: BudgetDatabase,
        throwing error: any Error
    ) async throws {
        _ = try await database.commitLocalPlan { @Sendable _ -> BudgetDatabase.LocalCommitPlan<Void> in
            throw error
        }
    }

    @Test func aNewTypedErrorReachesTheCallerUnchanged() async throws {
        let database = try await makeDatabase()

        await #expect(throws: NewPlanError(detail: "typed")) {
            try await commit(database, throwing: NewPlanError(detail: "typed"))
        }
    }

    @Test func existingTypedErrorsStillPassThrough() async throws {
        let database = try await makeDatabase()

        await #expect(throws: SchedulePostingRefusal.draftMismatch) {
            try await commit(database, throwing: SchedulePostingRefusal.draftMismatch)
        }
        await #expect(throws: LocalFirstError.importedTransactionConflict) {
            try await commit(database, throwing: LocalFirstError.importedTransactionConflict)
        }
        await #expect(throws: BudgetModeWriteError.budgetChanged) {
            try await commit(database, throwing: BudgetModeWriteError.budgetChanged)
        }
    }

    @Test func untypedFailuresAreStillWrappedAsARollback() async throws {
        let database = try await makeDatabase()

        await #expect(
            throws: LocalFirstError.invalidLocalWrite("the database transaction was rolled back")
        ) {
            try await commit(database, throwing: DatabaseError(message: "boom"))
        }
    }

    @Test func cancellationFromAPlanReachesTheCallerAsCancellation() async throws {
        let database = try await makeDatabase()

        await #expect(throws: CancellationError.self) {
            try await commit(database, throwing: CancellationError())
        }
    }

    // MARK: Session write fence

    private func invalidatedDatabase() async throws -> BudgetDatabase {
        let database = try await makeDatabase()
        database.invalidateSessionWrites()
        return database
    }

    @Test func invalidatedSessionRejectsLocalSyncMessageCommit() async throws {
        let database = try await invalidatedDatabase()
        let draft = ActualSyncDecodedMessage(
            timestamp: "1970-01-01T00:00:00.000Z-0000-0000000000000000",
            dataset: "accounts",
            row: "checking",
            column: "name",
            serializedValue: "S:Renamed"
        )

        await #expect(throws: LocalFirstError.budgetNotOpened) {
            _ = try await database.commitLocalSyncMessagesAndEnqueue([draft])
        }
        await #expect(throws: CancellationError.self) {
            try await database.ensureMerkleTrieTrusted()
        }
    }

    @Test func invalidatedSessionRejectsUserActionPlanCommit() async throws {
        let database = try await invalidatedDatabase()

        await #expect(throws: LocalFirstError.budgetNotOpened) {
            _ = try await database.commitUserActionPlan(source: .ui) { _, _ in
                UserActionPlan(drafts: [], descriptor: nil, outcome: ())
            }
        }
    }

    @Test func invalidatedSessionRejectsDirectLocalPlanCommit() async throws {
        let database = try await invalidatedDatabase()

        await #expect(throws: LocalFirstError.budgetNotOpened) {
            try await commit(database, throwing: CancellationError())
        }
    }

    @Test func invalidatedSessionRejectsAssignUndo() async throws {
        let database = try await invalidatedDatabase()
        let assign = AssignBudgetAction(month: "2026-07", categoryID: "groceries", before: 0, after: 100)
        let record = BudgetActionRecord(
            id: "action-1",
            createdAt: Date(timeIntervalSince1970: 1_700_000_000),
            kind: .assign,
            status: .applied,
            month: "2026-07",
            summary: .assign(assign),
            inverse: .assign(assign),
            affectedCategoryIDs: ["groceries"],
            forwardTimestampStart: nil,
            forwardTimestampEnd: nil,
            source: .ui
        )

        await #expect(throws: LocalFirstError.budgetNotOpened) {
            _ = try await database.commitActionUndo(record: record)
        }
    }

    // MARK: Non-blocking session fence (concurrency 5.3, CA-16)

    @Test func invalidatingTheSessionDoesNotWaitForACommitInsideItsTransaction() async throws {
        let inTransaction = TestLatch()
        let releaseCommit = DispatchSemaphore(value: 0)
        let database = try await TestDatabaseFixtures.openedDatabase(
            at: try fixtures.makeSQLiteFixture(),
            localNodeID: "node1",
            beforeBudgetDataMutation: {
                inTransaction.trip()
                releaseCommit.wait()
            }
        )
        let draft = ActualSyncDecodedMessage(
            timestamp: "1970-01-01T00:00:00.000Z-0000-0000000000000000",
            dataset: "accounts",
            row: "checking",
            column: "name",
            serializedValue: "S:Renamed"
        )
        let parked = Task { try await database.commitLocalSyncMessagesAndEnqueue([draft]) }
        defer { releaseCommit.signal() }
        let entered = await inTransaction.wait(timeout: TestWait.defaultTimeout) { releaseCommit.signal() }
        #expect(entered, "The commit never reached its transaction")

        let invalidated = TestLatch()
        DispatchQueue.global().async {
            database.invalidateSessionWrites()
            invalidated.trip()
        }
        let returned = await invalidated.wait(timeout: .seconds(5)) { releaseCommit.signal() }
        #expect(returned, "invalidateSessionWrites() blocked while a commit was inside its transaction")

        releaseCommit.signal()
        _ = try await parked.value
        await database.quiesce()
        // The admitted commit finished. Even a confirmed upload reaching
        // this actor after teardown must leave the original row retryable.
        let pending = try await database.pendingLocalSyncMessages()
        try #require(pending.count == 1)
        await #expect(throws: CancellationError.self) {
            try await database.deletePendingLocalSyncMessages(pending)
        }
        await #expect(throws: CancellationError.self) {
            try await database.markPendingLocalSyncMessagesFailed(pending, error: LocalFirstTestSyncError.failed)
        }
        await #expect(throws: CancellationError.self) {
            _ = try await database.drainAllPendingLocalSyncMessages()
        }
        await #expect(throws: CancellationError.self) {
            try await database.saveLocalSyncCheckpoint(.init(
                lastSyncedAt: .now, lastAppliedMessageCount: 0, lastUploadedMessageCount: 1
            ))
        }
        await #expect(throws: CancellationError.self) {
            _ = try await database.applyRemoteSyncMessagesTrackingInserts(pending.map(\.message))
        }
        await #expect(throws: CancellationError.self) {
            try await database.rebuildMerkleTrie()
        }
        #expect(try await database.pendingLocalSyncMessages() == pending)
        #expect(try await database.localSyncCheckpoint() == nil)
        await #expect(throws: LocalFirstError.budgetNotOpened) {
            _ = try await database.commitLocalSyncMessagesAndEnqueue([draft])
        }
    }
}
