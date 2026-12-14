import Foundation

/// Rules on the store: the rules cache refresh and its request revisions,
/// editor options, matching transactions, and rule writes. The store owns
/// it; the rules cache (`rulesByBudget`) stays on the store, which publishes it.
@MainActor
final class RuleWorkflows {
    // The store creates this lazily and keeps it for its whole life, so the
    // store outlives every holder of it.
    private unowned let store: LocalFirstActualStore
    /// The newest read published per budget, so an older read cannot replace it.
    /// A newer read that only started does not count: it may still fail.
    private var publishedRulesRevisionByBudget: [String: UInt64] = [:]
    private var nextRulesCacheRevision: UInt64 = 0

    init(store: LocalFirstActualStore) {
        self.store = store
    }

    /// Called where the store clears its budget session.
    func resetRequestSession() { publishedRulesRevisionByBudget = [:] }

    func cachedRules(budgetID: String) -> [ManagedRule]? {
        store.rulesByBudget[budgetID]
    }

    func refreshRules(budgetID: String) async throws {
        let database = try store.requireDatabase(for: budgetID)
        try await refreshRulesCache(database: database, budgetID: budgetID)
    }

    func ruleEditorOptions(budgetID: String) async throws -> RuleEditorOptions {
        try await RuleSQL.fetchRuleEditorOptions(in: store.requireDatabase(for: budgetID))
    }

    func matchingTransactions(
        budgetID: String,
        draft: RuleDraft,
        limit: Int
    ) async throws -> RuleTransactionMatchPreview {
        try await RulePreviewSQL.fetchMatchingTransactions(for: draft, limit: limit, in: store.requireDatabase(for: budgetID))
    }

    func createRuleAndRefresh(budgetID: String, draft: RuleDraft) async throws {
        let database = try store.requireDatabase(for: budgetID)
        var builder = LocalFirstSyncMessageBuilder()
        let messages = try await RuleSQL.createRuleMessages(
            ruleID: UUID().uuidString,
            draft: draft,
            builder: &builder,
            in: database
        )
        let change = try await database.commitUserAction(
            messages,
            descriptor: .rule(RuleActionDescriptor(operation: .create)),
            source: .ui
        ).change
        await store.finishCommittedWrite(database: database, budgetID: budgetID, change: change)
    }

    func updateRuleAndRefresh(budgetID: String, ruleID: String, draft: RuleDraft) async throws {
        let database = try store.requireDatabase(for: budgetID)
        var builder = LocalFirstSyncMessageBuilder()
        let messages = try await RuleSQL.updateRuleMessages(
            ruleID: ruleID,
            draft: draft,
            builder: &builder,
            in: database
        )
        let change = try await database.commitUserAction(
            messages,
            descriptor: .rule(RuleActionDescriptor(operation: .update)),
            source: .ui
        ).change
        await store.finishCommittedWrite(database: database, budgetID: budgetID, change: change)
    }

    func deleteRuleAndRefresh(budgetID: String, ruleID: String) async throws {
        let database = try store.requireDatabase(for: budgetID)
        var builder = LocalFirstSyncMessageBuilder()
        let messages = try await RuleSQL.deleteRuleMessages(ruleID: ruleID, builder: &builder, in: database)
        let change = try await database.commitUserAction(
            messages,
            descriptor: .rule(RuleActionDescriptor(operation: .delete)),
            source: .ui
        ).change
        await store.finishCommittedWrite(database: database, budgetID: budgetID, change: change)
    }

    func refreshRulesCache(database: BudgetDatabase, budgetID: String) async throws {
        let generation = store.budgetSessionGeneration
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
        nextRulesCacheRevision &+= 1
        let revision = nextRulesCacheRevision
        let loaded = try await RuleSQL.fetchRules(in: database)
        #if DEBUG
        try await store.testSeams?.rulesReadHook?(budgetID)
        #endif
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
        guard revision > publishedRulesRevisionByBudget[budgetID, default: 0] else {
            throw CancellationError()
        }
        publishedRulesRevisionByBudget[budgetID] = revision
        store.rulesByBudget[budgetID] = loaded
    }
}

extension RuleWorkflows: RuleRepositoryProtocol { }

extension RuleWorkflows: BudgetCacheOwner {
    /// Re-reads the rules whether or not a screen loaded them, so a read
    /// already in flight is superseded rather than published. Losing to a
    /// newer read is success: that read has published.
    func refreshCaches(
        _ caches: Set<BudgetCache>,
        after change: BudgetDataChange,
        database: BudgetDatabase,
        budgetID: String
    ) async throws {
        do {
            try await refreshRulesCache(database: database, budgetID: budgetID)
        } catch is CancellationError where !Task.isCancelled && store.ownsSyncSession(database: database, budgetID: budgetID) {
            // A newer read has published.
        }
    }
}
