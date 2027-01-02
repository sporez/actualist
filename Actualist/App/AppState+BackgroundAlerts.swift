import Foundation

extension AppState {
    /// The answer to the notification prompt belongs to the budget that asked,
    /// whichever budget is open by then. After a server change, erase or demo
    /// (`BackgroundPermissionRequest`) it changes nothing, not even the Keychain.
    func updateBackgroundTransactionRefreshEnabled(_ isEnabled: Bool) async {
        guard let budgetID = settings.selectedBudgetID else { return }
        settings.setBackgroundPreferences(settings.backgroundPreferences, budgetID: budgetID)
        let workflow = backgroundTransactionWorkflow
        let request = BackgroundPermissionRequest(budgetID: budgetID, settings: settings, workflow: workflow)
        let stillApplies = { [self] in request.isCurrent(settings: settings, workflow: workflow) }
        let outcome = await workflow.enable(isEnabled, keychain: keychain, stillApplies: stillApplies)
        guard outcome != .superseded, stillApplies(),
              var preferences = settings.backgroundPreferencesByBudgetID[budgetID] else { return }
        preferences.transactionAlertsEnabled = outcome == .enabled
        settings.setBackgroundPreferences(preferences, budgetID: budgetID)
        settingsStore.save(settings)
        if case .credentialPromotionFailed(let message) = outcome { lastErrorMessage = message }
        guard settings.selectedBudgetID == budgetID else { return }
        await workflow.suppressDeliveriesIfNeeded(alertsEnabled:
            preferences.transactionAlertsEnabled, budgetID: budgetID, store: localFirstStore)
        guard stillApplies(), settings.selectedBudgetID == budgetID else { return }
        if outcome == .enabled {
            BackgroundTransactionRefreshCoordinator.shared.scheduleIfNeeded(for: self)
        } else {
            BackgroundTransactionRefreshCoordinator.shared.cancelOrReschedule(for: self)
        }
    }

    /// Enabling background bank sync promotes Keychain items for background
    /// access (like the alerts toggle) but never requests notification
    /// authorization — it posts nothing. One toggle covers every provider;
    /// the stored setting keeps its original SimpleFIN name.
    func updateBackgroundBankSyncEnabled(_ isEnabled: Bool) async {
        guard let budgetID = settings.selectedBudgetID else { return }
        let outcome = backgroundTransactionWorkflow.enableBankSync(isEnabled, keychain: keychain)
        if case .credentialPromotionFailed(let message) = outcome {
            lastErrorMessage = message
        }
        var preferences = settings.backgroundPreferences
        preferences.bankSyncEnabled = outcome == .enabled
        settings.setBackgroundPreferences(preferences, budgetID: budgetID)
        settingsStore.save(settings)
        if outcome == .enabled {
            BackgroundTransactionRefreshCoordinator.shared.scheduleIfNeeded(for: self)
        } else {
            BackgroundTransactionRefreshCoordinator.shared.cancelOrReschedule(for: self)
        }
    }

    /// A switch or a sign-in changed the selection (`AppSettings.selectBudget(_:)`).
    /// Only the open budget is checked in the background, so its badge and the
    /// background task follow it; with no selection the badge is 0 and the task
    /// is cancelled.
    func backgroundBudgetDidChange() {
        routeCoordinator.finishNotification()
        updateApplicationBadge()
        BackgroundTransactionRefreshCoordinator.shared.cancelOrReschedule(for: self)
    }

    func prepareBackgroundTransactionNotifications() async {
        let opening = routeCoordinator.notificationReceipt.opening
        let identity = backgroundSessionIdentity
        let generation = localFirstStore.budgetSessionGeneration
        if let prepared = await backgroundTransactionWorkflow.prepare(isEnabled:
            settings.backgroundTransactionRefreshEnabled, settings: settings,
            budgetID: settings.selectedBudgetID, store: localFirstStore),
           identity == backgroundSessionIdentity, generation == localFirstStore.budgetSessionGeneration {
            if backgroundTransactionWorkflow.applyPreparedProjection(
                prepared, updatesBadge: settings.backgroundTransactionRefreshEnabled, to: &settings
            ), let opening, opening.isCurrent(in: self) {
                routeCoordinator.notificationProjectionReady(
                    for: opening, ids: pendingNewTransactionIDs(budgetID: opening.budgetID)
                )
            }
        }
        settingsStore.save(settings)
    }

