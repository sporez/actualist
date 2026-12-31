import Foundation

/// Seam for the Phase 6 background bank-sync step so workflow tests can
/// fake the SimpleFIN apply without a budget database. The production
/// conformer is `BankSyncWorkflows`, the store's `bankSync`.
@MainActor
protocol BackgroundBankSyncApplying {
    func backgroundBankSyncApply(request: BankSyncBackgroundApplyRequest) async throws -> BankSyncBackgroundApplyResult
}

@MainActor
protocol BackgroundPendingTransactionPersisting {
    func reconcilePendingNewTransactionProjection(
        budgetID: String,
        legacyStorage: [String: [String]]
    ) async throws -> [String: [String]]
    func registerRemotePendingNewTransactions(
        _ pending: [BackgroundPendingTransactions],
        budgetID: String,
        notificationID: String
    ) async throws
    func pendingNewTransactionDelivery(budgetID: String) async throws
        -> PendingTransactionWorkflows.PendingNewTransactionDelivery?
    func acknowledgePendingNewTransactionDelivery(
        _ delivery: PendingTransactionWorkflows.PendingNewTransactionDelivery,
        budgetID: String
    ) async throws
    func suppressPendingNewTransactionDeliveries(budgetID: String) async throws
}

/// Focused owner of the background-transaction refresh lifecycle, extracted
/// from `AppState` so AppState stays centered on connection/session/routing.
///
/// Composes `BackgroundTransactionRefreshRunner`,
/// `BackgroundRefreshDebugRecorder`, and `NewTransactionNotificationCoordinator`
/// plus the injected notification-authorization and application-badge closures.
///
/// `AppState.settings` remains the observable read model. SQLite owns pending
/// transaction state; asynchronous work returns narrow projections and run
/// diagnostics that AppState merges only while its session identity is current.
/// The recorder persists its own fields during a wake without replacing
/// unrelated settings.
///
/// Methods that would need to touch AppState-owned observable state (such as
/// `lastErrorMessage` or routing) return a focused outcome enum instead, and
/// the AppState composer applies it. The BGTask scheduler
/// (`BackgroundTransactionRefreshCoordinator`) stays separate and is
/// coordinated by AppState, not by this workflow.
@MainActor
final class BackgroundTransactionWorkflow {
    struct SessionIdentity: Equatable {
        let recoveryIdentity: Int
        let serverURL: String
        let budgetID: String?
        let localFileID: String?
        let localGroupID: String?
        let alertsEnabled: Bool
        let bankSyncEnabled: Bool
    }

    struct LiveEligibility: Sendable {
        let sessionIsCurrent: Bool
        let alertsEnabled: Bool
        let bankSyncEnabled: Bool

        static let enabled = LiveEligibility(
            sessionIsCurrent: true,
            alertsEnabled: true,
            bankSyncEnabled: true
        )
    }

    struct PendingReviewOutcome: Sendable {
        let budgetID: String
        let projection: [String: [String]]
        let clearedCount: Int
        let scope: BackgroundPendingIDClearEvent.Scope
        let pendingProjectionGeneration: Int
    }
    struct PreparedProjection: Sendable {
        let budgetID: String?
        let projection: [String: [String]]
        let pendingProjectionGeneration: Int
    }
    struct RefreshResult {
        let outcome: RefreshOutcome
        let settings: AppSettings
        let runID: UUID?
        let openingGeneration: Int
        let budgetID: String?
        let pendingProjectionGeneration: Int
    }
    private let runner: any BackgroundTransactionRefreshing
    private let debugRecorder: BackgroundRefreshDebugRecorder
    private let notifications = NewTransactionNotificationCoordinator()
    private let notificationAuthorizationRequester: @MainActor () async throws -> Bool
    private let applicationBadgeUpdater: @MainActor (Int) -> Void
    private let settingsStore: AppSettingsStore
    /// Phase 6 background bank sync step. Defaults to the store passed to
    /// `performRefresh` (which conforms); tests inject a fake.
    private let bankSyncApplier: (any BackgroundBankSyncApplying)?
    private let bankSyncTimeoutSleep: @Sendable (Duration) async throws -> Void
    /// Leaves time after network/database work to persist diagnostics, update
    /// badges, post notifications, and report BGTask completion before iOS
    /// reaches its expiration deadline.
    private let completionTimeReserve: Duration
    private let pendingTransactionStore: (any BackgroundPendingTransactionPersisting)?
    private let notificationPoster: (@MainActor (String, String, Int) async throws -> Void)?
    private var pendingProjectionGeneration = 0

