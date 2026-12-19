import Foundation

/// Whether the server confirmed this flush's upload, shared with failover retries.
private actor UploadConfirmation {
    private(set) var isConfirmed = false
    func markConfirmed() { isConfirmed = true }
}

extension LocalFirstActualStore {
    enum PendingLocalMessageFlushOutcome {
        case succeeded, failed, cancelled
    }

    func requireSyncSession(database: BudgetDatabase, budgetID: String, generation: Int) throws {
        try Task.checkCancellation()
        guard ownsSyncSession(database: database, budgetID: budgetID, generation: generation) else {
            throw CancellationError()
        }
    }

    /// Whether `database` is still the open budget `budgetID` and, given a
    /// generation, the same session. `requireSyncSession` also checks
    /// cancellation and throws; a caller that needs neither uses this.
    func ownsSyncSession(database: BudgetDatabase, budgetID: String, generation: Int? = nil) -> Bool {
        (generation.map { $0 == budgetSessionGeneration } ?? true)
            && self.database === database && openedBudgetID == budgetID
    }

    /// `openBudget` replaces the direct open so the app can run it as a
    /// session transition; it returns whether a local baseline existed.
    func syncAndFindNewTransactions(
        budget: ActualBudget,
        serverURLString: String,
        openBudget: (@MainActor (ActualBudget) async throws -> Bool)? = nil
    ) async throws -> [BackgroundAccountRefreshResult] {
        if isDemoBudgetActive {
            // Demo mode never contacts a server and has no remote baseline to
            // diff against.
            return []
        }
        let hasLocalBaseline = if let openBudget {
            try await openBudget(budget)
        } else {
            try await openBudgetForBackgroundDiffIfNeeded(budget, serverURLString: serverURLString)
        }
        guard hasLocalBaseline else {
            return []
        }

        let budgetID = budget.syncID
        let refreshedDatabase = try requireDatabase(for: budgetID)
        let generation = budgetSessionGeneration
        // Every apply during this run counts toward its alert, including
        // a scheduled flush that lands before or while this run's own pull.
        guard let lane = syncLane else { throw CancellationError() }
        let runToken = lane.beginBackgroundRun()
        defer { _ = lane.endBackgroundRun(runToken) }
        do {
            // A cold cached open has no server yet. Bind it for the following bank step.
            try await refresh(budgetID: budgetID, serverURLString: serverURLString)
        } catch {
            // A pull that applied transactions and then failed still reports
            // them; the error travels with them.
            let insertedByAccount = lane.endBackgroundRun(runToken)
            guard !error.isCancellation, !insertedByAccount.isEmpty else { throw error }
            throw BackgroundRefreshPartialFailure(
                underlying: error,
                results: try await backgroundRefreshResults(
                    insertedByAccount: insertedByAccount,
                    database: refreshedDatabase,
                    budgetID: budgetID,
                    generation: generation
                )
            )
        }
        return try await backgroundRefreshResults(
            insertedByAccount: lane.endBackgroundRun(runToken),
            database: refreshedDatabase,
            budgetID: budgetID,
            generation: generation
        )
    }

    private func backgroundRefreshResults(
        insertedByAccount: [String: [String]],
        database refreshedDatabase: BudgetDatabase,
        budgetID: String,
        generation: Int
    ) async throws -> [BackgroundAccountRefreshResult] {
        try requireSyncSession(database: refreshedDatabase, budgetID: budgetID, generation: generation)
        let accountDisplays: [AccountDisplay]
        if let cachedDisplays = self.accounts.cachedAccountDisplays {
            accountDisplays = cachedDisplays
        } else {
            accountDisplays = try await AccountSQL.fetchAccountDisplays(in: refreshedDatabase)
        }
        try requireSyncSession(database: refreshedDatabase, budgetID: budgetID, generation: generation)
        let accounts = accountDisplays.map(\.account).filter { !$0.closed }

        return accounts.compactMap { account in
            let newIDs = insertedByAccount[account.id] ?? []
            guard !newIDs.isEmpty else {
                return nil
            }
            return BackgroundAccountRefreshResult(account: account, newTransactionIDs: newIDs)
        }
    }

