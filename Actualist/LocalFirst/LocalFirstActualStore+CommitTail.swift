import Foundation

/// What a durable commit tail reports once the database write has landed.
struct DurableCommitTailOutcome<Value: Sendable>: Sendable {
    /// The value the reload produced. Nil when the refresh did not complete.
    let value: Value?
    /// The write is durable but the local caches may not reflect it yet.
    let refreshPending: Bool
    /// The session that issued the write is still the open one.
    let sessionCurrent: Bool
}

/// The post-commit tail every local write shares: refresh the caches the
/// change made stale (`CacheCoherenceWorkflows.apply`), then schedule an
/// outbox flush. The flush is scheduled even when the refresh fails, because
/// the committed messages are already enqueued and must still reach the
/// server. A failed or cancelled refresh is reported as `refreshPending`
/// instead of turning a durable write into a failed one.
///
/// The tail rule: a write that has committed is never reported
/// as cancelled or failed, whichever tail it uses.
/// - User-repeatable writes (create, update, delete, categorize, assign, Move
///   Money, Holds, Wallet import) finish through `finishDurableCommit`, whose
///   unstructured MainActor task keeps caller cancellation out of the refresh
///   and the post-commit read, so the caller always gets the committed result
///   (or `refreshPending`) and its draft is spent. Repeating one of these
///   writes would duplicate it.
/// - Idempotent last-write-wins writes (notes, hide, rename, payee and rule
///   edits, carryover, templates) keep the attached tail below. Repeating one
///   re-sends the same final value, so a cancelled refresh only costs a stale
///   cache, reported as `refreshPending`.
/// - `ScheduleAdvancement` keeps its own tail: it runs in the background and
///   has no caller to attach to.
extension LocalFirstActualStore {
    /// Tail for last-write-wins writes that return to a still-attached caller.
    ///
    /// A refresh failure, including cancellation, invalidates the issuing
    /// opening's feeds and schedules a flush only while it is still current.
    /// Cancellation is not rethrown: the write is durable.
    ///
    /// - Returns: The refresh error when the write committed but the refresh
    ///   is pending; nil when the caches show the write.
    @discardableResult
    func finishCommittedWrite(
        database: BudgetDatabase,
        budgetID: String,
        change: BudgetDataChange
    ) async -> (any Error)? {
        let generation = budgetSessionGeneration
        let failure: (any Error)?
        do {
            try await cacheCoherence.apply(change, database: database, budgetID: budgetID)
            failure = nil
        } catch {
            failure = error
        }
        guard ownsSyncSession(database: database, budgetID: budgetID, generation: generation) else {
            return failure ?? CancellationError()
        }
        if failure != nil {
            transactions.invalidateTransactionFeedCaches(budgetID: budgetID)
        }
        await schedulePendingLocalMessageFlush(database: database, budgetID: budgetID)
        return failure
    }

    /// Tail for durable receipts that must survive caller cancellation and
    /// session retirement. An unstructured MainActor task owns publication, so
    /// the caller can neither erase nor misreport the commit.
    ///
    /// `requireSession` throws when the issuing session is gone. It runs before
    /// the reload and after the flush; `reload` places its own checks between
    /// awaited steps. After any failure the flush is still scheduled while the
    /// session is current. `invalidatesFeedCachesOnFailure` and `flushes` keep
    /// the per-site differences explicit.
    func finishDurableCommit<Value: Sendable>(
        database: BudgetDatabase,
        budgetID: String,
        change: BudgetDataChange,
        flushes: Bool = true,
        invalidatesFeedCachesOnFailure: Bool = true,
        requireSession: @escaping @MainActor () throws -> Void,
        reload: @escaping @MainActor () async throws -> Value
    ) async -> DurableCommitTailOutcome<Value> {
        await Task { @MainActor [self] in
            do {
                try requireSession()
                let value = try await reload()
                try requireSession()
                if flushes {
                    await schedulePendingLocalMessageFlush(database: database, budgetID: budgetID)
                    try requireSession()
                }
                return DurableCommitTailOutcome(value: value, refreshPending: false, sessionCurrent: true)
            } catch {
                var sessionCurrent = (try? requireSession()) != nil
                if sessionCurrent {
                    if invalidatesFeedCachesOnFailure {
                        transactions.invalidateTransactionFeedCaches(budgetID: budgetID)
                    }
                    if flushes {
                        await schedulePendingLocalMessageFlush(database: database, budgetID: budgetID)
                        sessionCurrent = (try? requireSession()) != nil
                    }
                }
                return DurableCommitTailOutcome(value: nil, refreshPending: true, sessionCurrent: sessionCurrent)
            }
        }.value
    }

    /// `finishDurableCommit` that refreshes what `change` made stale, bound to
    /// the session generation captured when the write began.
    func finishDurableWrite(
        database: BudgetDatabase,
        budgetID: String,
        generation: Int,
        change: BudgetDataChange
    ) async -> DurableCommitTailOutcome<Void> {
        await finishDurableCommit(
            database: database,
            budgetID: budgetID,
            change: change,
            requireSession: { [self] in
                try requireSyncSession(database: database, budgetID: budgetID, generation: generation)
            },
            reload: { [self] in
                try await cacheCoherence.apply(change, database: database, budgetID: budgetID)
            }
        )
    }

    /// `finishDurableWrite` that also returns `month`, read inside the durable
    /// task so a cancelled caller cannot lose it.
    ///
    /// - Returns: The month, or nil when the write committed but the refresh is
    ///   pending (a failed read or a retired session).
    func finishDurableBudgetWrite(
        database: BudgetDatabase,
        budgetID: String,
        generation: Int,
        change: BudgetDataChange,
        month: String
    ) async -> LoadedBudgetMonth? {
        let requireSession: @MainActor () throws -> Void = { [self] in
            try requireSyncSession(database: database, budgetID: budgetID, generation: generation)
        }
        let tail: DurableCommitTailOutcome<LoadedBudgetMonth> = await finishDurableCommit(
            database: database,
            budgetID: budgetID,
            change: change,
            requireSession: requireSession,
            reload: { [self] in
                try await cacheCoherence.apply(change, database: database, budgetID: budgetID)
                try requireSession()
                return try await budget.readBudgetMonth(budgetID: budgetID, month: month, allowingFallback: false)
            }
        )
        return tail.value
    }
}
