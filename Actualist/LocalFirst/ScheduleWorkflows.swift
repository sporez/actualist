import Foundation
import Observation

@MainActor
@Observable
final class ScheduleCacheState {
    fileprivate(set) var snapshot: LoadedSchedules?
    fileprivate(set) var refusals: [ScheduleAutoPostRefusal] = []
    fileprivate(set) var hasSkippedRuleNotice = false
    @ObservationIgnored fileprivate var reads = OperationGeneration()
    @ObservationIgnored let postingGate = SchedulePostingGate()
}

/// The repository survives a switch. Reads and posting leases belong to one opening.
@MainActor
final class ScheduleWorkflows {
    private unowned let store: LocalFirstActualStore

    init(store: LocalFirstActualStore) {
        self.store = store
    }

    func hasAutoPostSkippedRuleNotice(budgetID: String) -> Bool {
        (try? BudgetSession.require(store.session, for: budgetID).schedules.hasSkippedRuleNotice) ?? false
    }

    func cachedSchedules(budgetID: String) -> LoadedSchedules? {
        try? BudgetSession.require(store.session, for: budgetID).schedules.snapshot
    }

    var scheduleAutoPostRefusals: [ScheduleAutoPostRefusal] { store.session?.schedules.refusals ?? [] }

    func refreshSchedules(
        budgetID: String,
        asOf today: String
    ) async throws -> LoadedSchedules {
        try Task.checkCancellation()
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let database = opening.database
        let cache = opening.schedules
        let ticket = cache.reads.begin()
        let loaded = try await ScheduleSQL.fetchSchedules(budgetID: budgetID, today: today, in: database)
        // Refusals persist with the budget so a same-day relaunch, which skips
        // the once-a-day run, still shows them.
        let storedRefusals = (try? await SchedulePostingSQL.scheduleAutoPostRefusals(in: database)) ?? []
        #if DEBUG
        await store.testSeams?.scheduleReadHook?(budgetID, today)
        #endif
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
        guard cache.reads.isCurrent(ticket, requiringNotCancelled: false),
              loaded.budgetID == budgetID else {
            throw CancellationError()
        }
        cache.snapshot = loaded
        let retained = ScheduleAutoPostRefusalReconciler.retained(storedRefusals, in: loaded)
        cache.refusals = retained
        let ended = storedRefusals.filter { !retained.contains($0) }
        if !ended.isEmpty {
            try? await SchedulePostingSQL.removeScheduleAutoPostRefusals(ended, in: database)
            try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
            guard cache.reads.isCurrent(ticket, requiringNotCancelled: false) else { throw CancellationError() }
        }
        return loaded
    }

    /// Refresh used after a committed write. A newer schedules read (or an
    /// invalidation) supersedes this one with `CancellationError`, which leaves
    /// current data and is not a failed refresh. Any other failure still throws.
    func refreshSchedulesAfterWrite(budgetID: String, asOf today: String) async throws {
        do {
            _ = try await refreshSchedules(budgetID: budgetID, asOf: today)
        } catch is CancellationError where !Task.isCancelled {
            return
        }
    }

    func invalidateScheduleCache(budgetID: String) {
        guard let cache = try? BudgetSession.require(store.session, for: budgetID).schedules else { return }
        cache.snapshot = nil
        cache.reads.begin()
    }

    func scheduleMutationSessionContext(
        budgetID: String
    ) throws -> ScheduleMutationSessionContext {
        _ = try store.requireDatabase(for: budgetID)
        return ScheduleMutationSessionContext(budgetID: budgetID, generation: store.budgetSessionGeneration)
    }

    func scheduleMutationReview(
        budgetID: String,
        scheduleID: String
    ) async throws -> ReviewedScheduleMutation {
        let context = try scheduleMutationSessionContext(budgetID: budgetID)
        let database = try store.requireDatabase(for: budgetID)
        let revision = try await ScheduleReviewSQL.scheduleMutationReview(budgetID: budgetID, scheduleID: scheduleID, in: database)
        try requireScheduleSession(context, database: database, stale: ScheduleMutationCommandError.reviewChanged)
        return ReviewedScheduleMutation(context: context, revision: revision)
    }

