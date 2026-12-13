import Foundation
import Testing
@testable import Actualist

/// The rules refresh after a write that teaches a rule runs inside the durable
/// tail, so a superseded or failed refresh never turns a commit into a failure
/// (concurrency remediation 0.2, audit CA-01).
@MainActor
struct LocalFirstActualStoreCommitTailRulesTests {
    private let support = LocalFirstActualStoreTests()

    private struct RulesReadFailure: Error {}

    @MainActor
    private final class ReadCounter {
        var reads = 0
    }

    @MainActor
    private final class Events {
        var events: [LocalFirstSyncDebugEvent] = []
        var queuedCount: Int { events.filter { $0.outcome == .queued }.count }
    }

    /// Two categorized rows of one payee, so categorizing the third teaches a rule.
    private static let learningSQL = """
        CREATE TABLE rules (id TEXT PRIMARY KEY, stage TEXT, conditions TEXT, actions TEXT, conditions_op TEXT, tombstone INTEGER);
        ALTER TABLE payees ADD COLUMN learn_categories INTEGER DEFAULT 1;
        INSERT INTO transactions (id, acct, date, amount, category, tombstone, description, cleared, is_parent) VALUES
            ('hist-1', 'savings', 20260301, -900, 'groceries', 0, 'coffee', 1, 0),
            ('hist-2', 'savings', 20260302, -800, 'groceries', 0, 'coffee', 1, 0),
            ('edit-1', 'savings', 20260305, -700, NULL, 0, 'coffee', 0, 0);
        """

    private func makeStore() async throws -> (LocalFirstActualStore, Events) {
        let bundle = try await support.makeOpenedWritableStoreBundle(additionalFixtureSQL: Self.learningSQL)
        let recorded = Events()
        let store = LocalFirstActualStore(
            keychain: bundle.keychain,
            fileManager: bundle.fileManager,
            syncDebugRecorder: { event in recorded.events.append(event) }
        )
        _ = try await store.openCachedBudget(bundle.budget)
        try await store.transactions.refreshTransactions(budgetID: "group-1", scope: .account("checking"), query: TransactionFeedQuery())
        return (store, recorded)
    }

    private func categorizeTeachingARule(_ store: LocalFirstActualStore) async throws -> TransactionMutationResult {
        let row = support.makeTransaction(id: "edit-1", account: "savings", category: nil, payee: "coffee", date: "2026-03-05")
        return try await store.transactions.categorizeTransactionAndRefresh(row, categoryID: "groceries", budgetID: "group-1") {}
    }

    @Test func supersededRulesRefreshAfterLearningStillReportsCommitted() async throws {
        let (store, recorded) = try await makeStore()
        let queuedBefore = recorded.queuedCount
        let entered = TestLatch()
        let release = TestLatch()
        let counter = ReadCounter()
        store.seams.rulesReadHook = { _ in
            counter.reads += 1
            guard counter.reads == 1 else { return }
            entered.trip()
            await release.wait()
        }
        defer { release.trip() }

        let create = Task { @MainActor in try await categorizeTeachingARule(store) }
        let parked = await entered.wait(timeout: .seconds(20)) { release.trip() }
        #expect(parked)
        try await store.rules.refreshRules(budgetID: "group-1")
        let newerRules = try #require(store.rules.cachedRules(budgetID: "group-1"))
        release.trip()

        let result = try await create.value

        #expect(result.ok)
        #expect(!result.refreshPending)
        #expect(recorded.queuedCount == queuedBefore + 1)
        #expect(store.rules.cachedRules(budgetID: "group-1") == newerRules)
    }

    @Test func failedRulesReadAfterLearningReportsCommittedWithRefreshPending() async throws {
        let (store, recorded) = try await makeStore()
        let queuedBefore = recorded.queuedCount
        store.seams.rulesReadHook = { _ in throw RulesReadFailure() }

        let result = try await categorizeTeachingARule(store)

        #expect(result.ok)
        #expect(result.refreshPending)
        #expect(recorded.queuedCount == queuedBefore + 1)
        #expect(try await store.pendingLocalSyncMessageCount(budgetID: "group-1") > 0)
    }
}
