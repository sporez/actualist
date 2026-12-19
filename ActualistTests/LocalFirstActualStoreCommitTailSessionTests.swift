import Foundation
import Testing
@testable import Actualist

/// An attached-tail reload that awaits a read must not publish into caches a
/// retired session already cleared.
@MainActor
struct LocalFirstActualStoreCommitTailSessionTests {
    private let support = LocalFirstActualStoreTests()

    @Test func payeeWriteTailDoesNotRepopulateCachesAfterTheSessionCloses() async throws {
        let bundle = try await support.makeOpenedWritableStoreBundle()
        let store = bundle.store
        let entered = TestLatch()
        let release = TestLatch()
        defer { release.trip() }
        store.seams.payeeSnapshotReadHook = { _ in
            entered.trip()
            // A shared gate would block the replacement refresh until this timeout.
            #expect(await release.wait(timeout: TestWait.defaultTimeout))
        }
        let write = Task {
            try await store.payees.createPayeeAndRefresh(budgetID: "group-1", name: "Late Payee")
        }
        try await entered.waitOrThrow(timeoutError: LocalFirstTestSyncError.failed)
        store.seams.payeeSnapshotReadHook = nil
        let originalRevision = store.cacheCoherence.revisions.latest
        store.closeOpenBudget()
        try #require(try await store.openCachedBudget(bundle.budget))
        let database = try store.requireDatabase(for: "group-1")
        let reopenedRevision = store.cacheCoherence.revisions.latest
        #expect(reopenedRevision > originalRevision)
        try await store.cacheCoherence.apply(
            BudgetDataChange(tables: ["actualist_action_log"], scope: .tables),
            database: database, budgetID: "group-1"
        )
        #expect(store.history.actionLogDiagnosticStats().count == 1)
        let revision = store.cacheCoherence.revisions.latest
        #expect(revision > reopenedRevision)
        let query = TransactionFeedQuery()
        try await store.transactions.refreshTransactions(budgetID: "group-1", scope: .account("checking"), query: query)
        let feed = try #require(store.transactions.cachedTransactions(
            budgetID: "group-1", scope: .account("checking"), query: query
        ))
        try #require(!feed.transactions.isEmpty)

        release.trip()
        try await write.value
        #expect(store.payees.cachedPayeeManagementSnapshot(budgetID: "group-1") == nil)
        #expect(store.transactions.cachedTransactions(
            budgetID: "group-1", scope: .account("checking"), query: query
        ) == feed)
        #expect(store.cacheCoherence.revisions.latest == revision)
    }

    @Test func standalonePayeeRefreshDoesNotRepopulateCachesAfterTheSessionCloses() async throws {
        let bundle = try await support.makeOpenedWritableStoreBundle()
        let store = bundle.store
        let payees = store.payees
        let entered = TestLatch()
        let release = TestLatch()
        defer { release.trip() }
        store.seams.payeeSnapshotReadHook = { _ in
            entered.trip()
            #expect(await release.wait(timeout: TestWait.defaultTimeout))
        }
        let late = Task { try await payees.refreshPayeeManagementSnapshot(budgetID: "group-1") }
        try await entered.waitOrThrow(timeoutError: LocalFirstTestSyncError.failed)
        store.seams.payeeSnapshotReadHook = nil
        try await support.reopenSameBudget(bundle)
        release.trip()
        await #expect(throws: CancellationError.self) { try await late.value }
        #expect(store.payees === payees)
        #expect(payees.cachedPayeeManagementSnapshot(budgetID: "group-1") == nil)

        // A newer failed read must leave the first success eligible to publish.
        store.seams.payeeSnapshotReadHook = { [weak store] budgetID in
            store?.seams.payeeSnapshotReadHook = { _ in throw LocalFirstTestSyncError.failed }
            await #expect(throws: LocalFirstTestSyncError.self) {
                try await payees.refreshPayeeManagementSnapshot(budgetID: budgetID)
            }
        }
        try await payees.refreshPayeeManagementSnapshot(budgetID: "group-1")
        store.seams.payeeSnapshotReadHook = nil
        #expect(payees.cachedPayeeManagementSnapshot(budgetID: "group-1")?.payees.isEmpty == false)
    }
}