    func createSchedule(
        _ command: ScheduleCreateCommand,
        context: ScheduleMutationSessionContext
    ) async throws -> ScheduleMutationOutcome {
        try Task.checkCancellation()
        guard context.budgetID == command.budgetID else {
            throw ScheduleMutationCommandError.reviewChanged
        }
        let database = try store.requireDatabase(for: command.budgetID)
        try requireScheduleSession(context, database: database, stale: ScheduleMutationCommandError.reviewChanged)
        #if DEBUG
        await store.testSeams?.scheduleMutationBeforeCommitHook?()
        #endif
        try Task.checkCancellation()
        try requireScheduleSession(context, database: database, stale: ScheduleMutationCommandError.reviewChanged)
        let commit: LocalCommitResult<ScheduleMutationResult>
        do {
            commit = try await ScheduleEditSQL.createSchedule(command, in: database)
        } catch LocalFirstError.budgetNotOpened {
            throw ScheduleMutationCommandError.reviewChanged
        }
        #if DEBUG
        await store.testSeams?.scheduleMutationAfterCommitHook?()
        #endif
        return await finishScheduleMutation(commit, database: database, context: context)
    }

    func updateSchedule(
        review: ReviewedScheduleMutation,
        fields: ScheduleEditFields,
        asOfDayID: String,
        now: Date
    ) async throws -> ScheduleMutationOutcome {
        try await commitScheduleMutation(review: review) { database in
            try await ScheduleEditSQL.updateSchedule(
                review: review.revision,
                fields: fields,
                asOfDayID: asOfDayID,
                now: now,
                in: database
            )
        }
    }

    func deleteSchedule(review: ReviewedScheduleMutation) async throws -> ScheduleMutationOutcome {
        try await commitScheduleMutation(review: review) { database in
            try await ScheduleEditSQL.deleteSchedule(review: review.revision, in: database)
        }
    }

    func skipNextDate(
        review: ReviewedScheduleMutation,
        now: Date
    ) async throws -> ScheduleMutationOutcome {
        try await commitScheduleMutation(review: review) { database in
            try await ScheduleEditSQL.skipNextDate(review: review.revision, now: now, in: database)
        }
    }

    func completeSchedule(review: ReviewedScheduleMutation) async throws -> ScheduleMutationOutcome {
        try await commitScheduleMutation(review: review) { database in
            try await ScheduleEditSQL.completeSchedule(review: review.revision, in: database)
        }
    }

    private func commitScheduleMutation(
        review: ReviewedScheduleMutation,
        write: @escaping @MainActor (BudgetDatabase) async throws -> LocalCommitResult<ScheduleMutationResult>
    ) async throws -> ScheduleMutationOutcome {
        try Task.checkCancellation()
        let context = review.context
        let database = try store.requireDatabase(for: context.budgetID)
        try requireScheduleSession(context, database: database, stale: ScheduleMutationCommandError.reviewChanged)
        guard review.revision.budgetID == context.budgetID else {
            throw ScheduleMutationCommandError.reviewChanged
        }
        #if DEBUG
        await store.testSeams?.scheduleMutationBeforeCommitHook?()
        #endif
        try Task.checkCancellation()
        try requireScheduleSession(context, database: database, stale: ScheduleMutationCommandError.reviewChanged)
        let commit: LocalCommitResult<ScheduleMutationResult>
        do {
            commit = try await write(database)
        } catch LocalFirstError.budgetNotOpened {
            throw ScheduleMutationCommandError.reviewChanged
        }
        #if DEBUG
        await store.testSeams?.scheduleMutationAfterCommitHook?()
        #endif
        return await finishScheduleMutation(commit, database: database, context: context)
    }

    /// The review's session is still the open one. A changed generation
    /// throws the operation's own `stale` error (its review changed); a
    /// switched budget or cancellation throws `CancellationError`.
    private func requireScheduleSession(
        _ context: ScheduleMutationSessionContext,
        database: BudgetDatabase,
        stale: any Error
    ) throws {
        guard context.generation == store.budgetSessionGeneration else { throw stale }
        try store.requireSyncSession(database: database, budgetID: context.budgetID, generation: context.generation)
    }