    func pendingLocalSyncMessageCount(budgetID: String) async throws -> Int {
        let database = try requireDatabase(for: budgetID)
        let generation = budgetSessionGeneration
        let count = try await database.pendingLocalSyncMessageCount()
        guard ownsSyncSession(database: database, budgetID: budgetID, generation: generation) else {
            throw CancellationError()
        }
        return count
    }

    func schedulePendingLocalMessageFlush(database: BudgetDatabase, budgetID: String) async {
        let generation = budgetSessionGeneration
        guard let lane = syncLane, ownsSyncSession(database: database, budgetID: budgetID, generation: generation) else { return }
        let pendingCount = (try? await database.pendingLocalSyncMessageCount()) ?? 0
        guard ownsSyncSession(database: database, budgetID: budgetID, generation: generation) else { return }
        if isDemoBudgetActive {
            // Demo mode keeps writes entirely local. CRDT application already
            // happened; drain the just-enqueued outbox rows so the pending count
            // stays at zero and no server round-trip is ever attempted.
            let drainedCount = (try? await database.drainAllPendingLocalSyncMessages()) ?? 0
            guard ownsSyncSession(database: database, budgetID: budgetID, generation: generation) else { return }
            await recordSyncStatus(budgetID: budgetID, uploadedCount: nil, appliedCount: nil, error: nil)
            guard ownsSyncSession(database: database, budgetID: budgetID, generation: generation) else { return }
            recordSyncDebugEvent(
                outcome: .queued,
                pendingBefore: pendingCount,
                pendingAfter: 0,
                message: drainedCount == 1
                    ? "Demo mode: 1 local change kept on device"
                    : "Demo mode: \(drainedCount) local changes kept on device"
            )
            return
        }
        await recordSyncStatus(budgetID: budgetID, uploadedCount: nil, appliedCount: nil, error: nil)
        guard ownsSyncSession(database: database, budgetID: budgetID, generation: generation) else { return }
        recordSyncDebugEvent(
            outcome: .queued,
            pendingBefore: pendingCount,
            pendingAfter: pendingCount,
            message: "Queued \(CountedNoun.text(pendingCount, "local change"))"
        )
        guard let serverURLString = openedServerURLString, !serverURLString.isEmpty else {
            return
        }
        if lane.scheduledFlushTask != nil || lane.isFlushing {
            lane.flushRequestedAgain = true
            return
        }

        lane.scheduledFlushTask = Task { [weak self] in
            await self?.runScheduledPendingLocalMessageFlush(
                lane: lane,
                database: database,
                budgetID: budgetID,
                serverURLString: serverURLString
            )
        }
    }

    func runScheduledPendingLocalMessageFlush(
        lane: ServerSyncLane,
        database: BudgetDatabase,
        budgetID: String,
        serverURLString: String
    ) async {
        guard lane === syncLane else { return }
        let generation = budgetSessionGeneration
        repeat {
            for delay in pendingLocalMessageFlushRetryDelays {
                guard !Task.isCancelled,
                      ownsSyncSession(database: database, budgetID: budgetID, generation: generation),
                      openedServerURLString == serverURLString else {
                    break
                }
                if delay != .zero {
                    do {
                        try await Task.sleep(for: delay)
                    } catch {
                        break
                    }
                }
                guard lane === syncLane, openedServerURLString == serverURLString else { break }
                if await flushPendingLocalMessagesIfPossible(
                    database: database,
                    budgetID: budgetID,
                    serverURLString: serverURLString
                ) != .failed {
                    break
                }
            }
            // A write that committed while this task was past the serialized
            // loop (in its reload/status tail) only set the flag, because the
            // task was still non-nil. Take another pass instead of clearing the
            // task, or that write waits for the next trigger.
        } while takeFlushRequestedDuringTail(
            lane: lane,
            database: database,
            budgetID: budgetID,
            generation: generation,
            serverURLString: serverURLString
        )
        if ownsSyncSession(database: database, budgetID: budgetID, generation: generation) {
            lane.scheduledFlushTask = nil
        }
    }

