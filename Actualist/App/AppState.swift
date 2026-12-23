import Foundation
import Observation
import UserNotifications

@MainActor
@Observable
final class AppState {
    @ObservationIgnored private(set) var budgetSelectionGeneration = OperationGeneration()
    var settings: AppSettings {
        didSet {
            if oldValue.selectedBudgetID != settings.selectedBudgetID { budgetSelectionGeneration.begin() }
        }
    }
    var setupPhase: SetupPhase
    var selectedTab: AppTab = .budget
    var accountNavigationPath: [ActualAccount] = []
    var budgets: [ActualBudget] = []
    var selectedBudget: ActualBudget?
    var lastErrorMessage: String?
    var connectionStatus: ServerConnectionStatus = .connecting
    var requiresReauthentication = false
    var themeRevision = 0
    private(set) var isAppSwitcherCoverSuppressedForSystemUI = false
    let routeCoordinator = AppRouteCoordinator()
    let syncReset = SyncResetCoordinator()

    let settingsStore: AppSettingsStore
    let keychain: KeychainStore
    private let credentialRetryPreparation: @MainActor () -> Void
    private let widgetSnapshotClearer: @MainActor () -> Void
    @ObservationIgnored let syncDebugHistory: SyncDebugHistoryRecorder
    @ObservationIgnored private let sessionRecovery = AppSessionRecovery()
    @ObservationIgnored private let appSyncCoordinator = AppSyncCoordinator()
    @ObservationIgnored private let launchWarmupCoordinator = LaunchWarmupCoordinator()
    @ObservationIgnored private let serverBudgetList = ServerBudgetListCoordinator()
    private let notificationAuthorizationRequester: @MainActor () async throws -> Bool
    private let applicationBadgeUpdater: (@MainActor (Int) -> Void)?
    @ObservationIgnored private(set) lazy var backgroundTransactionWorkflow = BackgroundTransactionWorkflow(
        settingsStore: settingsStore,
        notificationAuthorizationRequester: notificationAuthorizationRequester,
        applicationBadgeUpdater: applicationBadgeUpdater ?? { [weak self] count in
            guard let store = self?.localFirstStore else { return }
            let generation = store.budgetSessionGeneration
            Task {
                guard generation == store.budgetSessionGeneration else { return }
                try? await UNUserNotificationCenter.current().setBadgeCount(count)
            }
        }
    )
    @ObservationIgnored private let providedLocalFirstStore: LocalFirstActualStore?

    var backgroundSessionIdentity: BackgroundTransactionWorkflow.SessionIdentity {
        backgroundTransactionWorkflow.sessionIdentity(
            settings: settings,
            recoveryIdentity: sessionRecovery.identity
        )
    }

    @ObservationIgnored lazy var localFirstStore: LocalFirstActualStore = {
        let store = providedLocalFirstStore ?? LocalFirstActualStore(
            keychain: keychain,
            syncDebugRecorder: { [weak self] event in
                self?.recordLocalFirstSyncDebugEvent(event)
            }
        )
        store.fallbackServerURLString = ActualServerConnectionSecurity.usableFallback(
            settings.fallbackServerURLString
        )
        return store
    }()

    init(
        settingsStore: AppSettingsStore = .live,
        keychain: KeychainStore = .actualist,
        localFirstStore: LocalFirstActualStore? = nil,
        credentialRetryPreparation: @escaping @MainActor () -> Void = {},
        notificationAuthorizationRequester: @escaping @MainActor () async throws -> Bool = {
            try await UNUserNotificationCenter.current().requestAuthorization(
                options: [.alert, .sound, .badge]
            )
        },
        applicationBadgeUpdater: (@MainActor (Int) -> Void)? = nil,
        widgetSnapshotClearer: @escaping @MainActor () -> Void = { WidgetSnapshotCoordinator.shared.clearSnapshot() }
    ) {
        self.settingsStore = settingsStore
        self.keychain = keychain
        self.credentialRetryPreparation = credentialRetryPreparation
        self.widgetSnapshotClearer = widgetSnapshotClearer
        self.syncDebugHistory = SyncDebugHistoryRecorder(settingsStore: settingsStore)
        self.notificationAuthorizationRequester = notificationAuthorizationRequester
        self.applicationBadgeUpdater = applicationBadgeUpdater
        self.providedLocalFirstStore = localFirstStore
        let loaded = settingsStore.load()
        self.settings = loaded
        ActualistTheme.activate(loaded.appearance)
        let (phase, status) = sessionRecovery.initialSession(settings: loaded, keychain: keychain)
        self.setupPhase = phase
        self.connectionStatus = status
    }