    init(
        settingsStore: AppSettingsStore,
        bankSyncTimeoutSleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        notificationAuthorizationRequester: @escaping @MainActor () async throws -> Bool,
        applicationBadgeUpdater: @escaping @MainActor (Int) -> Void,
        runner: (any BackgroundTransactionRefreshing)? = nil,
        bankSyncApplier: (any BackgroundBankSyncApplying)? = nil,
        completionTimeReserve: Duration = .seconds(2),
        pendingTransactionStore: (any BackgroundPendingTransactionPersisting)? = nil,
        notificationPoster: (@MainActor (String, String, Int) async throws -> Void)? = nil
    ) {
        self.settingsStore = settingsStore
        self.notificationAuthorizationRequester = notificationAuthorizationRequester
        self.applicationBadgeUpdater = applicationBadgeUpdater
        self.bankSyncApplier = bankSyncApplier
        self.bankSyncTimeoutSleep = bankSyncTimeoutSleep
        self.completionTimeReserve = completionTimeReserve
        self.pendingTransactionStore = pendingTransactionStore
        self.notificationPoster = notificationPoster
        self.debugRecorder = BackgroundRefreshDebugRecorder(settingsStore: settingsStore)
        // Constructed in the main-actor init body (not a default argument) so
        // the @MainActor struct is built in an isolated context.
        self.runner = runner ?? BackgroundTransactionRefreshRunner()
    }

    // MARK: Enablement

    enum EnableOutcome: Equatable {
        /// Setting was enabled after authorization and credential promotion.
        case enabled
        /// Setting was disabled (caller requested or a precondition failed).
        case disabled
        /// Notification authorization was not granted; setting disabled.
        case authorizationDenied
        /// Keychain credential promotion failed; setting disabled.
        case credentialPromotionFailed(String)
        /// The request stopped applying while the prompt was up; nothing changed.
        case superseded
    }

    /// Ends when a server change, erase or demo replaces the connection
    /// (`BackgroundPermissionRequest`). Budget switches keep it.
    private(set) var connection = OperationGeneration()
    func endConnection() { connection.begin() }

    /// Requests notification authorization, then promotes Keychain items to
    /// after-first-unlock. `stillApplies` runs right after the answer: a
    /// request that no longer applies promotes nothing and returns
    /// `.superseded`. `AppState` applies the outcome to its settings.
    func enable(_ isEnabled: Bool, keychain: KeychainStore, stillApplies: () -> Bool) async -> EnableOutcome {
        guard isEnabled else { return .disabled }
        do {
            let granted = try await notificationAuthorizationRequester()
            guard stillApplies() else { return .superseded }
            guard granted else { return .authorizationDenied }
            try keychain.promoteAllItemsForBackgroundRefresh()
        } catch {
            guard stillApplies() else { return .superseded }
            return error.userFacingMessage.map(EnableOutcome.credentialPromotionFailed) ?? .disabled
        }
        return .enabled
    }

    func enableBankSync(_ isEnabled: Bool, keychain: KeychainStore) -> EnableOutcome {
        guard isEnabled else { return .disabled }
        do {
            try keychain.promoteAllItemsForBackgroundRefresh()
            return .enabled
        } catch {
            return .credentialPromotionFailed(error.localizedDescription)
        }
    }