    /// Consumes the lane's `flushRequestedAgain` for a new scheduled pass.
    /// Clearing the flag on every call keeps a stale request from looping when
    /// the session, server or task no longer permits another pass.
    private func takeFlushRequestedDuringTail(
        lane: ServerSyncLane,
        database: BudgetDatabase,
        budgetID: String,
        generation: Int,
        serverURLString: String
    ) -> Bool {
        guard lane.takeFlushRequestedAgain() else { return false }
        return !Task.isCancelled
            && !isDemoBudgetActive
            && ownsSyncSession(database: database, budgetID: budgetID, generation: generation)
            && openedServerURLString == serverURLString
    }

    /// One flush attempt holds one background-execution assertion, released on
    /// completion, cancellation or expiration. Expiration cancels the attempt.
    /// Callers' backoff sleeps happen outside this method, so none is held then.
    func flushPendingLocalMessagesIfPossible(
        database: BudgetDatabase,
        budgetID: String,
        serverURLString: String
    ) async -> PendingLocalMessageFlushOutcome {
        let generation = budgetSessionGeneration
        guard ownsSyncSession(database: database, budgetID: budgetID, generation: generation) else { return .cancelled }
        let attempt = Task {
            await self.performFlushAttempt(
                generation: generation,
                database: database,
                budgetID: budgetID,
                serverURLString: serverURLString
            )
        }
        let assertion = backgroundExecution.begin(name: "Actualist outbox flush") { attempt.cancel() }
        defer { assertion.end() }
        return await withTaskCancellationHandler {
            await attempt.value
        } onCancel: {
            attempt.cancel()
        }
    }

    private func performFlushAttempt(
        generation: Int,
        database: BudgetDatabase,
        budgetID: String,
        serverURLString: String
    ) async -> PendingLocalMessageFlushOutcome {
        var ticket: Int?
        do {
            try requireSyncSession(database: database, budgetID: budgetID, generation: generation)
            let result = try await flushPendingLocalMessagesSerialized(
                database: database,
                budgetID: budgetID,
                serverURLString: serverURLString,
                onTicket: { ticket = $0 }
            )
            try requireSyncSession(database: database, budgetID: budgetID, generation: generation)
            // The flush left what it applied pending.
            try await cacheCoherence.apply(.none, database: database, budgetID: budgetID)
            try requireSyncSession(database: database, budgetID: budgetID, generation: generation)
            if result.pushedMessageCount > 0 || result.appliedRemoteMessageCount > 0 {
                await recordSyncStatus(
                    budgetID: budgetID,
                    uploadedCount: result.pushedMessageCount,
                    appliedCount: result.appliedRemoteMessageCount,
                    error: nil,
                    endpoint: result.endpoint,
                    ticket: ticket
                )
            }
            return ownsSyncSession(database: database, budgetID: budgetID, generation: generation) ? .succeeded : .cancelled
        } catch {
            guard !error.isCancellation,
                  ownsSyncSession(database: database, budgetID: budgetID, generation: generation) else {
                return .cancelled
            }
            await recordSyncStatus(
                budgetID: budgetID,
                uploadedCount: nil,
                appliedCount: nil,
                error: error,
                ticket: ticket
            )
            return ownsSyncSession(database: database, budgetID: budgetID, generation: generation) ? .failed : .cancelled
        }
    }

    /// Runs the flush as one lane operation. `onTicket` receives the run's
    /// status ticket so the caller's status update is ordered against later ones.
    /// What the flush applied stays pending; the caller refreshes the caches.
    func flushPendingLocalMessagesSerialized(
        database: BudgetDatabase,
        budgetID: String,
        serverURLString: String,
        token: String? = nil,
        onTicket: (Int) -> Void = { _ in }
    ) async throws -> LocalFirstSyncResult {
        let generation = budgetSessionGeneration
        try requireSyncSession(database: database, budgetID: budgetID, generation: generation)
        guard let lane = syncLane else { throw CancellationError() }
        return try await lane.run(.flush) { ticket in
            onTicket(ticket)
            var totalResult = LocalFirstSyncResult.empty
            repeat {
                try requireSyncSession(database: database, budgetID: budgetID, generation: generation)
                lane.flushRequestedAgain = false
                let result = try await flushPendingLocalMessages(
                    database: database,
                    budgetID: budgetID,
                    serverURLString: serverURLString,
                    token: token
                )
                try requireSyncSession(database: database, budgetID: budgetID, generation: generation)
                totalResult = totalResult.merging(result)
            } while lane.flushRequestedAgain
            return totalResult
        }
    }