    private func finishScheduleMutation(
        _ commit: LocalCommitResult<ScheduleMutationResult>,
        database: BudgetDatabase,
        context: ScheduleMutationSessionContext
    ) async -> ScheduleMutationOutcome {
        let receipt = commit.outcome
        guard receipt.kind != .unchanged, receipt.appliedMessageCount > 0 else {
            return ScheduleMutationOutcome(receipt: receipt, refreshPending: false)
        }

        // This unstructured MainActor task owns publication after the database has
        // committed. Caller cancellation cannot erase or misreport that receipt.
        let tail = await store.finishDurableCommit(
            database: database,
            budgetID: context.budgetID,
            change: commit.change,
            invalidatesFeedCachesOnFailure: false,
            requireSession: { [self] in try requireScheduleSession(context, database: database, stale: ScheduleMutationCommandError.reviewChanged) },
            reload: { [self] in
                try await store.cacheCoherence.apply(commit.change, database: database, budgetID: context.budgetID)
                #if DEBUG
                try await store.testSeams?.scheduleMutationBeforeRefreshHook?()
                #endif
                try requireScheduleSession(context, database: database, stale: ScheduleMutationCommandError.reviewChanged)
                try await refreshSchedulesAfterWrite(budgetID: context.budgetID, asOf: ActualDateOnly.today())
            }
        )
        return ScheduleMutationOutcome(receipt: receipt, refreshPending: tail.refreshPending)
    }

    func schedulePostingAvailability(budgetID: String) throws -> SchedulePostingAvailability {
        _ = try store.requireDatabase(for: budgetID)
        if store.isDemoBudgetActive {
            return SchedulePostingAvailability(
                canPost: false,
                reason: "Demo budgets cannot be remotely synced, so schedule posting is unavailable."
            )
        }
        guard let serverURLString = store.openedServerURLString,
              !serverURLString.isEmpty else {
            return SchedulePostingAvailability(
                canPost: false,
                reason: "Connect to an Actual server before posting a scheduled transaction."
            )
        }
        guard try store.keychain.readActualSyncToken() != nil else {
            return SchedulePostingAvailability(
                canPost: false,
                reason: "Sign in and sync this budget before posting a scheduled transaction."
            )
        }
        return SchedulePostingAvailability(canPost: true, reason: nil)
    }

    func schedulePostingReview(
        budgetID: String,
        scheduleID: String
    ) async throws -> SchedulePostingReview {
        let session = try scheduleMutationSessionContext(budgetID: budgetID)
        let database = try store.requireDatabase(for: budgetID)
        let mutation = try await ScheduleReviewSQL.scheduleMutationReview(budgetID: budgetID, scheduleID: scheduleID, in: database)
        try requireScheduleSession(session, database: database, stale: SchedulePostingError.reviewChanged)
        return SchedulePostingReview(session: session, mutation: mutation)
    }

