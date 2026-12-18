import Foundation
import Observation

@MainActor
@Observable
final class SavedFilterCacheState {
    /// Nil until read. Unavailable is a capability result, distinct from an empty list.
    private(set) var result: SavedTransactionFilterReadResult?
    @ObservationIgnored private var nextSequence: UInt64 = 0
    @ObservationIgnored private var publishedSequence: UInt64 = 0

    fileprivate func beginRead() -> UInt64 {
        nextSequence &+= 1
        return nextSequence
    }

    fileprivate func publish(_ result: SavedTransactionFilterReadResult, sequence: UInt64) -> Bool {
        // A newer attempt can still fail. Only a published read supersedes this one.
        guard sequence > publishedSequence else { return false }
        publishedSequence = sequence
        self.result = result
        return true
    }
}

/// The repository stays with the store. Each opening owns its list and read ordering.
@MainActor
final class SavedFilterWorkflows {
    private unowned let store: LocalFirstActualStore

    init(store: LocalFirstActualStore) {
        self.store = store
    }

    func refreshSavedTransactionFilters(budgetID: String) async throws -> SavedTransactionFilterReadResult {
        guard let opening = store.session, opening.budgetID == budgetID else {
            throw LocalFirstError.budgetNotOpened
        }
        guard let result = try await refreshFilters(in: opening) else { throw CancellationError() }
        return result
    }

    private func refreshFilters(in opening: BudgetSession) async throws -> SavedTransactionFilterReadResult? {
        let database = opening.database
        let budgetID = opening.budgetID
        let cache = opening.savedFilters
        let sequence = cache.beginRead()
        let result = try await SavedFilterSQL.fetchSavedTransactionFilters(in: database)
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
        #if DEBUG
        if let hook = store.testSeams?.readPublicationHook {
            await hook(.savedFilters)
            try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
        }
        #endif
        return cache.publish(result, sequence: sequence) ? result : nil
    }

    /// A live saved filter from the last read of the list.
    func cachedSavedTransactionFilter(id: String, budgetID: String) -> SavedTransactionFilter? {
        guard let opening = store.session, opening.budgetID == budgetID,
              case .available(let filters) = opening.savedFilters.result else { return nil }
        return filters.first { $0.id == id && !$0.tombstone }
    }

    func createSavedTransactionFilter(
        context: SavedTransactionFilterMutationContext,
        draft: SavedTransactionFilterDraft
    ) async throws -> SavedTransactionFilterMutationResult {
        let opening = try requireSavedFilterMutationSession(context)
        let database = opening.database
        var builder = LocalFirstSyncMessageBuilder()
        #if DEBUG
        await store.testSeams?.savedFilterBeforeCommitHook?()
        #endif
        try store.requireSyncSession(database: database, budgetID: context.budgetID, generation: context.generation)
        let receipt = try await SavedFilterSQL.createSavedTransactionFilter(
            id: UUID().uuidString,
            draft: draft,
            builder: &builder,
            in: database
        )
        #if DEBUG
        await awaitSavedFilterAfterCommitHook()
        #endif
        return await finishSavedTransactionFilterMutation(receipt: receipt, in: opening)
    }

    func updateSavedTransactionFilter(
        context: SavedTransactionFilterMutationContext,
        update: SavedTransactionFilterUpdate
    ) async throws -> SavedTransactionFilterMutationResult {
        let opening = try requireSavedFilterMutationSession(context)
        let database = opening.database
        var builder = LocalFirstSyncMessageBuilder()
        #if DEBUG
        await store.testSeams?.savedFilterBeforeCommitHook?()
        #endif
        try store.requireSyncSession(database: database, budgetID: context.budgetID, generation: context.generation)
        let receipt = try await SavedFilterSQL.updateSavedTransactionFilter(update, builder: &builder, in: database)
        #if DEBUG
        await awaitSavedFilterAfterCommitHook()
        #endif
        return await finishSavedTransactionFilterMutation(receipt: receipt, in: opening)
    }

    func deleteSavedTransactionFilter(
        context: SavedTransactionFilterMutationContext,
        filterID: String
    ) async throws -> SavedTransactionFilterMutationResult {
        let opening = try requireSavedFilterMutationSession(context)
        let database = opening.database
        var builder = LocalFirstSyncMessageBuilder()
        #if DEBUG
        await store.testSeams?.savedFilterBeforeCommitHook?()
        #endif
        try store.requireSyncSession(database: database, budgetID: context.budgetID, generation: context.generation)
        let receipt = try await SavedFilterSQL.deleteSavedTransactionFilter(id: filterID, builder: &builder, in: database)
        #if DEBUG
        await awaitSavedFilterAfterCommitHook()
        #endif
        return await finishSavedTransactionFilterMutation(receipt: receipt, in: opening)
    }

    /// Runs after a successful pull, so a filter just edited on another device is repaired from its
    /// newest conditions. A failure changes nothing and the next sync tries again.
    func repairPayeeFieldsAfterSync(budgetID: String, database: BudgetDatabase, generation: Int) async {
        guard let opening = store.session,
              store.ownsSyncSession(database: database, budgetID: budgetID, generation: generation) else { return }
        var builder = LocalFirstSyncMessageBuilder()
        guard let receipt = try? await SavedFilterSQL.repairPayeeFields(builder: &builder, in: database) else { return }
        _ = await finishSavedTransactionFilterMutation(receipt: receipt, in: opening)
    }

    private func finishSavedTransactionFilterMutation(
        receipt: SavedTransactionFilterCommitReceipt,
        in opening: BudgetSession
    ) async -> SavedTransactionFilterMutationResult {
        let database = opening.database
        let budgetID = opening.budgetID
        let requireSession: @MainActor () throws -> Void = { [store] in
            try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
        }
        // Retirement or caller cancellation cannot turn a durable receipt into a failed save.
        let tail: DurableCommitTailOutcome<[SavedTransactionFilter]> = await store.finishDurableCommit(
            database: database,
            budgetID: budgetID,
            change: receipt.change,
            flushes: receipt.changed,
            invalidatesFeedCachesOnFailure: false,
            requireSession: requireSession,
            reload: { [self] in
                try await store.cacheCoherence.apply(receipt.change, database: database, budgetID: budgetID)
                try requireSession()
                if case .available(let filters) = opening.savedFilters.result { return filters }
                guard case .available(let filters) = try await refreshFilters(in: opening) else {
                    throw SavedFilterRefreshUnavailable()
                }
                return filters
            }
        )
        return SavedTransactionFilterMutationResult(
            filters: tail.value,
            changed: receipt.changed,
            appliedMessageCount: receipt.appliedMessageCount,
            refreshPending: tail.refreshPending,
            sessionCurrent: tail.sessionCurrent
        )
    }

    #if DEBUG
    private func awaitSavedFilterAfterCommitHook() async {
        guard let hook = store.testSeams?.savedFilterAfterCommitHook else { return }
        await Task { @MainActor in await hook() }.value
    }
    #endif

    private func requireSavedFilterMutationSession(
        _ context: SavedTransactionFilterMutationContext
    ) throws -> BudgetSession {
        guard let opening = store.session, opening.budgetID == context.budgetID,
              opening.generation == context.generation else { throw CancellationError() }
        return opening
    }
}

extension SavedFilterWorkflows: SavedTransactionFilterRepositoryProtocol { }

extension SavedFilterWorkflows: BudgetCacheOwner {
    /// Re-reads the filters whether or not a screen loaded them, so a read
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
        _ = try await refreshFilters(in: opening)
    }
}

/// The refresh after a committed saved-filter write could not read the filters.
private struct SavedFilterRefreshUnavailable: Error {}
