import Foundation
import Observation

@MainActor
@Observable
final class RuleCacheState {
    fileprivate(set) var values: [ManagedRule]?
    @ObservationIgnored fileprivate var reads = CacheReadOrder()
}

/// The store keeps this repository across openings. Each operation uses
/// the database and Rules cache of the opening it started in.
@MainActor
final class RuleWorkflows {
    private unowned let store: LocalFirstActualStore

    init(store: LocalFirstActualStore) {
        self.store = store
    }

    func cachedRules(budgetID: String) -> [ManagedRule]? {
        try? BudgetSession.require(store.session, for: budgetID).rules.values
    }

    func refreshRules(budgetID: String) async throws {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        try store.requireSyncSession(database: opening.database, budgetID: budgetID, generation: opening.generation)
        guard try await refreshRulesCache(in: opening) else { throw CancellationError() }
    }

    func ruleEditorOptions(budgetID: String) async throws -> RuleEditorOptions {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let options = try await RuleSQL.fetchRuleEditorOptions(in: opening.database)
        try store.requireSyncSession(database: opening.database, budgetID: budgetID, generation: opening.generation)
        return options
    }

    func matchingTransactions(
        budgetID: String,
        draft: RuleDraft,
        limit: Int
    ) async throws -> RuleTransactionMatchPreview {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let matches = try await RulePreviewSQL.fetchMatchingTransactions(for: draft, limit: limit, in: opening.database)
        try store.requireSyncSession(database: opening.database, budgetID: budgetID, generation: opening.generation)
        return matches
    }

    func createRuleAndRefresh(budgetID: String, draft: RuleDraft) async throws {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        var builder = LocalFirstSyncMessageBuilder()
        let messages = try await RuleSQL.createRuleMessages(
            ruleID: UUID().uuidString,
            draft: draft,
            builder: &builder,
            in: opening.database
        )
        try await commit(messages, operation: .create, in: opening)
    }

    func updateRuleAndRefresh(budgetID: String, ruleID: String, draft: RuleDraft) async throws {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        var builder = LocalFirstSyncMessageBuilder()
        let messages = try await RuleSQL.updateRuleMessages(
            ruleID: ruleID,
            draft: draft,
            builder: &builder,
            in: opening.database
        )
        try await commit(messages, operation: .update, in: opening)
    }

    func deleteRuleAndRefresh(budgetID: String, ruleID: String) async throws {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        var builder = LocalFirstSyncMessageBuilder()
        let messages = try await RuleSQL.deleteRuleMessages(ruleID: ruleID, builder: &builder, in: opening.database)
        try await commit(messages, operation: .delete, in: opening)
    }

    private func commit(
        _ messages: [ActualSyncDecodedMessage], operation: RuleBudgetOperation, in opening: BudgetSession
    ) async throws {
        let database = opening.database
        let budgetID = opening.budgetID
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
        let change = try await database.commitUserAction(
            messages,
            descriptor: .rule(RuleActionDescriptor(operation: operation)),
            source: .ui
        ).change
        guard store.ownsSyncSession(database: database, budgetID: budgetID, generation: opening.generation) else { return }
        await store.finishCommittedWrite(database: database, budgetID: budgetID, change: change)
    }

    private func refreshRulesCache(in opening: BudgetSession) async throws -> Bool {
        let database = opening.database
        let budgetID = opening.budgetID
        let cache = opening.rules
        let ticket = cache.reads.begin()
        let loaded = try await RuleSQL.fetchRules(in: database)
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
        #if DEBUG
        if let hook = store.testSeams?.rulesReadHook {
            try await hook(budgetID)
            try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
        }
        #endif
        guard cache.reads.accept(ticket) else { return false }
        cache.values = loaded
        return true
    }
}

extension RuleWorkflows: RuleRepositoryProtocol { }

extension RuleWorkflows: BudgetCacheOwner {
    func invalidateCaches(_ caches: Set<BudgetCache>, in opening: BudgetSession) {
        opening.rules.reads.invalidate()
        opening.rules.values = nil
    }

    /// Re-reads the rules whether or not a screen loaded them, so a read
    /// already in flight is superseded rather than published. Losing to a
    /// newer read is success: that read has published.
    func refreshCaches(
        _ caches: Set<BudgetCache>,
        after change: BudgetDataChange,
        database: BudgetDatabase,
        budgetID: String
    ) async throws {
        guard let opening = store.session else { throw CancellationError() }
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
        _ = try await refreshRulesCache(in: opening)
    }
}