    func postSchedule(
        review: SchedulePostingReview,
        date: SchedulePostingDate,
        onPhaseChange: @escaping @MainActor @Sendable (SchedulePostingPhase) -> Void = { _ in }
    ) async throws -> SchedulePostingReceipt {
        try Task.checkCancellation()
        let session = review.session
        let opening = try BudgetSession.require(store.session, for: session.budgetID)
        let database = opening.database
        try requireScheduleSession(session, database: database, stale: SchedulePostingError.reviewChanged)
        guard review.mutation.budgetID == session.budgetID else {
            throw SchedulePostingError.reviewChanged
        }
        let postingGate = opening.schedules.postingGate
        let lease = try postingGate.acquire(
            budgetID: session.budgetID,
            scheduleID: review.mutation.scheduleID,
            sessionGeneration: session.generation
        )
        defer { postingGate.release(lease) }
        // Demo mode's successful local reload is not a remote synchronization
        // and cannot satisfy the explicit sync-first posting contract.
        let availability = try schedulePostingAvailability(budgetID: session.budgetID)
        guard availability.canPost else {
            throw SchedulePostingError.syncRequired
        }
        guard let serverURLString = store.openedServerURLString else { throw SchedulePostingError.syncRequired }

        _ = try await store.pullAndReload(
            budgetID: session.budgetID,
            serverURLString: serverURLString,
            performsScheduleAdvancement: false
        )
        try requireScheduleSession(session, database: database, stale: SchedulePostingError.reviewChanged)

        let currentReview = try await ScheduleReviewSQL.scheduleMutationReview(
            budgetID: session.budgetID,
            scheduleID: review.mutation.scheduleID,
            in: database
        )
        try requireScheduleSession(session, database: database, stale: SchedulePostingError.reviewChanged)
        guard currentReview == review.mutation else {
            throw SchedulePostingError.reviewChanged
        }

        let today = ActualDateOnly.today()
        let loaded = try await ScheduleSQL.fetchSchedules(budgetID: session.budgetID, today: today, in: database)
        try requireScheduleSession(session, database: database, stale: SchedulePostingError.reviewChanged)
        guard let detail = loaded.detail(id: review.mutation.scheduleID),
              detail.capabilities.canPost,
              detail.status.allowsManualPosting,
              detail.account.availability == .available,
              let accountID = detail.account.id,
              let amount = detail.amount.postingAmount else {
            throw SchedulePostingError.occurrenceNoLongerPostable
        }
        let postedDayID: String
        switch date {
        case .scheduled:
            guard let scheduled = detail.effectiveNextDate else {
                throw SchedulePostingError.unsupportedSchedule
            }
            postedDayID = scheduled
        case .today(let selectedDayID):
            guard selectedDayID == today else { throw SchedulePostingError.reviewChanged }
            postedDayID = selectedDayID
        }
        guard let transactionDate = ActualDateOnly.noonDate(fromDayID: postedDayID) else {
            throw SchedulePostingError.unsupportedSchedule
        }

        let payeeID = detail.payee.postingPayeeID
        let baseDraft = TransactionDraft(
            accountID: accountID,
            date: transactionDate,
            amountMinorUnits: amount,
            payeeID: payeeID,
            payeeName: detail.payee.name ?? "",
            categoryID: nil,
            notes: nil,
            cleared: false,
            isTransfer: false,
            scheduleID: detail.id
        )
        let transactionID = UUID().uuidString
        try requireScheduleSession(session, database: database, stale: SchedulePostingError.reviewChanged)
        try Task.checkCancellation()
        onPhaseChange(.submitting)
        let commit: LocalCommitResult<SchedulePostingWriteReceipt>
        do {
            commit = try await SchedulePostingSQL.postScheduleOccurrence(
                review: currentReview,
                draft: baseDraft,
                transactionID: transactionID,
                postedDayID: postedDayID,
                asOf: today,
                in: database
            )
        } catch ScheduleMutationCommandError.reviewChanged {
            throw SchedulePostingError.reviewChanged
        } catch ScheduleMutationCommandError.unsupportedCapability {
            throw SchedulePostingError.unsupportedSchedule
        } catch ScheduleMutationCommandError.unsupportedSchema {
            throw SchedulePostingError.unsupportedSchedule
        }
        #if DEBUG
        await store.testSeams?.scheduleMutationAfterCommitHook?()
        #endif
        return await finishSchedulePosting(
            commit,
            database: database,
            session: session
        )
    }

    private func finishSchedulePosting(
        _ commit: LocalCommitResult<SchedulePostingWriteReceipt>,
        database: BudgetDatabase,
        session: ScheduleMutationSessionContext
    ) async -> SchedulePostingReceipt {
        let receipt = commit.outcome
        // The retained finisher owns publication after commit. Cancellation of
        // the caller cannot turn a durable post into an apparent failed write.
        let tail = await store.finishDurableCommit(
            database: database,
            budgetID: session.budgetID,
            change: commit.change,
            requireSession: { [self] in try requireScheduleSession(session, database: database, stale: SchedulePostingError.reviewChanged) },
            reload: { [self] in
                try await store.cacheCoherence.apply(
                    commit.change.adding(accountIDs: receipt.affectedAccountIDs),
                    database: database,
                    budgetID: session.budgetID
                )
                try requireScheduleSession(session, database: database, stale: SchedulePostingError.reviewChanged)
                try await refreshSchedulesAfterWrite(budgetID: session.budgetID, asOf: ActualDateOnly.today())
            }
        )
        let refreshPending = tail.refreshPending
        return SchedulePostingReceipt(
            scheduleID: receipt.scheduleID,
            transactionID: receipt.transactionID,
            occurrenceDayID: receipt.occurrenceDayID,
            postedDayID: receipt.postedDayID,
            appliedMessageCount: receipt.appliedMessageCount,
            refreshPending: refreshPending,
            skippedUnsupportedRule: receipt.skippedUnsupportedRule
        )
    }