    func performBackgroundTransactionRefresh(timeLimit: Duration = .seconds(25)) async -> Bool {
        let identity = backgroundSessionIdentity
        let result = await backgroundTransactionWorkflow.performRefresh(
            timeLimit: timeLimit,
            isDemoMode: isDemoMode,
            settings: settings,
            selectedBudget: selectedBudget,
            budgets: budgets,
            hasSyncCredentials: hasSyncCredentials,
            store: localFirstStore,
            openBudget: { [weak self] budget in
                guard let self else { throw CancellationError() }
                return try await self.openBudgetForBackgroundRefresh(budget, identity: identity)
            },
            liveEligibility: { [weak self] in
                guard let self else {
                    return .init(sessionIsCurrent: false, alertsEnabled: false, bankSyncEnabled: false)
                }
                return self.backgroundTransactionWorkflow.liveEligibility(
                    expected: identity,
                    current: self.backgroundSessionIdentity
                )
            }
        )
        guard identity == backgroundSessionIdentity,
              result.openingGeneration == localFirstStore.budgetSessionGeneration else { return false }
        let projectionIsCurrent = backgroundTransactionWorkflow.applyRefreshResult(result, to: &settings)
        // A newer pending-ID operation (such as a foreground return during this
        // run) may have read SQLite before this run recorded its transactions.
        // Re-read so the stale projection does not drop them until a later return.
        if !projectionIsCurrent, result.outcome == .success {
            await prepareBackgroundTransactionNotifications()
        }
        switch result.outcome {
        case .success:
            return true
        case .skipped, .cancelled, .timedOut:
            return false
        case .failed(let message):
            lastErrorMessage = message
            return false
        }
    }

    /// The background open is a session transition: it joins a launch restore
    /// of the same budget, and a switch or a newer selection refuses it
    /// instead of being reset by it.
    private func openBudgetForBackgroundRefresh(
        _ budget: ActualBudget,
        identity: BackgroundTransactionWorkflow.SessionIdentity
    ) async throws -> Bool {
        let generation = localFirstStore.budgetSessionGeneration
        let joining = !localFirstStore.hasOpenBudget && budgetSessionTransitions.isTransitionInFlight
        let opened = try await budgetSessionTransitions.runThrowing(.background, budgetID: budget.syncID) { [self] in
            guard backgroundTransactionWorkflow.liveEligibility(
                expected: identity, current: backgroundSessionIdentity
            ).sessionIsCurrent else { throw CancellationError() }
            guard generation == localFirstStore.budgetSessionGeneration ||
                    (joining && localFirstStore.isOpen(budgetID: budget.syncID)) else { throw CancellationError() }
            let baseline = try await localFirstStore.openBudgetForBackgroundDiffIfNeeded(
                budget, serverURLString: settings.localFirstServerURLString
            )
            let opening = try BudgetSession.require(localFirstStore.session, for: budget.syncID)
            return (baseline, opening.generation)
        }
        guard let (baseline, openedGeneration) = opened,
              openedGeneration == localFirstStore.budgetSessionGeneration else { throw CancellationError() }
        return baseline
    }

    /// Scheduling runs on every appear and background transition. Repeating
    /// the previous attempt's outcome and schedule would rewrite the whole
    /// settings blob twice (memory and persisted copy) for no new information.
    static let unchangedScheduleTolerance: TimeInterval = 10 * 60

    static func isRedundantScheduleAttempt(
        previous: BackgroundRefreshScheduleAttempt?,
        succeeded: Bool,
        earliestBeginDate: Date?,
        message: String
    ) -> Bool {
        guard let previous, previous.succeeded == succeeded, previous.message == message else { return false }
        switch (previous.earliestBeginDate, earliestBeginDate) {
        case (nil, nil): return true
        case let (old?, new?): return abs(new.timeIntervalSince(old)) < unchangedScheduleTolerance
        default: return false
        }
    }

    func recordBackgroundRefreshScheduleAttempt(succeeded: Bool,
        earliestBeginDate: Date?,
        message: String
    ) {
        guard !Self.isRedundantScheduleAttempt(
            previous: settings.backgroundRefreshDebug.recentScheduleAttempts.first,
            succeeded: succeeded, earliestBeginDate: earliestBeginDate, message: message
        ) else { return }
        backgroundTransactionWorkflow.recordScheduleAttempt(succeeded: succeeded,
            earliestBeginDate: earliestBeginDate, message: message, in: &settings)
    }

