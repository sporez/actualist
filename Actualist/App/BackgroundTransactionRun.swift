import Foundation

/// One wake shares an absolute deadline across the pull and bank apply,
/// reserving time for delivery and diagnostics.
@MainActor
struct BackgroundTransactionRun {
    let runner: any BackgroundTransactionRefreshing
    let debugRecorder: BackgroundRefreshDebugRecorder
    let notifications: NewTransactionNotificationCoordinator
    let persistPendingProjection: @MainActor ([String: [String]], String) -> Void
    let updateApplicationBadge: @MainActor (AppSettings) -> Int
    let bankSyncApplier: (any BackgroundBankSyncApplying)?
    let bankSyncTimeoutSleep: @Sendable (Duration) async throws -> Void
    /// Leaves time after network/database work to persist diagnostics, update
    /// badges, post notifications, and report BGTask completion before iOS
    /// reaches its expiration deadline.
    let completionTimeReserve: Duration
    let pendingTransactionStore: (any BackgroundPendingTransactionPersisting)?
    let notificationPoster: (@MainActor (String, String, Int) async throws -> Void)?

    /// Runs one background transaction refresh, recording a debug run, syncing
    /// via the runner, recording pending new-transaction IDs, updating the
    /// badge, posting a notification when new transactions arrive, and
    /// recording the completion outcome. Returns a focused result so AppState
    /// can set `lastErrorMessage` for the caller.
    func execute(
        projectionGeneration: Int,
        timeLimit: Duration,
        isDemoMode: Bool,
        settings: AppSettings,
        selectedBudget: ActualBudget?,
        budgets: [ActualBudget],
        hasSyncCredentials: Bool,
        store: LocalFirstActualStore,
        openBudget: BackgroundBudgetOpener? = nil,
        liveEligibility: @escaping @MainActor () -> BackgroundTransactionWorkflow.LiveEligibility = { .enabled }
    ) async -> BackgroundTransactionWorkflow.RefreshResult {
        var openingGeneration = store.budgetSessionGeneration
        let refreshBudgetID = settings.selectedBudgetID
        if isDemoMode {
            // Demo mode is local-only and never schedules background refresh.
            return .init(outcome: .skipped, settings: settings, runID: nil, openingGeneration: openingGeneration,
                budgetID: refreshBudgetID, pendingProjectionGeneration: projectionGeneration)
        }

        // Mutate a local copy so debug-run/pending/badge state can be persisted
        // mid-flow (a wake is recorded before the sync so it survives a crash)
        // without passing an actor-isolated property inout across an await. The
        // composer writes the final value back to the authoritative settings.
        var local = settings

        let debugRunID = debugRecorder.beginRun(in: &local)
        var details = BackgroundRefreshDiagnosticDetails(alertsEnabled: local.backgroundTransactionRefreshEnabled)
        debugRecorder.updateDetails(details, for: debugRunID, in: &local)
        var syncStartedAt: Date?
        let notificationID = UUID().uuidString.lowercased()
        let clock = ContinuousClock()
        let totalDeadline = clock.now.advanced(by: max(.zero, timeLimit))
        let workDeadline = totalDeadline.advanced(by: .zero - completionTimeReserve)

        guard !Task.isCancelled else {
            details.refreshOutcome = .cancelled
            debugRecorder.updateDetails(details, for: debugRunID, in: &local)
            debugRecorder.completeRun(
                debugRunID,
                succeeded: false,
                message: "Cancelled before sync",
                in: &local
            )
            return .init(outcome: .cancelled, settings: local, runID: debugRunID, openingGeneration: openingGeneration,
                budgetID: refreshBudgetID, pendingProjectionGeneration: projectionGeneration)
        }

        do {
            // Server and bank work consume one absolute deadline. Every stage
            // receives only what remains; finalization has its own reserve.
            let runnerTimeLimit = try remainingDuration(until: workDeadline, clock: clock)
            syncStartedAt = Date()
            let outcome = try await runner.run(
                settings: local,
                selectedBudget: selectedBudget,
                budgets: budgets,
                hasSyncCredentials: hasSyncCredentials,
                store: store,
                openBudget: openBudget,
                timeLimit: runnerTimeLimit
            )
            if let syncStartedAt {
                details.serverSyncDurationMilliseconds = Self.elapsedMilliseconds(since: syncStartedAt)
            }
            if case .synced(let result) = outcome { openingGeneration = result.openingGeneration }
            try Task.checkCancellation()
            guard openingGeneration == store.budgetSessionGeneration else { throw CancellationError() }

            if case .synced(let result) = outcome {
                let requireOpening: @MainActor () throws -> Void = {
                    try Task.checkCancellation()
                    guard result.openingGeneration == store.budgetSessionGeneration,
                          liveEligibility().sessionIsCurrent else { throw CancellationError() }
                }
                try requireOpening()
                // After a successful pull, optionally run the
                // time-boxed server SimpleFIN download + auto-apply. A
                // failure or timeout appends to the run message and never
                // fails the parent refresh. Inserted transactions join the
                // sync's pending set so the existing notification pipeline
                // sees one combined pass.
                details.serverInsertedCount = result.newTransactionCount
                debugRecorder.updateDetails(details, for: debugRunID, in: &local)
                var runMessage = outcome.message
                let pendingStore = pendingTransactionStore ?? store.pendingTransactions
                let alertsRequested = local.backgroundTransactionRefreshEnabled
                if alertsRequested && liveEligibility().alertsEnabled {
                    _ = try remainingDuration(until: workDeadline, clock: clock)
                    try await pendingStore.registerRemotePendingNewTransactions(
                        result.pendingTransactions,
                        budgetID: result.budgetID,
                        notificationID: notificationID
                    )
                }
                try requireOpening()
                if result.failureDescription == nil && local.simplefinBackgroundSyncEnabled && liveEligibility().bankSyncEnabled {
                    details.bankOutcome = .running
                    debugRecorder.updateDetails(details, for: debugRunID, in: &local)
                    let bankStep = await runBackgroundBankSync(
                        budgetID: result.budgetID,
                        notificationID: alertsRequested && liveEligibility().alertsEnabled ? notificationID : nil,
                        remainingTime: try remainingDuration(until: workDeadline, clock: clock),
                        store: store, requireOpening: requireOpening
                    )
                    details.bankOutcome = bankStep.outcome
                    details.bankAccountCount = bankStep.accountCount
                    details.bankInsertedCount = bankStep.insertedCount
                    details.bankDurationMilliseconds = bankStep.durationMilliseconds
                    debugRecorder.updateDetails(details, for: debugRunID, in: &local)
                    if bankStep.outcome == .cancelled {
                        throw CancellationError()
                    }
                    try requireOpening()
                    runMessage += bankStep.messageSuffix
                } else {
                    details.bankOutcome = .skipped
                }

                // Notifications are consented only by the alerts toggle.
                // Bank-sync-only mode applies silently: no pending-ID
                // record, no badge, no notification.
                if alertsRequested && !liveEligibility().alertsEnabled {
                    // A bank apply may have committed after alerts were turned
                    // off. Suppress those durable rows before any delivery
                    // lookup while this opening is still current.
                    try? await pendingStore.suppressPendingNewTransactionDeliveries(
                        budgetID: result.budgetID
                    )
                } else if alertsRequested {
                    _ = try remainingDuration(until: totalDeadline, clock: clock)
                    local.pendingNewTransactionIDsByAccount = try await pendingStore
                        .reconcilePendingNewTransactionProjection(
                            budgetID: result.budgetID,
                            legacyStorage: local.pendingNewTransactionIDsByAccount
                        )
                    try requireOpening()
                    details.durablePendingIDCount = notifications.pendingIDs(
                        in: local.pendingNewTransactionIDsByAccount,
                        budgetID: result.budgetID
                    ).count
                    debugRecorder.updateDetails(details, for: debugRunID, in: &local)
                    if !liveEligibility().alertsEnabled {
                        try? await pendingStore.suppressPendingNewTransactionDeliveries(
                            budgetID: result.budgetID
                        )
                    } else {
                        persistPendingProjection(
                            local.pendingNewTransactionIDsByAccount,
                            result.budgetID
                        )
                        _ = try remainingDuration(until: totalDeadline, clock: clock)
                        try requireOpening()
                        let delivery = try await pendingStore.pendingNewTransactionDelivery(
                            budgetID: result.budgetID
                        )
                        try requireOpening()
                        if !liveEligibility().alertsEnabled {
                            try? await pendingStore.suppressPendingNewTransactionDeliveries(
                                budgetID: result.budgetID
                            )
                        } else if let delivery {
                            details.notificationCandidateCount = delivery.transactionIDs.count
                            _ = try remainingDuration(until: totalDeadline, clock: clock)
                            let badgeCount = updateApplicationBadge(local)
                            details.notificationOutcome = .attempted
                            debugRecorder.updateDetails(details, for: debugRunID, in: &local)
                            do {
                                try requireOpening()
                                if let notificationPoster {
                                    try await notificationPoster(
                                        result.budgetID,
                                        delivery.requestIdentifier,
                                        badgeCount
                                    )
                                } else {
                                    try await notifications.post(
                                        budgetID: result.budgetID,
                                        requestIdentifier: delivery.requestIdentifier,
                                        badgeCount: badgeCount
                                    )
                                }
                                // Once submission begins, a concurrent disable
                                // cannot retract it. Only the originating opening
                                // can acknowledge it. A retry uses the same ID.
                                try requireOpening()
                                try await pendingStore.acknowledgePendingNewTransactionDelivery(
                                    delivery,
                                    budgetID: result.budgetID
                                )
                                details.notificationOutcome = .accepted
                            } catch where error.isCancellation {
                                details.notificationOutcome = .cancelled
                                debugRecorder.updateDetails(details, for: debugRunID, in: &local)
                                throw CancellationError()
                            } catch {
                                // Delivery and acknowledgement are best effort. An
                                // unacknowledged durable row is retried next wake.
                                details.notificationOutcome = .failed
                                debugRecorder.updateDetails(details, for: debugRunID, in: &local)
                            }
                        }
                    }
                }

                try requireOpening()
                if let failure = result.failureDescription {
                    // The pull failed after applying transactions; they were
                    // registered above, and the run still ends as failed.
                    details.refreshOutcome = .failed
                    debugRecorder.updateDetails(details, for: debugRunID, in: &local)
                    debugRecorder.completeRun(debugRunID, succeeded: false, message: failure, in: &local)
                    return .init(outcome: .failed(failure), settings: local, runID: debugRunID, openingGeneration: openingGeneration,
                        budgetID: refreshBudgetID, pendingProjectionGeneration: projectionGeneration)
                }
                details.refreshOutcome = .succeeded
                debugRecorder.updateDetails(details, for: debugRunID, in: &local)
                debugRecorder.completeRun(
                    debugRunID,
                    succeeded: true,
                    message: runMessage,
                    in: &local
                )
                return .init(outcome: .success, settings: local, runID: debugRunID, openingGeneration: openingGeneration,
                    budgetID: refreshBudgetID, pendingProjectionGeneration: projectionGeneration)
            }

            details.refreshOutcome = .skipped
            debugRecorder.updateDetails(details, for: debugRunID, in: &local)
            debugRecorder.completeRun(
                debugRunID,
                succeeded: true,
                message: outcome.message,
                in: &local
            )
            return .init(outcome: .success, settings: local, runID: debugRunID, openingGeneration: openingGeneration,
                budgetID: refreshBudgetID, pendingProjectionGeneration: projectionGeneration)
        } catch where error.isCancellation {
            details.refreshOutcome = .cancelled
            if let syncStartedAt, details.serverSyncDurationMilliseconds == nil {
                details.serverSyncDurationMilliseconds = Self.elapsedMilliseconds(since: syncStartedAt)
            }
            if details.notificationOutcome == .attempted {
                details.notificationOutcome = .cancelled
            }
            debugRecorder.updateDetails(details, for: debugRunID, in: &local)
            debugRecorder.completeRun(
                debugRunID,
                succeeded: false,
                message: "Cancelled",
                in: &local
            )
            return .init(outcome: .cancelled, settings: local, runID: debugRunID, openingGeneration: openingGeneration,
                budgetID: refreshBudgetID, pendingProjectionGeneration: projectionGeneration)
        } catch BackgroundTransactionRefreshRunnerError.timeLimitExceeded {
            details.refreshOutcome = .timedOut
            if let syncStartedAt, details.serverSyncDurationMilliseconds == nil {
                details.serverSyncDurationMilliseconds = Self.elapsedMilliseconds(since: syncStartedAt)
            }
            debugRecorder.updateDetails(details, for: debugRunID, in: &local)
            debugRecorder.completeRun(
                debugRunID,
                succeeded: false,
                message: "Timed out",
                in: &local
            )
            return .init(outcome: .timedOut, settings: local, runID: debugRunID, openingGeneration: openingGeneration,
                budgetID: refreshBudgetID, pendingProjectionGeneration: projectionGeneration)
        } catch {
            let pullFailure = error as? BackgroundTransactionRefreshRunner.PullFailure
            let message = SafeSyncDiagnostic.description(for: pullFailure?.underlying ?? error)
            if let pullFailure { openingGeneration = pullFailure.openingGeneration }
            details.refreshOutcome = .failed
            if let syncStartedAt, details.serverSyncDurationMilliseconds == nil {
                details.serverSyncDurationMilliseconds = Self.elapsedMilliseconds(since: syncStartedAt)
            }
            debugRecorder.updateDetails(details, for: debugRunID, in: &local)
            debugRecorder.completeRun(
                debugRunID,
                succeeded: false,
                message: message,
                in: &local
            )
            return .init(outcome: .failed(message),
                settings: local, runID: debugRunID, openingGeneration: openingGeneration, budgetID: refreshBudgetID,
                pendingProjectionGeneration: projectionGeneration)
        }
    }