    /// `token` is the sync token the calling operation already read; nil reads it
    /// here once pending messages exist.
    func flushPendingLocalMessages(
        database: BudgetDatabase,
        budgetID: String,
        serverURLString: String,
        token knownToken: String? = nil
    ) async throws -> LocalFirstSyncResult {
        let generation = budgetSessionGeneration
        try requireSyncSession(database: database, budgetID: budgetID, generation: generation)
        guard let sync = session?.sync else { throw CancellationError() }
        let pending = try await database.pendingLocalSyncMessages()
        try requireSyncSession(database: database, budgetID: budgetID, generation: generation)
        guard !pending.isEmpty else {
            return .empty
        }
        let resolvedToken = try knownToken ?? keychain.readActualSyncToken()
        guard let token = resolvedToken else {
            throw LocalFirstError.missingSyncToken
        }
        sync.status.lastSyncAttemptAt = Date()
        let confirmation = UploadConfirmation()
        let lane = sync.lane
        // Each apply's change and new transactions are kept as it lands.
        let partialApply = PartialSyncApplyRecorder { [self] applied in
            cacheCoherence.recordPending(applied.change, database: database, budgetID: budgetID, generation: generation)
            lane.noteInserted(applied.insertedTransactionIDsByAccount)
        }
        var usedEndpoint = lastSyncEndpoint
        do {
            var result = try await withSyncFailover(
                serverURLString: serverURLString,
                onEndpoint: { usedEndpoint = $0 }
            ) { client in
                let sessionIsCurrent: @Sendable () async -> Bool = { [self] in
                    await ownsSyncSession(database: database, budgetID: budgetID, generation: generation)
                }
                // A failover retry after confirmation only pulls; it must not re-push.
                if await confirmation.isConfirmed {
                    let pull = try await self.syncClient.pullAndApply(
                        database: database,
                        client: client,
                        token: token,
                        sessionIsCurrent: sessionIsCurrent,
                        appliedRecorder: partialApply
                    )
                    return LocalFirstSyncResult(pushedMessageCount: pending.count, applied: pull)
                }
                return try await self.syncClient.pushAndPull(
                    database: database,
                    client: client,
                    token: token,
                    messages: pending.map(\.message),
                    since: pending.map(\.baseTimestamp).min(),
                    sessionIsCurrent: sessionIsCurrent,
                    onUploadConfirmed: { [self] in
                        // Delete the confirmed rows only while this session still owns the database.
                        try await requireSyncSession(
                            database: database, budgetID: budgetID, generation: generation
                        )
                        try await database.deletePendingLocalSyncMessages(pending)
                        await confirmation.markConfirmed()
                    },
                    appliedRecorder: partialApply
                )
            }
            try requireSyncSession(database: database, budgetID: budgetID, generation: generation)
            result.endpoint = usedEndpoint
            recordQuarantinedSyncValues(result.quarantinedTimestamps, endpoint: usedEndpoint)
            try requireSyncSession(database: database, budgetID: budgetID, generation: generation)
            let remainingCount = (try? await database.pendingLocalSyncMessageCount()) ?? 0
            try requireSyncSession(database: database, budgetID: budgetID, generation: generation)
            // One run uploads at most one batch (`pendingLocalSyncMessages(limit:)`).
            // Confirmed rows are deleted above, so any that remain are a later batch.
            if remainingCount > 0 {
                lane.flushRequestedAgain = true
            }
            recordSyncDebugEvent(
                outcome: .succeeded,
                pendingBefore: pending.count,
                uploadedCount: result.pushedMessageCount,
                downloadedCount: result.appliedRemoteMessageCount,
                pendingAfter: remainingCount,
                message: "Server confirmed \(CountedNoun.text(result.pushedMessageCount, "uploaded sync message"))",
                endpoint: usedEndpoint
            )
            return result
        } catch {
            guard !error.isCancellation else { throw error }
            try requireSyncSession(database: database, budgetID: budgetID, generation: generation)
            let resolvedError = await resolvedSyncFailure(
                error,
                serverURLString: serverURLString,
                token: token
            )
            try requireSyncSession(database: database, budgetID: budgetID, generation: generation)
            // Shows what this round, or an earlier one, applied before it failed.
            try? await cacheCoherence.apply(.none, database: database, budgetID: budgetID)
            // Confirmed rows were already deleted; this failure is a pull failure.
            if await !confirmation.isConfirmed {
                try requireSyncSession(database: database, budgetID: budgetID, generation: generation)
                try? await database.markPendingLocalSyncMessagesFailed(pending, error: resolvedError)
            }
            try requireSyncSession(database: database, budgetID: budgetID, generation: generation)
            let remainingCount = (try? await database.pendingLocalSyncMessageCount()) ?? pending.count
            try requireSyncSession(database: database, budgetID: budgetID, generation: generation)
            recordSyncDebugEvent(
                outcome: .failed,
                pendingBefore: pending.count,
                pendingAfter: remainingCount,
                message: SafeSyncDiagnostic.description(for: resolvedError),
                endpoint: usedEndpoint
            )
            throw resolvedError
        }
    }