    var hasSyncCredentials: Bool {
        !settings.localFirstServerURLString.isEmpty && credentialAvailability == .available
    }

    /// Cached by `AppSessionRecovery` so SwiftUI bodies never read Keychain.
    /// The fallback read is only reachable before the initial refresh.
    var credentialAvailability: AppSessionRecovery.CredentialAvailability {
        sessionRecovery.cachedCredentialAvailability
            ?? AppSessionRecovery.credentialAvailability(keychain: keychain)
    }

    func refreshCredentialAvailability() {
        sessionRecovery.refreshCredentialAvailability(keychain: keychain)
    }

    var credentialRecoveryMessage: String? { sessionRecovery.message }
    var budgetSessionTransitions: BudgetSessionTransitionCoordinator { sessionRecovery.transitions }

    func retryCredentialAccess() async {
        credentialRetryPreparation()
        let hadOpenBudget = isReadyForMainTabs
        let action = sessionRecovery.retry(
            keychain: keychain,
            hasOpenBudget: hadOpenBudget,
            hasSelection: settings.selectedBudgetID != nil
        )
        if !hadOpenBudget { localFirstStore.closeOpenBudget() }
        switch action {
        case .unavailable(let message): lastErrorMessage = message
        case .needsConnection:
            if !isReadyForMainTabs { setupPhase = .needsConnection }
        case .refresh:
            lastErrorMessage = nil
            if let budgetID = settings.selectedBudgetID {
                _ = await refreshLocalFirstData(budgetID: budgetID)
            }
        case .restore:
            setupPhase = .restoringBudget
            await restoreSelectedBudgetForLaunch()
        case .discover:
            _ = try? await loadBudgets() // loadBudgets publishes the failure.
        }
    }

    /// `true` when the selected budget is the bundled demo budget. Derived from
    /// the persisted selection so launch restore and erase work for demo with
    /// no new settings keys. Presentation and store guards key off this.
    var isDemoMode: Bool {
        DemoBudget.isReservedFileID(settings.selectedLocalFirstFileID)
    }

    /// Install and open the bundled demo budget, then route straight to the
    /// main app shell. Only valid from `.needsConnection` (onboarding). Never
    /// writes a sync token or encryption key, never contacts a server.
    func enterDemoMode(tracking: Bool = false) async {
        guard canEnterDemoMode else { return }
        _ = await budgetSessionTransitions.run(.demo, budgetID: DemoBudget.budget.syncID) { [self] in
            do {
                try await localFirstStore.demoBudget.openDemoBudget(tracking: tracking)
                let budget = DemoBudget.budget
                guard localFirstStore.isOpen(budgetID: budget.syncID) else {
                    throw LocalFirstError.budgetNotOpened
                }
                settings.selectBudget(budget)
                forgetBackgroundSettingsForNewConnection()
                serverBudgetList.endConnection(in: &settings)
                settings.pendingNewTransactionIDsByAccount = [:]
                updateApplicationBadge()
                budgets = [budget]
                selectedBudget = budget
                setupPhase = .ready
                connectionStatus = .offline
                lastErrorMessage = nil
                settingsStore.save(settings)
            } catch {
                lastErrorMessage = error.userFacingMessage
                connectionStatus = .offline
            }
        }
    }

    var isReadyForMainTabs: Bool {
        guard setupPhase == .ready,
              let selectedBudgetID = settings.selectedBudgetID,
              selectedBudget?.syncID == selectedBudgetID else {
            return false
        }
        // A switch or a reimport keeps the current tabs until a budget is open again.
        return budgetSessionTransitions.keepsShell || localFirstStore.isOpen(budgetID: selectedBudgetID)
    }