    func pendingNewTransactionIDs(budgetID: String, accountID: String) -> Set<String> {
        backgroundTransactionWorkflow.pendingNewTransactionIDs(budgetID: budgetID,
            accountID: accountID, in: settings)
    }

    func pendingNewTransactionIDs(budgetID: String) -> Set<String> {
        backgroundTransactionWorkflow.pendingNewTransactionIDs(budgetID: budgetID, in: settings)
    }

    /// Returns whether the review was written and the pending IDs and badge show it.
    @discardableResult
    func clearPendingNewTransactionIDs(_ intent: PendingNewTransactionReviewIntent) async -> Bool {
        guard settings.selectedBudgetID == intent.budgetID,
              intent.sessionGeneration == localFirstStore.budgetSessionGeneration else { return false }
        let identity = backgroundSessionIdentity
        guard let outcome = await backgroundTransactionWorkflow.clearPendingNewTransactionIDs(budgetID:
            intent.budgetID, accountID: intent.accountID, transactionIDs: intent.transactionIDs,
            hiddenBy: intent.hiddenBy, settings: settings, store: localFirstStore),
              identity == backgroundSessionIdentity,
              intent.sessionGeneration == localFirstStore.budgetSessionGeneration else { return false }
        return backgroundTransactionWorkflow.applyPendingReviewOutcome(outcome, to: &settings)
    }

    /// A server change, erase or demo replaces the connection: every budget's
    /// background settings go, and a notification prompt still up changes nothing.
    func forgetBackgroundSettingsForNewConnection() {
        settings.clearBackgroundPreferences()
        backgroundTransactionWorkflow.endConnection()
    }

    @discardableResult
    func updateApplicationBadge() -> Int {
        backgroundTransactionWorkflow.updateApplicationBadge(in: settings)
    }

    func routeToSpendingFromNotification(budgetID: String) async {
        guard settings.selectedBudgetID == budgetID else { return }
        let id = routeCoordinator.armNotification(
            budgetID: budgetID,
            generation: localFirstStore.isOpen(budgetID: budgetID) ? localFirstStore.budgetSessionGeneration : nil
        )
        // A notification tap can arrive while the Settings cover is presented
        // (for example, the developer test notification is posted from there).
        // Dismiss it first so the Spending route is actually visible, the same
        // way widget deep links defer navigation through `afterDismissingSettings`.
        routeCoordinator.afterDismissingSettings { [weak self] in
            guard let self else { return }
            self.routeCoordinator.routeNotification(id: id, using: self)
        }
        // A tap is not always a foreground return (Notification Center over the
        // open app), so the pending projection may predate the run that posted it.
        await prepareBackgroundTransactionNotifications()
    }

    #if DEBUG
    func postDebugNewTransactionNotification() async throws {
        guard let budgetID = settings.selectedBudgetID else {
            throw DebugNotificationError.missingBudget
        }
        try await backgroundTransactionWorkflow.postDebugNotification(
            budgetID: budgetID,
            repository: accountRepository
        )
    }

    /// Whether Settings → Developer may make the selected budget's transactions new.
    func canMarkTransactionsAsNew(installation: AppInstallationIdentity = .current) -> Bool {
        settings.selectedBudgetID.map {
            localFirstStore.pendingTransactions.canMarkAsNew(budgetID: $0, installation: installation)
        } ?? false
    }

    /// Makes chosen transactions new, as a sync would have, and counts them on the badge. Nothing else
    /// changes: no alert, no other marker or its alert, no transaction and nothing to sync.
    func markTransactionsAsNew(
        _ transactionIDsByAccount: [String: [String]],
        budgetID: String,
        generation: Int,
        installation: AppInstallationIdentity = .current
    ) async throws {
        guard settings.selectedBudgetID == budgetID else { throw NewMarkerError.budgetUnavailable }
        let identity = backgroundSessionIdentity
        try await localFirstStore.pendingTransactions.markChosenAsNew(
            transactionIDsByAccount, budgetID: budgetID, generation: generation, installation: installation
        )
        // A review finishing at the same time can supersede the first read.
        for _ in 0..<2 {
            guard let read = await backgroundTransactionWorkflow.readPendingProjection(
                settings: settings, budgetID: budgetID, store: localFirstStore
            ), identity == backgroundSessionIdentity, generation == localFirstStore.budgetSessionGeneration else { break }
            if backgroundTransactionWorkflow.applyPreparedProjection(read, updatesBadge: true, to: &settings) {
                settingsStore.save(settings)
                return
            }
        }
        throw NewMarkerError.countNotUpdated
    }
    #endif
}