    /// Flushes, pulls and refreshes the caches the sync changed. A sync the
    /// user asked for, or one that opens a budget, passes `reloadsEverything`
    /// so every loaded cache is re-read even when the server had nothing new.
    @discardableResult
    func pullAndReload(
        budgetID: String,
        serverURLString: String,
        reloadsEverything: Bool = false,
        performsScheduleAdvancement: Bool = true
    ) async throws -> LocalFirstSyncResult {
        guard let opening = session, opening.budgetID == budgetID else { throw LocalFirstError.budgetNotOpened }
        let database = opening.database
        let generation = opening.generation
        let sync = opening.sync
        if opening.isDemo {
            // Local-only: never touch transports. Reload caches from the local
            // database so a manual refresh still re-reads the local data.
            try await cacheCoherence.apply(.wholeBudget, database: database, budgetID: budgetID)
            try requireSyncSession(database: database, budgetID: budgetID, generation: generation)
            await recordSyncStatus(
                budgetID: budgetID,
                uploadedCount: 0,
                appliedCount: 0,
                error: nil
            )
            try requireSyncSession(database: database, budgetID: budgetID, generation: generation)
            return .empty
        }
        let token = try keychain.readActualSyncToken()
        guard let token else {
            throw LocalFirstError.missingSyncToken
        }
        sync.status.lastSyncAttemptAt = Date()
        var pullTicket: Int?
        var pullEndpoint: LocalFirstSyncDebugEvent.Endpoint?
        let lane = sync.lane
        // Each apply's change and new transactions are kept as it lands.
        let partialApply = PartialSyncApplyRecorder { [self] applied in
            cacheCoherence.recordPending(applied.change, database: database, budgetID: budgetID, generation: generation)
            lane.noteInserted(applied.insertedTransactionIDsByAccount)
        }
        do {
            let flushedResult = try await flushPendingLocalMessagesSerialized(
                database: database,
                budgetID: budgetID,
                serverURLString: serverURLString,
                token: token,
                onTicket: { pullTicket = $0 }
            )
            try requireSyncSession(database: database, budgetID: budgetID, generation: generation)
            let pullResult = try await lane.run(.pull) { ticket in
                try requireSyncSession(database: database, budgetID: budgetID, generation: generation)
                pullTicket = ticket
                var attemptEndpoint = lastSyncEndpoint
                defer { pullEndpoint = attemptEndpoint }
                let pulled = try await withSyncFailover(
                    serverURLString: serverURLString,
                    onEndpoint: { attemptEndpoint = $0 }
                ) { client in
                    try await self.syncClient.pullAndApply(
                        database: database,
                        client: client,
                        token: token,
                        sessionIsCurrent: { [self] in
                            await ownsSyncSession(
                                database: database, budgetID: budgetID, generation: generation
                            )
                        },
                        appliedRecorder: partialApply
                    )
                }
                try requireSyncSession(database: database, budgetID: budgetID, generation: generation)
                return pulled
            }
            try requireSyncSession(database: database, budgetID: budgetID, generation: generation)
            recordQuarantinedSyncValues(pullResult.quarantinedTimestamps, endpoint: pullEndpoint)
            #if DEBUG
            print("[Actualist LocalFirst] Applied \(pullResult.appliedMessageCount) remote sync messages")
            #endif

            var result = flushedResult.merging(LocalFirstSyncResult(pushedMessageCount: 0, applied: pullResult))
            result.endpoint = pullEndpoint
            // The flush and the pull left what they applied pending.
            try await cacheCoherence.apply(
                reloadsEverything ? .wholeBudget : .none, database: database, budgetID: budgetID
            )
            try requireSyncSession(database: database, budgetID: budgetID, generation: generation)
            await recordSyncStatus(
                budgetID: budgetID,
                uploadedCount: result.pushedMessageCount,
                appliedCount: result.appliedRemoteMessageCount,
                error: nil,
                endpoint: pullEndpoint,
                ticket: pullTicket
            )
            try requireSyncSession(database: database, budgetID: budgetID, generation: generation)
            await savedFilters.repairPayeeFieldsAfterSync(budgetID: budgetID, database: database, generation: generation)
            // Demo returns above. A failed pull throws above. Manual posting
            // passes false so this pull does not post the occurrence it is
            // about to write, and so advancement cannot re-enter this pull.
            if performsScheduleAdvancement {
                await schedules.advanceSchedulesAfterSync(
                    budgetID: budgetID,
                    database: database,
                    generation: generation
                )
            }
            try requireSyncSession(database: database, budgetID: budgetID, generation: generation)
            return result
        } catch {
            try requireSyncSession(database: database, budgetID: budgetID, generation: generation)
            let resolvedError = await resolvedSyncFailure(
                error,
                serverURLString: serverURLString,
                token: token
            )
            try requireSyncSession(database: database, budgetID: budgetID, generation: generation)
            // Shows what the pull, or the flush before it, applied before it failed.
            try? await cacheCoherence.apply(.none, database: database, budgetID: budgetID)
            try requireSyncSession(database: database, budgetID: budgetID, generation: generation)
            await recordSyncStatus(
                budgetID: budgetID,
                uploadedCount: nil,
                appliedCount: nil,
                error: resolvedError,
                endpoint: pullEndpoint,
                ticket: pullTicket
            )
            try requireSyncSession(database: database, budgetID: budgetID, generation: generation)
            // Actual also advances paid schedules on a sync error or
            // unauthorized event, and only skips posting. The original error
            // is rethrown unchanged.
            if performsScheduleAdvancement, !resolvedError.isCancellation {
                await schedules.advanceSchedulesAfterSync(
                    budgetID: budgetID, database: database, generation: generation, syncSucceeded: false
                )
            }
            throw resolvedError
        }
    }