    func loadLocalFirstLoginMethods(
        serverURLString: String
    ) async -> ActualLoginMethodsResponse? {
        guard let normalized = usableServerURL(serverURLString) else { return nil }

        do {
            let response = try await localFirstStore.loginMethods(serverURLString: normalized)
            lastErrorMessage = nil
            return response
        } catch {
            lastErrorMessage = error.userFacingMessage
            return nil
        }
    }

    /// The normalized address, or nil after publishing why it cannot be used.
    private func usableServerURL(_ serverURLString: String) -> String? {
        let normalized = ActualServerURLNormalizer.normalize(serverURLString)
        guard let rejection = normalized.isEmpty ? LocalFirstError.missingServerURL.localizedDescription
                : ActualServerConnectionSecurity.rejection(for: normalized) else { return normalized }
        lastErrorMessage = rejection
        return nil
    }

    func saveLocalFirstConnection(serverURLString: String, password: String) async -> Bool {
        await saveLocalFirstConnection(serverURLString: serverURLString) { normalized, targetFileID in
            try await self.localFirstStore.stageConnection(
                serverURLString: normalized,
                password: password,
                selectedFileID: targetFileID
            )
        }
    }

    func saveLocalFirstOpenIDConnection(
        serverURLString: String,
        browserSession: @escaping ActualOpenIDBrowserSession
    ) async -> Bool {
        await saveLocalFirstConnection(serverURLString: serverURLString) { normalized, targetFileID in
            try await self.localFirstStore.stageOpenIDConnection(
                serverURLString: normalized,
                selectedFileID: targetFileID,
                browserSession: browserSession
            )
        }
    }

    private func saveLocalFirstConnection(
        serverURLString: String,
        stage: (String, String?) async throws -> StagedLocalFirstConnection
    ) async -> Bool {
        guard let normalized = usableServerURL(serverURLString) else { return false }

        let previousServerURLString = settings.localFirstServerURLString
        let serverChanged = !previousServerURLString.isEmpty && previousServerURLString != normalized
        // A sync reset changes the budget's ID on the server, never its file ID.
        let targetFileID = serverChanged ? nil : settings.selectedLocalFirstFileID
        let recoveryIdentity = sessionRecovery.identity
        var activeIdentity = recoveryIdentity

        do {
            let staged = try await stage(normalized, targetFileID)
            guard sessionRecovery.isCurrent(recoveryIdentity) else { return false }
            // An open or reimport in flight owns the session and selection, even after its swap.
            let transitionOwnsSession = !serverChanged && budgetSessionTransitions.isTransitionInFlight
            let target = transitionOwnsSession ? nil
                : targetFileID.flatMap { fileID in staged.budgets.first { $0.localFirstFileID == fileID } }
            var canRestoreTargetBudget = false
            if let target {
                canRestoreTargetBudget = try await localFirstStore.validateCachedBudgetCanOpen(target)
                guard sessionRecovery.isCurrent(recoveryIdentity) else { return false }
            }

            try localFirstStore.commitConnection(staged)
            refreshCredentialAvailability()
            sessionRecovery.invalidate(keepingTransition: transitionOwnsSession)
            activeIdentity = sessionRecovery.identity
            settings.localFirstServerURLString = normalized
            budgets = AppBudgetList.unique(staged.budgets)
            if serverChanged {
                settings.pendingNewTransactionIDsByAccount = [:]
                forgetBackgroundSettingsForNewConnection()
                serverBudgetList.endConnection(in: &settings)
                localFirstStore.reset()
                localFirstStore.remoteFilesByFileID = staged.remoteFilesByFileID
                localFirstStore.cachedBudgets = staged.budgets
            }
            serverBudgetList.record(budgets, in: &settings)
            if serverChanged || (settings.selectedBudgetID != nil && !canRestoreTargetBudget && !transitionOwnsSession) {
                settings.selectBudget(nil)
                accountNavigationPath = []
                routeCoordinator.reset()
                selectedBudget = nil
                backgroundBudgetDidChange()
            }
            settingsStore.save(settings)

            if transitionOwnsSession {
                if budgetSessionTransitions.keepsShell { setupPhase = .ready }
            } else if canRestoreTargetBudget, let target, let targetBudgetID = settings.selectedBudgetID {
                if !localFirstStore.isOpen(budgetID: targetBudgetID) {
                    _ = try await localFirstStore.openCachedBudget(
                        target, expectedGeneration: localFirstStore.budgetSessionGeneration
                    )
                    guard sessionRecovery.isCurrent(activeIdentity) else { return false }
                }
                if localFirstStore.isOpen(budgetID: targetBudgetID) {
                    selectedBudget = AppSessionRecovery.localBudget(for: target, store: localFirstStore)
                    setupPhase = .ready
                } else {
                    selectedBudget = nil
                    setupPhase = .selectingBudget
                }
            } else {
                setupPhase = .selectingBudget
            }
            if requiresReauthentication {
                localFirstStore.clearLastSyncError()
            }
            requiresReauthentication = false
            if !transitionOwnsSession {
                connectionStatus = localFirstStore.syncStatus?.syncBlock == nil ? .online : .syncBlocked
            }
            lastErrorMessage = nil
            return true
        } catch where error.isCancellation {
            if sessionRecovery.isCurrent(activeIdentity) { lastErrorMessage = nil }
            return false
        } catch {
            guard sessionRecovery.isCurrent(activeIdentity) else { return false }
            lastErrorMessage = error.userFacingMessage
            if previousServerURLString.isEmpty && !hasSyncCredentials {
                connectionStatus = .offline
                setupPhase = .needsConnection
            }
            return false
        }
    }

