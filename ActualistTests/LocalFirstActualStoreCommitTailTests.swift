import Foundation
import Testing
@testable import Actualist

@MainActor
struct LocalFirstActualStoreCommitTailTests {
    private let support = LocalFirstActualStoreTests()

    private struct ReloadFailure: Error {}

    @MainActor
    private final class Fixture {
        var failFeedReads = false
        /// Runs inside the post-commit reload; cancels the caller and then
        /// throws, the way a cancelled reload surfaces.
        var onFeedRead: (@MainActor () throws -> Void)?
        var events: [LocalFirstSyncDebugEvent] = []
        var queuedCount: Int { events.filter { $0.outcome == .queued }.count }
    }

    private func makeStore(additionalFixtureSQL: String = "") async throws -> (LocalFirstActualStore, Fixture) {
        let bundle = try await support.makeOpenedWritableStoreBundle(additionalFixtureSQL: additionalFixtureSQL)
        let fixture = Fixture()
        let store = LocalFirstActualStore(
            keychain: bundle.keychain,
            fileManager: bundle.fileManager,
            syncDebugRecorder: { event in fixture.events.append(event) }
        )
        store.seams.transactionFeedPageReadHook = { _, _, _, _ in
            if fixture.failFeedReads { throw ReloadFailure() }
            try fixture.onFeedRead?()
        }
        _ = try await store.openCachedBudget(bundle.budget)
        try await store.transactions.refreshTransactions(budgetID: "group-1", scope: .account("checking"), query: TransactionFeedQuery())
        return (store, fixture)
    }

    private var draft: TransactionDraft {
        TransactionDraft(
            accountID: "checking",
            date: Date(timeIntervalSince1970: 1_784_000_000),
            amountMinorUnits: -725,
            payeeID: "coffee",
            payeeName: "Coffee Shop",
            categoryID: "groceries",
            notes: "tail",
            cleared: false,
            isTransfer: false
        )
    }

    @Test func failedReloadAfterCommitStillSchedulesFlushAndSucceeds() async throws {
        let (store, fixture) = try await makeStore()
        fixture.failFeedReads = true
        let queuedBefore = fixture.queuedCount

        let result = try await store.transactions.createTransactionAndRefresh(draft, budgetID: "group-1") {}

        #expect(result.ok)
        #expect(fixture.queuedCount == queuedBefore + 1)
        #expect(try await store.pendingLocalSyncMessageCount(budgetID: "group-1") > 0)
    }

    private static let transactionsChange = BudgetDataChange(tables: ["transactions"], scope: .tables)

    @Test func tailReportsRefreshPendingOnlyWhenReloadFails() async throws {
        let (store, fixture) = try await makeStore()
        let database = try store.requireDatabase(for: "group-1")

        let ok = await store.finishCommittedWrite(database: database, budgetID: "group-1", change: Self.transactionsChange)
        #expect(ok == nil)
        #expect(fixture.queuedCount == 1)

        fixture.failFeedReads = true
        let pending = await store.finishCommittedWrite(database: database, budgetID: "group-1", change: Self.transactionsChange)
        #expect(pending is ReloadFailure)
        #expect(fixture.queuedCount == 2)
    }

    @Test func attachedTailReportsCancelledReloadAsPendingAfterFlush() async throws {
        let (store, fixture) = try await makeStore()
        let database = try store.requireDatabase(for: "group-1")
        fixture.onFeedRead = { throw CancellationError() }

        let pending = await store.finishCommittedWrite(database: database, budgetID: "group-1", change: Self.transactionsChange)

        #expect(pending is CancellationError)
        #expect(fixture.queuedCount == 1)

        // Fail the cache refresh without cancelling the caller. A fresh selection
        // would succeed and mask the attached tail's failure.
        let (writer, reload) = try await makeStore()
        reload.failFeedReads = true
        let saved = try await writer.budget.setCategoryHiddenAndRefresh(
            categoryID: "groceries", hidden: true, budgetID: "group-1", month: "2026-07"
        ) {}
        #expect(saved == nil)
        #expect(reload.queuedCount == 1)
        #expect(try await writer.pendingLocalSyncMessageCount(budgetID: "group-1") > 0)
    }

    // MARK: A committed write is never reported as cancelled

    @Test func cancelledCallerDuringReloadStillReportsCreateAsCommitted() async throws {
        let (store, fixture) = try await makeStore()
        let queuedBefore = fixture.queuedCount
        let coordinator = TransactionEditorSubmissionCoordinator()
        let caller = Task { @MainActor in
            await coordinator.execute(
                editingIdentity: .creating(transactionID: "new-id"),
                draft: draft,
                budgetID: "group-1",
                repository: store.transactions
            )
        }
        fixture.onFeedRead = {
            caller.cancel()
            throw CancellationError()
        }

        let outcome = await caller.value

        guard case .succeeded(let committed) = outcome, let result = committed else {
            Issue.record("A committed create must succeed, got \(outcome)")
            return
        }
        #expect(result.ok)
        #expect(result.refreshPending)
        #expect(coordinator.submissionState == .clean)
        #expect(fixture.queuedCount == queuedBefore + 1)
        #expect(try await store.pendingLocalSyncMessageCount(budgetID: "group-1") > 0)
    }

    @Test func cancelledCallerAfterCommitStillGetsTheMoveMoneyMonth() async throws {
        let (store, fixture) = try await makeStore()
        let queuedBefore = fixture.queuedCount
        let caller = Task { @MainActor in
            try await store.budget.moveMoneyAndRefresh(
                expectedMode: nil,
                command: BudgetMoveMoneyCommand(
                    fromCategoryID: "groceries", toCategoryID: "utilities", amount: 10_000
                ),
                budgetID: "group-1",
                month: "2026-07"
            ) {
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }

        // The durable tail keeps the caller's cancellation out of the refresh and the read.
        let loaded = try await caller.value

        #expect(caller.isCancelled)
        #expect(loaded?.selectedMonth == "2026-07")
        #expect(fixture.queuedCount == queuedBefore + 1)
        #expect(try await store.pendingLocalSyncMessageCount(budgetID: "group-1") > 0)
    }

    @Test func durableTailReportsPendingAndSessionAfterFailureAndRetirement() async throws {
        let (store, fixture) = try await makeStore()
        let database = try store.requireDatabase(for: "group-1")
        let generation = store.budgetSessionGeneration
        let requireSession: @MainActor () throws -> Void = { [store] in
            try store.requireSyncSession(database: database, budgetID: "group-1", generation: generation)
        }

        let failed: DurableCommitTailOutcome<Void> = await store.finishDurableCommit(
            database: database,
            budgetID: "group-1",
            change: .none,
            requireSession: requireSession,
            reload: { throw ReloadFailure() }
        )
        #expect(failed.refreshPending)
        #expect(failed.sessionCurrent)
        #expect(fixture.queuedCount == 1)

        let clean: DurableCommitTailOutcome<Int> = await store.finishDurableCommit(
            database: database,
            budgetID: "group-1",
            change: .none,
            requireSession: requireSession,
            reload: { 7 }
        )
        #expect(!clean.refreshPending)
        #expect(clean.value == 7)
        #expect(fixture.queuedCount == 2)

        store.closeOpenBudget()
        let retired: DurableCommitTailOutcome<Void> = await store.finishDurableCommit(
            database: database,
            budgetID: "group-1",
            change: .none,
            requireSession: requireSession,
            reload: {}
        )
        #expect(retired.refreshPending)
        #expect(!retired.sessionCurrent)
    }
}