    func scheduleConversionSessionContext(budgetID: String) throws -> ScheduleMutationSessionContext {
        _ = try store.requireDatabase(for: budgetID)
        return ScheduleMutationSessionContext(budgetID: budgetID, generation: store.budgetSessionGeneration)
    }

    func scheduleConversionReview(
        budgetID: String,
        transactionID: String,
        asOfDayID: String
    ) async throws -> ScheduleConversionReview {
        let context = try scheduleConversionSessionContext(budgetID: budgetID)
        let database = try store.requireDatabase(for: budgetID)
        let review = try await ScheduleConversionSQL.scheduleConversionReview(
            context: context,
            transactionID: transactionID,
            asOfDayID: asOfDayID,
            identity: .make(),
            in: database
        )
        try requireScheduleSession(context, database: database, stale: ScheduleConversionError.reviewChanged)
        return review
    }

    func convertFutureTransaction(
        review: ScheduleConversionReview
    ) async throws -> ScheduleConversionReceipt {
        try Task.checkCancellation()
        let context = review.context
        let database = try store.requireDatabase(for: context.budgetID)
        try requireScheduleSession(context, database: database, stale: ScheduleConversionError.reviewChanged)
        #if DEBUG
        await store.testSeams?.scheduleMutationBeforeCommitHook?()
        #endif
        try Task.checkCancellation()
        try requireScheduleSession(context, database: database, stale: ScheduleConversionError.reviewChanged)

        let commit: LocalCommitResult<ScheduleConversionWriteReceipt>
        do {
            commit = try await ScheduleConversionSQL.convertFutureTransaction(review: review, in: database)
        } catch LocalFirstError.budgetNotOpened {
            throw ScheduleConversionError.reviewChanged
        } catch ScheduleMutationCommandError.identityConflict {
            throw ScheduleConversionError.identityConflict
        }
        #if DEBUG
        await store.testSeams?.scheduleMutationAfterCommitHook?()
        #endif
        return await finishScheduleConversion(commit, database: database, context: context)
    }

    private func finishScheduleConversion(
        _ commit: LocalCommitResult<ScheduleConversionWriteReceipt>,
        database: BudgetDatabase,
        context: ScheduleMutationSessionContext
    ) async -> ScheduleConversionReceipt {
        let committed = commit.outcome
        let tail = await store.finishDurableCommit(
            database: database,
            budgetID: context.budgetID,
            change: commit.change,
            requireSession: { [self] in try requireScheduleSession(context, database: database, stale: ScheduleConversionError.reviewChanged) },
            reload: { [self] in
                try await store.cacheCoherence.apply(
                    commit.change.adding(accountIDs: [committed.sourceAccountID]),
                    database: database,
                    budgetID: context.budgetID
                )
                try requireScheduleSession(context, database: database, stale: ScheduleConversionError.reviewChanged)
                #if DEBUG
                try await store.testSeams?.scheduleMutationBeforeRefreshHook?()
                #endif
                try requireScheduleSession(context, database: database, stale: ScheduleConversionError.reviewChanged)
                try await refreshSchedulesAfterWrite(
                    budgetID: context.budgetID,
                    asOf: ActualDateOnly.today()
                )
            }
        )
        let refreshPending = tail.refreshPending
        return ScheduleConversionReceipt(
            scheduleID: committed.scheduleID,
            sourceTransactionIDs: committed.sourceTransactionIDs,
            appliedMessageCount: committed.appliedMessageCount,
            refreshPending: refreshPending
        )
    }