    func disconnectAndEraseLocalData() async {
        do {
            beginErase()
            try await localFirstStore.eraseLocalData()
            finishErase()
        } catch {
            failErase(error)
        }
    }

    /// Launch-time variant used before any budget is open, so no commit can be
    /// in flight and the erase can stay synchronous.
    func disconnectAndEraseLocalDataBeforeFirstSession() {
        do {
            beginErase()
            try localFirstStore.eraseLocalDataBeforeFirstSession()
            finishErase()
        } catch {
            failErase(error)
        }
    }

    private func beginErase() {
        sessionRecovery.invalidate()
        budgetSessionTransitions.cancel()
        appSyncCoordinator.cancelRefresh()
        widgetSnapshotClearer()
    }

    private func failErase(_ error: any Error) {
        lastErrorMessage = error.userFacingMessage
        connectionStatus = .offline
    }

    private func finishErase() {
        refreshCredentialAvailability()
        settings.localFirstServerURLString = ""
        settings.fallbackServerURLString = ""
        localFirstStore.fallbackServerURLString = nil
        settings.selectBudget(nil)
        settings.pendingNewTransactionIDsByAccount = [:]
        settings.accountOrderByBudgetID = [:]
        settings.defaultAccountIDByBudgetID = [:]
        settings.categoryGroupExpansionByBudgetID = [:]
        updateApplicationBadge()
        forgetBackgroundSettingsForNewConnection()
        serverBudgetList.endConnection(in: &settings)
        settingsStore.save(settings)
        selectedBudget = nil
        budgets = []
        accountNavigationPath = []
        routeCoordinator.reset()
        setupPhase = .needsConnection
        connectionStatus = .offline
        lastErrorMessage = nil
        BackgroundTransactionRefreshCoordinator.shared.cancel()
    }

    var localFirstSyncStatus: LocalFirstSyncStatus? {
        settings.selectedBudgetID.flatMap(localFirstStore.syncStatus(budgetID:))
    }

    func beginForegroundSession() async {
        guard appSyncCoordinator.beginForegroundSession() else {
            return
        }
        syncReset.observe(self)
        launchWarmupCoordinator.beginForeground(appState: self)
        if !isDemoMode { refreshCredentialAvailability() }

        if setupPhase == .restoringBudget {
            await LaunchSignpost.measure(LaunchStage.cachedBudgetRestore) {
                await restoreSelectedBudgetForLaunch()
            }
        } else if sessionRecovery.state != .idle {
            await retryCredentialAccess()
        }
    }