    func suppressDeliveriesIfNeeded(
        alertsEnabled: Bool,
        budgetID: String?,
        store: LocalFirstActualStore
    ) async {
        guard !alertsEnabled, let budgetID else { return }
        try? await store.pendingTransactions.suppressPendingNewTransactionDeliveries(budgetID: budgetID)
    }

    // MARK: Preparation

    func sessionIdentity(settings: AppSettings, recoveryIdentity: Int) -> SessionIdentity {
        SessionIdentity(
            recoveryIdentity: recoveryIdentity,
            serverURL: settings.localFirstServerURLString,
            budgetID: settings.selectedBudgetID,
            localFileID: settings.selectedLocalFirstFileID,
            localGroupID: settings.selectedLocalFirstGroupID,
            alertsEnabled: settings.backgroundTransactionRefreshEnabled,
            bankSyncEnabled: settings.simplefinBackgroundSyncEnabled
        )
    }

    func liveEligibility(
        expected: SessionIdentity,
        current: SessionIdentity
    ) -> LiveEligibility {
        let sessionIsCurrent = expected.recoveryIdentity == current.recoveryIdentity
            && expected.serverURL == current.serverURL
            && expected.budgetID == current.budgetID
            && expected.localFileID == current.localFileID
            && expected.localGroupID == current.localGroupID
        return LiveEligibility(
            sessionIsCurrent: sessionIsCurrent,
            alertsEnabled: sessionIsCurrent && current.alertsEnabled,
            bankSyncEnabled: sessionIsCurrent && current.bankSyncEnabled
        )
    }

    /// Pre-foreground preparation reconciles the durable pending projection.
    /// Enabled alerts also refresh authorization; disabled alerts suppress any
    /// undelivered request. The caller merges only the returned projection after
    /// confirming the app/store session identity still matches.
    func prepare(
        isEnabled: Bool,
        settings: AppSettings,
        budgetID: String?,
        store: LocalFirstActualStore
    ) async -> PreparedProjection? {
        let projectionGeneration = beginPendingProjectionOperation()
        let generation = store.budgetSessionGeneration
        if isEnabled { _ = try? await notificationAuthorizationRequester() }
        guard generation == store.budgetSessionGeneration, !Task.isCancelled else { return nil }
        guard let budgetID else {
            return PreparedProjection(
                budgetID: nil,
                projection: settings.pendingNewTransactionIDsByAccount,
                pendingProjectionGeneration: projectionGeneration
            )
        }
        do {
            let projection = try await store.pendingTransactions.reconcilePendingNewTransactionProjection(
                budgetID: budgetID,
                legacyStorage: settings.pendingNewTransactionIDsByAccount
            )
            guard generation == store.budgetSessionGeneration else { return nil }
            if !isEnabled {
                try await store.pendingTransactions.suppressPendingNewTransactionDeliveries(budgetID: budgetID)
            }
            guard generation == store.budgetSessionGeneration else { return nil }
            return PreparedProjection(
                budgetID: budgetID,
                projection: projection,
                pendingProjectionGeneration: projectionGeneration
            )
        } catch {
            return nil
        }
    }

    #if DEBUG
    /// The pending rows as stored. Unlike `prepare` it never asks for notification permission and leaves
    /// alerts still to be delivered alone.
    func readPendingProjection(
        settings: AppSettings,
        budgetID: String,
        store: LocalFirstActualStore
    ) async -> PreparedProjection? {
        let projectionGeneration = beginPendingProjectionOperation()
        guard let projection = try? await store.pendingTransactions.reconcilePendingNewTransactionProjection(
            budgetID: budgetID, legacyStorage: settings.pendingNewTransactionIDsByAccount
        ) else { return nil }
        return PreparedProjection(
            budgetID: budgetID, projection: projection, pendingProjectionGeneration: projectionGeneration
        )
    }
    #endif

    @discardableResult
    func applyPreparedProjection(
        _ prepared: PreparedProjection,
        updatesBadge: Bool,
        to settings: inout AppSettings
    ) -> Bool {
        guard prepared.pendingProjectionGeneration == pendingProjectionGeneration else { return false }
        mergePendingProjection(prepared.projection, budgetID: prepared.budgetID, into: &settings)
        if updatesBadge { _ = updateApplicationBadge(in: settings) }
        return true
    }