    // MARK: Background bank sync (Phase 6)

    private func runBackgroundBankSync(
        budgetID: String,
        notificationID: String?,
        remainingTime: Duration,
        store: LocalFirstActualStore,
        requireOpening: @escaping @MainActor () throws -> Void
    ) async -> (messageSuffix: String, outcome: BackgroundRefreshDiagnosticDetails.BankOutcome, accountCount: Int?,
                insertedCount: Int?, durationMilliseconds: Int) {
        let applier = bankSyncApplier ?? store.bankSync
        let startedAt = Date()
        do {
            let result = try await withDeadline(
                remainingTime,
                timeoutError: BackgroundBankSyncStepError.timedOut,
                sleep: bankSyncTimeoutSleep
            ) {
                try requireOpening()
                return try await applier.backgroundBankSyncApply(request: .init(
                    budgetID: budgetID,
                    notificationID: notificationID,
                    timeLimit: remainingTime
                ))
            }
            let insertedCount = result.insertedTransactionIDsByAccount
                .values
                .reduce(0) { $0 + $1.count }
            let suffix = "; bank sync: \(CountedNoun.text(result.accountCount, "account"))"
                + (insertedCount > 0 ? ", \(insertedCount) added" : "")
                + " in \(Self.elapsedText(since: startedAt))"
            return (suffix, .succeeded, result.accountCount, insertedCount,
                    Self.elapsedMilliseconds(since: startedAt))
        } catch where error.isCancellation {
            // BGTask expiration must cancel the parent workflow rather than be
            // downgraded to an optional bank-step failure.
            return ("", .cancelled, nil, nil, Self.elapsedMilliseconds(since: startedAt))
        } catch BackgroundBankSyncStepError.timedOut {
            return ("; bank sync timed out after \(Self.elapsedText(since: startedAt))", .timedOut,
                    nil, nil, Self.elapsedMilliseconds(since: startedAt))
        } catch {
            return ("; bank sync failed after \(Self.elapsedText(since: startedAt))", .failed,
                    nil, nil, Self.elapsedMilliseconds(since: startedAt))
        }
    }

    private static func elapsedMilliseconds(since start: Date) -> Int {
        max(0, Int(Date().timeIntervalSince(start) * 1_000))
    }

    private func remainingDuration(
        until deadline: ContinuousClock.Instant,
        clock: ContinuousClock
    ) throws -> Duration {
        let remaining = clock.now.duration(to: deadline)
        guard remaining > .zero else {
            throw BackgroundTransactionRefreshRunnerError.timeLimitExceeded
        }
        return remaining
    }

    private static func elapsedText(since start: Date) -> String {
        String(format: "%.1fs", max(0, Date().timeIntervalSince(start)))
    }
}