    @discardableResult
    func budgetDidPresent(_ budgetID: String?) -> Task<Void, Never>? {
        guard let budgetID else {
            WidgetSnapshotCoordinator.shared.endFinancialPublication()
            launchWarmupCoordinator.endPresentation()
            return nil
        }
        guard setupPhase == .ready, settings.selectedBudgetID == budgetID,
              localFirstStore.isOpen(budgetID: budgetID) else { return nil }
        WidgetSnapshotCoordinator.shared.beginFinancialPublication()
        return launchWarmupCoordinator.present(budgetID: budgetID, appState: self)
    }

    func endForegroundSession() {
        syncDebugHistory.flush()
        launchWarmupCoordinator.endForeground()
        appSyncCoordinator.endForegroundSession()
        serverBudgetList.endForeground()
    }

    func refreshServerBudgetListQuietly() async {
        guard let budgetID = settings.selectedBudgetID else { return }
        await refreshServerBudgetList(.foreground, isCurrent: budgetRefreshScope(budgetID))
    }

    func refreshBudgetFromPull(budgetID: String, reload: @escaping @MainActor () async -> Void) async {
        let isCurrent = budgetRefreshScope(budgetID)
        await serverBudgetList.refreshFromPull(
            isCurrent: isCurrent,
            sync: { [self] in await refreshLocalFirstData(budgetID: budgetID) },
            reload: reload,
            discover: { [self] in await refreshServerBudgetList(.pullToRefresh, isCurrent: isCurrent) }
        )
    }

    /// Quiet discovery publishes the list and its saved copy together.
    private func refreshServerBudgetList(
        _ trigger: ServerBudgetListCoordinator.Trigger, isCurrent: @escaping @MainActor () -> Bool
    ) async {
        await serverBudgetList.refresh(
            trigger, serverURLString: settings.localFirstServerURLString, store: localFirstStore,
            isCurrent: { [self] in
                isCurrent() && setupPhase == .ready && !isDemoMode && hasSyncCredentials
                    && !budgetSessionTransitions.isTransitionInFlight
            }
        ) { [self] listed in
            budgets = listed
            serverBudgetList.record(listed, in: &settings)
            settingsStore.save(settings)
        }
    }

    private func budgetRefreshScope(_ budgetID: String) -> @MainActor () -> Bool {
        let identity = sessionRecovery.identity
        let generation = localFirstStore.budgetSessionGeneration
        let foreground = serverBudgetList.foregroundIdentity
        return { [self] in
            !Task.isCancelled && sessionRecovery.isCurrent(identity) && settings.selectedBudgetID == budgetID
                && localFirstStore.budgetSessionGeneration == generation && localFirstStore.isOpen(budgetID: budgetID)
                && serverBudgetList.foregroundIdentity == foreground
        }
    }

    @discardableResult
    func refreshLocalFirstData(budgetID: String, force: Bool = true) async -> Bool {
        guard localFirstStore.isOpen(budgetID: budgetID) else {
            return false
        }

        if isDemoMode {
            // Demo mode never syncs. Perform a local cache reload and report
            // success without flipping connection state or surfacing errors.
            _ = try? await localFirstStore.refresh(
                budgetID: budgetID,
                serverURLString: settings.localFirstServerURLString
            )
            return true
        }

        let result = await appSyncCoordinator.refresh(
            budgetID: budgetID,
            serverURLString: settings.localFirstServerURLString,
            force: force,
            store: localFirstStore,
            onStart: { [weak self] in
                self?.connectionStatus = .connecting
            },
            isBudgetCurrent: { [weak self] in
                guard let self else { return false }
                return self.settings.selectedBudgetID == budgetID
                    && self.localFirstStore.isOpen(budgetID: budgetID)
            }
        )
        switch result.outcome {
        case .succeeded:
            if result.shouldPublish {
                connectionStatus = .online
                lastErrorMessage = nil
                sessionRecovery.clear()
            }
            return true
        case .alreadyRequested:
            return true
        case .cancelledOrStale:
            return false
        case .failed(let message, let reason):
            if result.shouldPublish {
                lastErrorMessage = message
                connectionStatus = reason.connectionStatus
                syncReset.report(reason.syncBlock, budgetID: budgetID)
                if case .credentialUnavailable(let error) = reason {
                    sessionRecovery.noteFailure(error, hasOpenBudget: true)
                }
                if reason == .authenticationRequired {
                    requiresReauthentication = true
                }
            }
            return false
        }
    }