    /// Called after a remote pull, and from its failure path (not for
    /// cancellation or a changed session). A failed sync passes
    /// `syncSucceeded: false`: schedules still advance but nothing is posted
    /// (Actual's `advanceSchedulesService(false)`). Does not pull, and does not
    /// throw to that caller. Demo reloads must not call this.
    func advanceSchedulesAfterSync(
        budgetID: String,
        database: BudgetDatabase,
        generation: Int,
        syncSucceeded: Bool = true
    ) async {
        guard store.ownsSyncSession(database: database, budgetID: budgetID, generation: generation) else {
            return
        }
        guard !Task.isCancelled, let cache = store.session?.schedules else { return }
        let today = ActualDateOnly.today()
        let previous: [ScheduleAutoPostRefusal]
        let result: ScheduleAdvancementResult
        do {
            (previous, result) = try await Self.advanceWithPreviousRefusals(
                budgetID: budgetID, today: today, postingAllowed: syncSucceeded,
                in: database
            )
        } catch {
            if let interruption = error as? ScheduleAdvancementInterruption {
                store.cacheCoherence.recordPending(
                    interruption.change, database: database, budgetID: budgetID, generation: generation
                )
            }
            await refreshInterruptedScheduleAdvancement(
                database: database,
                budgetID: budgetID,
                generation: generation
            )
            return
        }
        guard store.ownsSyncSession(database: database, budgetID: budgetID, generation: generation) else {
            return
        }
        if result.refusalsReplaced {
            // A pending refresh may still hold the old refusal set while apply waits for its gate.
            cache.reads.begin()
            cache.refusals = result.refusals
        }
        // Committed posts only: a run that posted nothing leaves the earlier notice.
        if !result.receipts.isEmpty {
            cache.hasSkippedRuleNotice = result.hasSkippedRulePost
        }
        await publishScheduleAdvancement(
            result,
            refusalsChanged: result.refusalsReplaced && Set(previous) != Set(result.refusals),
            database: database,
            budgetID: budgetID,
            generation: generation,
            today: today
        )
    }

    /// Read and replace in one database actor turn. The cache may still be unread
    /// or may have dropped refusals for occurrences that are no longer due.
    private static func advanceWithPreviousRefusals(
        budgetID: String, today: String, postingAllowed: Bool, in database: isolated BudgetDatabase
    ) throws -> ([ScheduleAutoPostRefusal], ScheduleAdvancementResult) {
        let previous = try SchedulePostingSQL.scheduleAutoPostRefusals(in: database)
        let result = try SchedulePostingSQL.advanceSchedules(
            budgetID: budgetID, today: today, postingAllowed: postingAllowed, in: database
        )
        return (previous, result)
    }

    private func publishScheduleAdvancement(
        _ result: ScheduleAdvancementResult,
        refusalsChanged: Bool,
        database: BudgetDatabase,
        budgetID: String,
        generation: Int,
        today: String
    ) async {
        let hasSyncChanges = !result.receipts.isEmpty || result.scheduleMutated
        guard hasSyncChanges || refusalsChanged else { return }
        guard store.ownsSyncSession(database: database, budgetID: budgetID, generation: generation) else {
            return
        }
        do {
            // `apply` keeps the change when the run was cancelled after a commit.
            try await store.cacheCoherence.apply(
                result.change.adding(accountIDs: result.receipts.flatMap(\.affectedAccountIDs)),
                database: database,
                budgetID: budgetID
            )
            try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
            try await refreshSchedulesAfterWrite(budgetID: budgetID, asOf: today)
            try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
            if hasSyncChanges {
                await store.schedulePendingLocalMessageFlush(database: database, budgetID: budgetID)
            }
        } catch {
            await refreshInterruptedScheduleAdvancement(
                database: database,
                budgetID: budgetID,
                generation: generation,
                hasSyncChanges: hasSyncChanges
            )
        }
    }

    private func refreshInterruptedScheduleAdvancement(
        database: BudgetDatabase,
        budgetID: String,
        generation: Int,
        hasSyncChanges: Bool = true
    ) async {
        guard store.ownsSyncSession(database: database, budgetID: budgetID, generation: generation) else {
            return
        }
        invalidateScheduleCache(budgetID: budgetID)
        guard hasSyncChanges else { return }
        store.transactions.invalidateTransactionFeedCaches(budgetID: budgetID)
        await store.schedulePendingLocalMessageFlush(database: database, budgetID: budgetID)
    }

}

extension ScheduleWorkflows:
    ScheduleRepositoryProtocol,
    ScheduleMutationRepositoryProtocol,
    SchedulePostingRepositoryProtocol,
    TransactionScheduleConversionRepositoryProtocol { }

extension ScheduleWorkflows: BudgetCacheOwner {
    func invalidateCaches(_ caches: Set<BudgetCache>, in opening: BudgetSession) {
        invalidateScheduleCache(budgetID: opening.budgetID)
    }

    /// Schedules are read for a day, so a stale list is dropped, not re-read.
    func refreshCaches(
        _ caches: Set<BudgetCache>,
        after change: BudgetDataChange,
        database: BudgetDatabase,
        budgetID: String
    ) async throws {
        invalidateScheduleCache(budgetID: budgetID)
    }
}
