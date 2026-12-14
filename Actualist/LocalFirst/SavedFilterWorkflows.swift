import Foundation

/// Saved transaction filters on the store: the cached list's refresh and its
/// request revisions, and create, update and delete with their durable tail.
/// The store owns it; the filter cache (`savedTransactionFiltersByBudget`)
/// stays on the store, which publishes it.
@MainActor
final class SavedFilterWorkflows {
    // The store creates this lazily and keeps it for its whole life, so the
    // store outlives every holder of it.
    private unowned let store: LocalFirstActualStore
    /// The newest read published per budget, so an older read cannot replace it.
    /// A newer read that only started does not count: it may still fail.
    private var publishedFilterRevisionByBudget: [String: UInt64] = [:]
    private var nextSavedTransactionFilterReadRevision: UInt64 = 0

    init(store: LocalFirstActualStore) {
        self.store = store
    }

    /// Called where the store clears its budget session.
    func resetRequestSession() { publishedFilterRevisionByBudget = [:] }

    func refreshSavedTransactionFilters(budgetID: String) async throws -> SavedTransactionFilterReadResult {
        let database = try store.requireDatabase(for: budgetID)
        let generation = store.budgetSessionGeneration
        nextSavedTransactionFilterReadRevision &+= 1
        let revision = nextSavedTransactionFilterReadRevision
        let result = try await SavedFilterSQL.fetchSavedTransactionFilters(in: database)
        try requireSavedFilterSession(database: database, budgetID: budgetID, generation: generation)
        guard revision > publishedFilterRevisionByBudget[budgetID, default: 0] else {
            throw CancellationError()
        }
        publishedFilterRevisionByBudget[budgetID] = revision
        store.savedTransactionFiltersByBudget[budgetID] = result
        return result
    }

    /// A live saved filter from the last read of the list.
    func cachedSavedTransactionFilter(id: String, budgetID: String) -> SavedTransactionFilter? {
        guard case .available(let filters) = store.savedTransactionFiltersByBudget[budgetID] else { return nil }
        return filters.first { $0.id == id && !$0.tombstone }
    }

    func createSavedTransactionFilter(
        context: SavedTransactionFilterMutationContext,
        draft: SavedTransactionFilterDraft
    ) async throws -> SavedTransactionFilterMutationResult {
        let database = try requireSavedFilterMutationSession(context)
        var builder = LocalFirstSyncMessageBuilder()
        #if DEBUG
        await store.testSeams?.savedFilterBeforeCommitHook?()
        #endif
        try requireSavedFilterSession(database: database, context: context)
        let receipt = try await SavedFilterSQL.createSavedTransactionFilter(
            id: UUID().uuidString,
            draft: draft,
            builder: &builder,
            in: database
        )
        #if DEBUG
        await awaitSavedFilterAfterCommitHook()
        #endif
        return await finishSavedTransactionFilterMutation(
            receipt: receipt, database: database, context: context
        )
    }

    func updateSavedTransactionFilter(
        context: SavedTransactionFilterMutationContext,
        update: SavedTransactionFilterUpdate
    ) async throws -> SavedTransactionFilterMutationResult {
        let database = try requireSavedFilterMutationSession(context)
        var builder = LocalFirstSyncMessageBuilder()
        #if DEBUG
        await store.testSeams?.savedFilterBeforeCommitHook?()
        #endif
        try requireSavedFilterSession(database: database, context: context)
        let receipt = try await SavedFilterSQL.updateSavedTransactionFilter(update, builder: &builder, in: database)
        #if DEBUG
        await awaitSavedFilterAfterCommitHook()
        #endif
        return await finishSavedTransactionFilterMutation(
            receipt: receipt, database: database, context: context
        )
    }

    func deleteSavedTransactionFilter(
        context: SavedTransactionFilterMutationContext,
        filterID: String
    ) async throws -> SavedTransactionFilterMutationResult {
        let database = try requireSavedFilterMutationSession(context)
        var builder = LocalFirstSyncMessageBuilder()
        #if DEBUG
        await store.testSeams?.savedFilterBeforeCommitHook?()
        #endif
        try requireSavedFilterSession(database: database, context: context)
        let receipt = try await SavedFilterSQL.deleteSavedTransactionFilter(id: filterID, builder: &builder, in: database)
        #if DEBUG
        await awaitSavedFilterAfterCommitHook()
        #endif
        return await finishSavedTransactionFilterMutation(
            receipt: receipt, database: database, context: context
        )
    }

    /// Runs after a successful pull, so a filter just edited on another device is repaired from its
    /// newest conditions. A failure changes nothing and the next sync tries again.
    func repairPayeeFieldsAfterSync(budgetID: String, database: BudgetDatabase, generation: Int) async {
        let context = SavedTransactionFilterMutationContext(budgetID: budgetID, generation: generation)
        var builder = LocalFirstSyncMessageBuilder()
        guard (try? requireSavedFilterSession(database: database, context: context)) != nil,
              let receipt = try? await SavedFilterSQL.repairPayeeFields(builder: &builder, in: database) else { return }
        _ = await finishSavedTransactionFilterMutation(receipt: receipt, database: database, context: context)
    }

    private func finishSavedTransactionFilterMutation(
        receipt: SavedTransactionFilterCommitReceipt,
        database: BudgetDatabase,
        context: SavedTransactionFilterMutationContext
    ) async -> SavedTransactionFilterMutationResult {
        // The commit receipt is already durable; caller cancellation or session
        // retirement may only affect refresh/publication, never report save failure.
        let tail: DurableCommitTailOutcome<[SavedTransactionFilter]> = await store.finishDurableCommit(
            database: database,
            budgetID: context.budgetID,
            change: receipt.change,
            flushes: receipt.changed,
            invalidatesFeedCachesOnFailure: false,
            requireSession: { [self] in try requireSavedFilterSession(database: database, context: context) },
            reload: { [self] in
                try await store.cacheCoherence.apply(receipt.change, database: database, budgetID: context.budgetID)
                if case .available(let filters) = store.savedTransactionFiltersByBudget[context.budgetID] {
                    return filters
                }
                guard case .available(let filters) = try await refreshSavedTransactionFilters(budgetID: context.budgetID) else {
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

    private func requireSavedFilterSession(
        database: BudgetDatabase,
        context: SavedTransactionFilterMutationContext
    ) throws {
        try requireSavedFilterSession(
            database: database,
            budgetID: context.budgetID,
            generation: context.generation
        )
    }

    private func requireSavedFilterSession(
        database: BudgetDatabase,
        budgetID: String,
        generation: Int
    ) throws {
        guard store.ownsSyncSession(database: database, budgetID: budgetID, generation: generation) else {
            throw CancellationError()
        }
    }

    private func requireSavedFilterMutationSession(
        _ context: SavedTransactionFilterMutationContext
    ) throws -> BudgetDatabase {
        guard store.openedBudgetID == context.budgetID,
              store.budgetSessionGeneration == context.generation else {
            throw CancellationError()
        }
        let database = try store.requireDatabase(for: context.budgetID)
        try requireSavedFilterSession(database: database, context: context)
        return database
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
        do {
            _ = try await refreshSavedTransactionFilters(budgetID: budgetID)
        } catch is CancellationError where !Task.isCancelled && store.ownsSyncSession(database: database, budgetID: budgetID) {
            // A newer read has published.
        }
    }
}

/// The refresh after a committed saved-filter write could not read the filters.
private struct SavedFilterRefreshUnavailable: Error {}