    func retryPendingLocalFirstSync() async {
        await localFirstStore.retryPendingLocalMessageFlush()
    }

    private func recordLocalFirstSyncDebugEvent(_ event: LocalFirstSyncDebugEvent) {
        syncDebugHistory.record(event, in: &settings.localFirstSyncDebug)
    }

    @discardableResult
    func reimportLocalFirstBudget(encryptionPassword: String? = nil) async -> BudgetOpenOutcome {
        guard let budget = selectedBudget else { return .superseded }
        return await budgetSessionTransitions.run(
            .reimport, budgetID: budget.syncID, keepsShell: canRestoreSelectedBudget
        ) { [self] in
            await reimportSelection(budget, encryptionPassword: encryptionPassword)
        } ?? .busy
    }

    private func reimportSelection(_ budget: ActualBudget, encryptionPassword: String?) async -> BudgetOpenOutcome {
        appSyncCoordinator.cancelRefresh()
        let previousStatus = connectionStatus
        connectionStatus = .connecting
        var failure: Error?
        switch await sessionRecovery.reimport(
            budget, serverURLString: settings.localFirstServerURLString,
            encryptionPassword: encryptionPassword, store: localFirstStore
        ) {
        case .succeeded(let reimported):
            if settings.selectedBudgetID != reimported.syncID { accountNavigationPath = [] }
            settings.selectBudget(reimported)
            selectedBudget = reimported
            budgets = budgets.map { $0.localFirstFileID == reimported.localFirstFileID ? reimported : $0 }
            serverBudgetList.record(budgets, in: &settings)
            settingsStore.save(settings)
            connectionStatus = .online
            lastErrorMessage = nil
            return .opened
        case .failed(let error): failure = error
        case .superseded: break
        }
        connectionStatus = sessionRecovery.statusAfterUnfinishedReimport(
            error: failure, current: connectionStatus, previous: previousStatus, store: localFirstStore
        )
        return failure.map(SyncResetCoordinator.outcome(after:)) ?? .superseded
    }

    /// Publishes a failed open and classifies it. A missing encryption
    /// password is a prompt, not an error banner.
    private func recordOpenFailure(_ error: Error) -> BudgetOpenOutcome {
        if case LocalFirstError.encryptedBudgetRequiresPassword = error {
            lastErrorMessage = nil
            return .needsEncryptionPassword
        }
        lastErrorMessage = error.userFacingMessage
        return .failed(message: lastErrorMessage)
    }

    @discardableResult
    func selectBudgetForCurrentBackend(
        _ requested: ActualBudget, encryptionPassword: String? = nil
    ) async -> BudgetOpenOutcome {
        let budget = AppSessionRecovery.localBudget(for: requested, store: localFirstStore)
        do {
            if encryptionPassword?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false,
               try localFirstStore.requiresEncryptionPasswordToOpen(budget) {
                lastErrorMessage = nil
                return .needsEncryptionPassword
            }
        } catch {
            sessionRecovery.noteFailure(error, hasOpenBudget: isReadyForMainTabs)
            return recordOpenFailure(error)
        }
        let keepsShell = settings.selectedBudgetID != budget.syncID && canRestoreSelectedBudget
        return await budgetSessionTransitions.run(.select, budgetID: budget.syncID, keepsShell: keepsShell) { [self] in
            await openSelection(budget, requested: requested, encryptionPassword: encryptionPassword)
        } ?? .busy
    }