    // MARK: Refresh execution

    enum RefreshOutcome: Equatable {
        /// The run completed (synced, or the runner skipped for a known reason).
        case success
        /// Demo mode is local-only and never runs a background refresh.
        case skipped
        /// The task was cancelled before or during the sync.
        case cancelled
        /// The sync exceeded the time limit.
        case timedOut
        /// The sync threw; the message should surface as `lastErrorMessage`.
        case failed(String)
    }

    func performRefresh(
        timeLimit: Duration,
        isDemoMode: Bool,
        settings: AppSettings,
        selectedBudget: ActualBudget?,
        budgets: [ActualBudget],
        hasSyncCredentials: Bool,
        store: LocalFirstActualStore,
        openBudget: BackgroundBudgetOpener? = nil,
        liveEligibility: @escaping @MainActor () -> LiveEligibility = { .enabled }
    ) async -> RefreshResult {
        let run = BackgroundTransactionRun(
            runner: runner, debugRecorder: debugRecorder, notifications: notifications,
            persistPendingProjection: { self.persistPendingProjection($0, budgetID: $1) },
            updateApplicationBadge: updateApplicationBadge,
            bankSyncApplier: bankSyncApplier, bankSyncTimeoutSleep: bankSyncTimeoutSleep,
            completionTimeReserve: completionTimeReserve, pendingTransactionStore: pendingTransactionStore,
            notificationPoster: notificationPoster
        )
        return await run.execute(
            projectionGeneration: beginPendingProjectionOperation(), timeLimit: timeLimit,
            isDemoMode: isDemoMode, settings: settings, selectedBudget: selectedBudget,
            budgets: budgets, hasSyncCredentials: hasSyncCredentials, store: store,
            openBudget: openBudget, liveEligibility: liveEligibility
        )
    }

    // MARK: Scheduling diagnostics

    func recordScheduleAttempt(
        succeeded: Bool,
        earliestBeginDate: Date?,
        message: String,
        in settings: inout AppSettings
    ) {
        debugRecorder.recordScheduleAttempt(
            succeeded: succeeded,
            earliestBeginDate: earliestBeginDate,
            message: message,
            in: &settings
        )
    }

    // MARK: Pending new-transaction IDs

    func pendingNewTransactionIDs(
        budgetID: String,
        accountID: String,
        in settings: AppSettings
    ) -> Set<String> {
        notifications.pendingIDs(
            in: settings.pendingNewTransactionIDsByAccount,
            budgetID: budgetID,
            accountID: accountID
        )
    }

    func pendingNewTransactionIDs(
        budgetID: String,
        in settings: AppSettings
    ) -> Set<String> {
        notifications.pendingIDs(
            in: settings.pendingNewTransactionIDsByAccount,
            budgetID: budgetID
        )
    }

    func clearPendingNewTransactionIDs(
        budgetID: String,
        accountID: String?,
        transactionIDs: Set<String>,
        hiddenBy query: TransactionFeedQuery? = nil,
        settings: AppSettings,
        store: LocalFirstActualStore
    ) async -> PendingReviewOutcome? {
        let projectionGeneration = beginPendingProjectionOperation()
        guard let result = try? await store.pendingTransactions.reviewPendingNewTransactions(
            budgetID: budgetID, accountID: accountID,
            transactionIDs: transactionIDs, hiddenBy: query,
            projection: settings.pendingNewTransactionIDsByAccount
        ) else { return nil }
        return PendingReviewOutcome(
            budgetID: budgetID,
            projection: result.projection,
            clearedCount: result.clearedCount,
            scope: accountID == nil ? .budget : .account,
            pendingProjectionGeneration: projectionGeneration
        )
    }