    /// Maps a raw sync failure onto the typed condition the UI needs. When the
    /// server refuses a sync because this budget's encryption identity changed,
    /// returns `LocalFirstError.budgetEncryptionChanged`; every other failure —
    /// including an unrelated HTTP 400, a plain server-side sync reset, or a
    /// transport error — is returned unchanged.
    ///
    /// Actual reports a key or group mismatch as a bare token in the 400 body.
    /// `file-has-new-key` is unambiguous: the `keyID` Actualist sent is not the
    /// file's registered key. `file-has-reset` only says the sync group changed,
    /// which Actual also does for a non-encryption reset, so it is confirmed
    /// against the live remote file metadata before being treated as an
    /// encryption change.
    private func resolvedSyncFailure(_ error: Error, serverURLString: String, token: String) async -> Error {
        guard case .syncRejected(_, let reason)? = error as? ActualAPIError else {
            return error
        }
        switch reason {
        case .fileHasNewKey:
            return LocalFirstError.budgetEncryptionChanged
        case .fileHasReset:
            let remoteIdentityDiffers = await remoteEncryptionIdentityDiffers(
                serverURLString: serverURLString,
                token: token
            )
            return remoteIdentityDiffers ? LocalFirstError.budgetEncryptionChanged : error
        case .clockDrift:
            // The server judged a change from this device to be in the future: the
            // same clock problem as a remote change dated in the future.
            return LocalFirstError.clockDrift
        case .fileOldVersion, .fileNeedsUpload, .fileKeyMismatch, .invalidTimestamp:
            return error
        }
    }