    private var canRestoreSelectedBudget: Bool {
        setupPhase == .ready && selectedBudget?.syncID == settings.selectedBudgetID
            && settings.selectedBudgetID.map { localFirstStore.isOpen(budgetID: $0) } == true
    }

    /// The current budget stays open, with its caches and server, until the
    /// new one is open; a failed open leaves it as it was.
    private func openSelection(_ budget: ActualBudget, requested: ActualBudget, encryptionPassword: String?) async -> BudgetOpenOutcome {
        sessionRecovery.invalidate()
        let previousBudget = selectedBudget
        let previousStatus = connectionStatus
        let isChangingBudget = settings.selectedBudgetID != budget.syncID
        let canRestorePreviousBudget = isChangingBudget && canRestoreSelectedBudget
        // Only an open budget syncs before the open returns (`LocalFirstActualStore.openBudget`).
        let syncsBeforeReturn = localFirstStore.isOpen(budgetID: budget.syncID)

        connectionStatus = .connecting
        switch await sessionRecovery.openSelectedBudget(
            budget, serverURLString: settings.localFirstServerURLString,
            encryptionPassword: encryptionPassword, previousBudget: previousBudget,
            canRestorePreviousBudget: canRestorePreviousBudget, store: localFirstStore
        ) {
        case .opened(let opened):
            if requested.syncID != opened.syncID {
                budgets = budgets.map { $0.localFirstFileID == opened.localFirstFileID ? opened : $0 }
                serverBudgetList.record(budgets, in: &settings)
            }
            if isChangingBudget {
                appSyncCoordinator.cancelRefresh()
                accountNavigationPath = []
            }
            selectedBudget = opened
            settings.selectBudget(opened, replacing: requested)
            settingsStore.save(settings)
            if isChangingBudget { backgroundBudgetDidChange() }
            setupPhase = .ready
            let syncBlock = localFirstStore.syncStatus?.syncBlock
            (connectionStatus, lastErrorMessage) = sessionRecovery.openedBudgetStatus(
                keychain: keychain, syncBlock: syncBlock, synced: syncsBeforeReturn
            )
            syncReset.report(syncBlock, budgetID: opened.syncID)
            return .opened
        case .keptPreviousBudget(let error):
            let outcome = recordOpenFailure(error)
            sessionRecovery.noteFailure(error, hasOpenBudget: true)
            // The kept budget's status stands, unless a refresh of it published
            // one meanwhile or the credentials themselves failed.
            let credentialsFailed = error is KeychainReadError
                || (error as? ActualAPIError)?.isAuthenticationFailure == true
            if credentialsFailed {
                connectionStatus = .offline
            } else if connectionStatus == .connecting {
                connectionStatus = previousStatus
            }
            selectedBudget = previousBudget
            setupPhase = .ready
            return outcome
        case .failed(let error):
            let outcome = recordOpenFailure(error)
            sessionRecovery.noteFailure(error, hasOpenBudget: localFirstStore.hasOpenBudget)
            connectionStatus = .offline
            if settings.selectedBudgetID.map({ localFirstStore.isOpen(budgetID: $0) }) != true {
                setupPhase = .selectingBudget
            }
            return outcome
        case .superseded: return .superseded
        }
    }

    func beginReauthentication() {
        lastErrorMessage = nil
        // Leaving .ready tears down the settings host; drop its stale route state.
        routeCoordinator.reset()
        setupPhase = .needsConnection
    }

    func cancelReauthentication() {
        lastErrorMessage = nil
        setupPhase = sessionRecovery.phaseAfterCancelingReauthentication(
            selectedBudgetID: settings.selectedBudgetID, store: localFirstStore, keychain: keychain
        )
    }

    var canCancelReauthentication: Bool {
        settings.selectedBudgetID.map(localFirstStore.isOpen(budgetID:)) == true
    }

    /// Demo replaces the open session and the saved selection, so it is
    /// offered only on first connection, never while re-authenticating with a
    /// budget still open.
    var canEnterDemoMode: Bool {
        setupPhase == .needsConnection && !canCancelReauthentication
    }