    /// Returns false when a newer pending-ID operation superseded this one's projection.
    @discardableResult
    func applyPendingReviewOutcome(_ outcome: PendingReviewOutcome, to settings: inout AppSettings) -> Bool {
        guard outcome.pendingProjectionGeneration == pendingProjectionGeneration else { return false }
        mergePendingProjection(outcome.projection, budgetID: outcome.budgetID, into: &settings)
        if outcome.clearedCount > 0 {
            debugRecorder.recordPendingIDClear(
                scope: outcome.scope,
                count: outcome.clearedCount,
                in: &settings
            )
        }
        persistPendingProjection(
            settings.pendingNewTransactionIDsByAccount,
            budgetID: outcome.budgetID
        )
        _ = updateApplicationBadge(in: settings)
        return true
    }

    /// Returns false when a newer pending-ID operation superseded this run's
    /// projection, which is then left unmerged.
    @discardableResult
    func applyRefreshResult(_ result: RefreshResult, to settings: inout AppSettings) -> Bool {
        let projectionIsCurrent = result.pendingProjectionGeneration == pendingProjectionGeneration
        if let runID = result.runID,
           let run = result.settings.backgroundRefreshDebug.recentRuns.first(where: { $0.id == runID }) {
            if let index = settings.backgroundRefreshDebug.recentRuns.firstIndex(where: { $0.id == runID }) {
                settings.backgroundRefreshDebug.recentRuns[index] = run
            } else {
                settings.backgroundRefreshDebug.totalWakeCount += 1
                settings.backgroundRefreshDebug.recentRuns.insert(run, at: 0)
                settings.backgroundRefreshDebug.recentRuns = Array(
                    settings.backgroundRefreshDebug.recentRuns.prefix(20)
                )
            }
        }
        if projectionIsCurrent, let budgetID = result.budgetID {
            mergePendingProjection(
                result.settings.pendingNewTransactionIDsByAccount,
                budgetID: budgetID,
                into: &settings
            )
        }
        settingsStore.save(settings)
        return projectionIsCurrent
    }

    private func beginPendingProjectionOperation() -> Int {
        pendingProjectionGeneration &+= 1
        return pendingProjectionGeneration
    }

    private func persistPendingProjection(
        _ projection: [String: [String]],
        budgetID: String? = nil
    ) {
        var persisted = settingsStore.load()
        if let budgetID {
            let prefix = "\(budgetID)|"
            persisted.pendingNewTransactionIDsByAccount = persisted.pendingNewTransactionIDsByAccount
                .filter { !$0.key.hasPrefix(prefix) }
            for entry in projection where entry.key.hasPrefix(prefix) {
                persisted.pendingNewTransactionIDsByAccount[entry.key] = entry.value
            }
        } else {
            persisted.pendingNewTransactionIDsByAccount = projection
        }
        settingsStore.save(persisted)
    }

    private func mergePendingProjection(
        _ projection: [String: [String]],
        budgetID: String?,
        into settings: inout AppSettings
    ) {
        guard let budgetID else {
            settings.pendingNewTransactionIDsByAccount = projection
            return
        }
        let prefix = "\(budgetID)|"
        settings.pendingNewTransactionIDsByAccount = settings.pendingNewTransactionIDsByAccount
            .filter { !$0.key.hasPrefix(prefix) }
        for entry in projection where entry.key.hasPrefix(prefix) {
            settings.pendingNewTransactionIDsByAccount[entry.key] = entry.value
        }
    }

    /// Counts only the open budget's new transactions.
    @discardableResult
    func updateApplicationBadge(in settings: AppSettings) -> Int {
        let badgeCount = settings.selectedBudgetID.map {
            notifications.pendingIDs(in: settings.pendingNewTransactionIDsByAccount, budgetID: $0).count
        } ?? 0
        applicationBadgeUpdater(badgeCount)
        return badgeCount
    }

    // MARK: Debug notification (DEBUG only)

    #if DEBUG
    func postDebugNotification(
        budgetID: String,
        repository: any AccountRepositoryProtocol
    ) async throws {
        try await notifications.postDebug(
            budgetID: budgetID,
            repository: repository
        )
    }
    #endif

}