    /// `true` only when the live remote file metadata reports a different
    /// encryption key ID than the currently opened budget. An unknown file ID or
    /// failed lookup is treated as "no evidence of change" so the original
    /// server error is preserved.
    private func remoteEncryptionIdentityDiffers(serverURLString: String, token: String) async -> Bool {
        guard let opening = session, let fileID = await syncClient.configuration?.fileID,
              session === opening else {
            return false
        }
        let remote: ActualSyncRemoteFile?
        do {
            remote = try await withConnectionFailover(serverURLString: serverURLString) { client in
                try await client.userFileInfo(fileID: fileID, token: token)
            }
        } catch {
            return false
        }
        guard session === opening, let remote else { return false }
        return remote.syncEncryptionKeyID != opening.encryptionContext?.keyID
    }

    /// Accept the lane ticket and merge once before persisting. A stale
    /// result must not reach either the status or the checkpoint.
    func recordSyncStatus(
        budgetID: String,
        uploadedCount: Int?,
        appliedCount: Int?,
        error: Error?,
        endpoint: LocalFirstSyncDebugEvent.Endpoint? = nil,
        ticket: Int? = nil
    ) async {
        guard let opening = session, opening.budgetID == budgetID else { return }
        let sync = opening.sync
        let sequence = sync.beginPendingCountRead()
        let usedFallback = (endpoint ?? lastSyncEndpoint) == .fallback
        let pendingCount = try? await opening.database.pendingLocalSyncMessageCount()
        guard session === opening else { return }
        if let ticket, !sync.lane.acceptsStatus(ticket: ticket) { return }
        var update = LocalFirstSyncStatusUpdate(
            fileID: budgetID,
            groupID: opening.groupID,
            encryptionKeyID: opening.encryptionContext?.keyID,
            pendingLocalMessageCount: sync.acceptedPendingCount(pendingCount, sequence: sequence)
        )
        if let appliedCount, let uploadedCount {
            update.success = .init(
                lastSyncedAt: Date(), appliedCount: appliedCount,
                uploadedCount: uploadedCount, usedFallback: usedFallback
            )
        } else if let error, !error.isCancellation {
            update.errorDescription = SafeSyncDiagnostic.description(for: error)
            update.syncBlock = BudgetSyncBlock(error)
        }
        let merged = sync.status.merging(update)
        sync.status = merged
        guard let success = update.success else { return }
        await sync.queueCheckpointSave {
            #if DEBUG
            await self.testSeams?.checkpointSaveHook?()
            #endif
            do {
                try await opening.database.saveLocalSyncCheckpoint(.init(
                    lastSyncedAt: success.lastSyncedAt,
                    lastAppliedMessageCount: merged.lastAppliedMessageCount,
                    lastUploadedMessageCount: merged.lastUploadedMessageCount
                ))
            } catch {
                #if DEBUG
                if self.session === opening {
                    print("[Actualist LocalFirst] Could not persist the last sync checkpoint")
                }
                #endif
            }
        }.value
    }

    func recordSyncDebugEvent(
        outcome: LocalFirstSyncDebugEvent.Outcome,
        pendingBefore: Int,
        uploadedCount: Int = 0,
        downloadedCount: Int = 0,
        pendingAfter: Int,
        message: String,
        endpoint: LocalFirstSyncDebugEvent.Endpoint? = nil
    ) {
        syncDebugRecorder(
            LocalFirstSyncDebugEvent(
                id: UUID(),
                date: Date(),
                outcome: outcome,
                pendingBefore: pendingBefore,
                uploadedCount: uploadedCount,
                downloadedCount: downloadedCount,
                pendingAfter: pendingAfter,
                message: message,
                endpoint: endpoint
            )
        )
    }

    func retryPendingLocalMessageFlush() async {
        guard let opening = session, !opening.isDemo,
              let serverURLString = openedServerURLString,
              !serverURLString.isEmpty else { return }
        let pendingCount = (try? await opening.database.pendingLocalSyncMessageCount()) ?? 0
        guard pendingCount > 0, session === opening, !Task.isCancelled,
              openedServerURLString == serverURLString else { return }
        _ = await flushPendingLocalMessagesIfPossible(
            database: opening.database,
            budgetID: opening.budgetID,
            serverURLString: serverURLString
        )
    }

}