    func updateAppSwitcherPrivacyMode(_ mode: AppSwitcherPrivacyMode) {
        settings.appSwitcherPrivacyMode = mode
        if mode != .always {
            isAppSwitcherCoverSuppressedForSystemUI = false
        }
        settingsStore.save(settings)
    }

    func beginAppInitiatedSystemUIPresentation() {
        guard settings.appSwitcherPrivacyMode == .always else {
            return
        }
        isAppSwitcherCoverSuppressedForSystemUI = true
    }

    func clearAppInitiatedSystemUIPresentationSuppression() {
        isAppSwitcherCoverSuppressedForSystemUI = false
    }

    private func restoreSelectedBudgetForLaunch() async {
        let identity = sessionRecovery.identity
        switch await sessionRecovery.restoreForLaunch(
            settings: settings, keychain: keychain, store: localFirstStore, isDemoMode: isDemoMode
        ) {
        case .opened(let budget, let status):
            selectedBudget = budget
            budgets = serverBudgetList.launchBudgets(opened: budget, settings: settings)
            setupPhase = .ready
            LaunchSignpost.event(LaunchStage.setupReady)
            connectionStatus = status
            lastErrorMessage = sessionRecovery.message
        case .discovered(let discovery):
            await presentDiscoveredBudgets(discovery, identity: identity)
        case .blocked(let error):
            setupPhase = .credentialUnavailable
            lastErrorMessage = error.localizedDescription
        case .needsConnection:
            setupPhase = .needsConnection
            connectionStatus = .offline
        case .failed(let error):
            lastErrorMessage = error.userFacingMessage
            connectionStatus = .offline
            setupPhase = settings.selectedBudgetID == nil ? .needsConnection : .selectingBudget
        case .superseded: break
        }
    }

    func loadBudgets() async throws {
        let discoveryIdentity = sessionRecovery.identity
        do {
            let discovery = try await sessionRecovery.discoverBudgets(settings: settings, store: localFirstStore)
            guard sessionRecovery.isCurrent(discoveryIdentity) else { throw CancellationError() }
            await presentDiscoveredBudgets(discovery, identity: discoveryIdentity)
        } catch {
            guard sessionRecovery.isCurrent(discoveryIdentity) else { throw error }
            if error.isCancellation { throw error }
            lastErrorMessage = error.userFacingMessage
            connectionStatus = .offline
            if let phase = sessionRecovery.discoveryFailure(
                error, hasOpenBudget: isReadyForMainTabs, hasSelection: settings.selectedBudgetID != nil
            ) { setupPhase = phase }
            if (error as? ActualAPIError)?.isAuthenticationFailure == true {
                requiresReauthentication = true
            }
            throw error
        }
    }

    private func presentDiscoveredBudgets(
        _ discovery: AppSessionRecovery.BudgetDiscovery,
        identity: Int
    ) async {
        guard !Task.isCancelled, sessionRecovery.isCurrent(identity) else { return }
        budgets = discovery.budgets
        if let opened = discovery.selectedBudget, discovery.selectedIsOpen, opened.syncID != settings.selectedBudgetID {
            settings.selectBudget(opened)
        }
        serverBudgetList.record(budgets, in: &settings)
        settingsStore.save(settings)
        if budgets.count == 1, let budget = budgets.first, settings.selectedBudgetID == nil {
            _ = await selectBudgetForCurrentBackend(budget)
        } else if let budget = discovery.selectedBudget, discovery.selectedIsOpen {
            selectedBudget = budget
            setupPhase = .ready
            (connectionStatus, lastErrorMessage) = sessionRecovery.openedBudgetStatus(
                keychain: keychain, syncBlock: localFirstStore.syncStatus?.syncBlock,
                synced: !discovery.openedSelection
            )
        } else if !isReadyForMainTabs {
            // An open budget stays when the list lacks its ID: its sync was
            // reset, or it was deleted on the server.
            if let budget = discovery.selectedBudget { selectedBudget = budget }
            connectionStatus = .online
            setupPhase = .selectingBudget
        }
    }
}
