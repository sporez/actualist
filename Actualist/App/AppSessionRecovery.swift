import Foundation
import Observation

/// The launch restoration operation owns its cancellation identity and access
/// state. It never keeps credential bytes; the store re-reads Keychain at use.
@MainActor
@Observable
final class AppSessionRecovery {
    enum State: Equatable {
        case idle
        case localOnly(KeychainReadError)
        case blocked(KeychainReadError)
    }

    enum CredentialAvailability: Equatable {
        case available
        case absent
        case unavailable(KeychainReadError)
    }

    enum RetryAction {
        case unavailable(String)
        case needsConnection
        case refresh
        case restore
        case discover
    }

    func retry(keychain: KeychainStore, hasOpenBudget: Bool, hasSelection: Bool) -> RetryAction {
        let availability = refreshCredentialAvailability(keychain: keychain)
        invalidate()
        switch availability {
        case .unavailable(let error):
            noteFailure(error, hasOpenBudget: hasOpenBudget)
            return .unavailable(error.localizedDescription)
        case .absent:
            clear()
            return .needsConnection
        case .available:
            clear()
            if hasOpenBudget { return .refresh }
            return hasSelection ? .restore : .discover
        }
    }

    /// Last observed availability, safe to read from a SwiftUI `body`. It holds
    /// the classification only (never credential bytes) and is refreshed at
    /// lifecycle points, so views never touch Keychain. `.unavailable` is kept
    /// distinct from `.absent`.
    private(set) var cachedCredentialAvailability: CredentialAvailability?

    @discardableResult
    func refreshCredentialAvailability(keychain: KeychainStore) -> CredentialAvailability {
        let availability = Self.credentialAvailability(keychain: keychain)
        if cachedCredentialAvailability != availability { cachedCredentialAvailability = availability }
        return availability
    }

    static func credentialAvailability(keychain: KeychainStore) -> CredentialAvailability {
        do {
            return try keychain.readActualSyncToken() == nil ? .absent : .available
        } catch let error as KeychainReadError {
            return .unavailable(error)
        } catch {
            return .unavailable(.unreadable)
        }
    }

    func initialSession(settings: AppSettings, keychain: KeychainStore) -> (SetupPhase, ServerConnectionStatus) {
        if DemoBudget.isReservedFileID(settings.selectedLocalFirstFileID) {
            cachedCredentialAvailability = .absent
            return (.restoringBudget, .offline)
        }
        let availability = refreshCredentialAvailability(keychain: keychain)
        if settings.selectedBudgetID != nil, settings.selectedLocalFirstFileID != nil {
            return (.restoringBudget, availability == .available ? .connecting : .offline)
        }
        if case .unavailable(let error) = availability, !settings.localFirstServerURLString.isEmpty {
            noteFailure(error, hasOpenBudget: false)
            return (.credentialUnavailable, .offline)
        }
        if settings.localFirstServerURLString.isEmpty || availability == .absent {
            return (.needsConnection, .offline)
        }
        return (.selectingBudget, .online)
    }

    func phaseAfterCancelingReauthentication(
        selectedBudgetID: String?, store: LocalFirstActualStore, keychain: KeychainStore
    ) -> SetupPhase {
        if let selectedBudgetID, store.isOpen(budgetID: selectedBudgetID) { return .ready }
        switch refreshCredentialAvailability(keychain: keychain) {
        case .available: return .selectingBudget
        case .absent: return .needsConnection
        case .unavailable(let error):
            noteFailure(error, hasOpenBudget: false)
            return .credentialUnavailable
        }
    }

    var message: String? {
        switch state {
        case .idle: nil
        case .blocked(let error), .localOnly(let error): error.localizedDescription
        }
    }

    func requireDiscoveryCredentials(settings: AppSettings, keychain: KeychainStore) throws {
        guard !settings.localFirstServerURLString.isEmpty else { throw LocalFirstError.missingServerURL }
        switch refreshCredentialAvailability(keychain: keychain) {
        case .available: break
        case .absent: throw LocalFirstError.missingSyncToken
        case .unavailable(let error):
            noteFailure(error, hasOpenBudget: false)
            throw error
        }
    }

    func restoredStatus(isDemoMode: Bool, keychain: KeychainStore) -> ServerConnectionStatus {
        if isDemoMode { return .offline }
        switch refreshCredentialAvailability(keychain: keychain) {
        case .available: return .connecting
        case .absent: return .offline
        case .unavailable(let error):
            noteFailure(error, hasOpenBudget: true)
            return .offline
        }
    }

    func blockedError(keychain: KeychainStore) -> KeychainReadError? {
        if case .blocked(let error) = state { return error }
        if case .unavailable(let error) = refreshCredentialAvailability(keychain: keychain) {
            noteFailure(error, hasOpenBudget: false)
            return error
        }
        return nil
    }

    /// `synced` is false for a budget that opened without a sync: it stays
    /// connecting until the sync that follows its presentation, unless its
    /// block is already known.
    func openedBudgetStatus(
        keychain: KeychainStore,
        syncBlock: BudgetSyncBlock?,
        synced: Bool
    ) -> (ServerConnectionStatus, String?) {
        switch refreshCredentialAvailability(keychain: keychain) {
        case .available:
            clear()
            if syncBlock != nil { return (.syncBlocked, nil) }
            return (synced ? .online : .connecting, nil)
        case .absent:
            return (.offline, nil)
        case .unavailable(let error):
            noteFailure(error, hasOpenBudget: true)
            return (.offline, error.localizedDescription)
        }
    }

    enum Outcome {
        case opened(ActualBudget)
        case missingCache
        case failed(Error)
        case superseded
    }

    enum LaunchOutcome {
        case opened(ActualBudget, ServerConnectionStatus)
        case discovered(BudgetDiscovery)
        case blocked(KeychainReadError)
        case needsConnection
        case failed(Error)
        case superseded
    }

    enum SelectionOutcome {
        case opened(ActualBudget)
        /// The open failed and the budget open before it is open now: it was
        /// never closed, or a cancellation after the swap put it back.
        case keptPreviousBudget(Error)
        case failed(Error)
        case superseded
    }

    enum ReimportOutcome {
        /// The budget as the store opened it, with its ID after the download.
        case succeeded(ActualBudget)
        case failed(Error)
        case superseded
    }

    /// A budget of the server's list under the ID of its copy on this device.
    /// A sync reset gives the server's file a new group ID, or none until its
    /// upload, while the copy keeps the one it was downloaded with. Without a
    /// copy the server's entry is returned unchanged.
    static func localBudget(for budget: ActualBudget, store: LocalFirstActualStore) -> ActualBudget {
        guard let fileID = budget.localFirstFileID,
              store.fileManager.importedDatabaseExists(fileID: fileID),
              let metadata = try? store.fileManager.loadMetadata(fileID: fileID) else { return budget }
        return ActualBudget(
            budgetID: budget.budgetID, cloudFileId: budget.cloudFileId, groupId: metadata.groupID,
            name: budget.name, state: budget.state
        )
    }

    func reimport(
        _ budget: ActualBudget,
        serverURLString: String,
        encryptionPassword: String?,
        store: LocalFirstActualStore
    ) async -> ReimportOutcome {
        let identity = sessionGeneration.current
        do {
            let reimported = try await store.reimportBudget(
                budget, serverURLString: serverURLString, encryptionPassword: encryptionPassword
            )
            // The download is committed, so a late cancellation or a new sign-in
            // to the same server does not undo it. A teardown closed the budget.
            return store.isOpen(budgetID: reimported.syncID) ? .succeeded(reimported) : .superseded
        } catch {
            guard sessionGeneration.isCurrent(identity, requiringNotCancelled: false), !error.isCancellation else { return .superseded }
            noteFailure(error, hasOpenBudget: store.isOpen(budgetID: budget.syncID))
            return .failed(error)
        }
    }

    /// The connection status after a reimport that kept the old copy: the one
    /// from before it started, unless another operation published one meanwhile.
    func statusAfterUnfinishedReimport(
        error: Error?,
        current: ServerConnectionStatus,
        previous: ServerConnectionStatus,
        store: LocalFirstActualStore
    ) -> ServerConnectionStatus {
        if let error, BudgetSyncBlock(error) != nil { return .syncBlocked }
        guard current == .connecting else { return current }
        guard store.hasOpenBudget else { return .offline }
        // The reimport cancelled the refresh that was still connecting.
        guard previous == .connecting else { return previous }
        return store.syncStatus?.syncBlock == nil ? .online : .syncBlocked
    }

    private(set) var state: State = .idle
    @ObservationIgnored let transitions = BudgetSessionTransitionCoordinator()
    @ObservationIgnored private var generation = OperationGeneration()
    /// What an open or reimport checks after its await. It moves with
    /// `generation`, except for a sign-in that leaves the session to them.
    @ObservationIgnored private var sessionGeneration = OperationGeneration()
    @ObservationIgnored private var discoveryTask: Task<BudgetDiscovery, Error>?
    /// Callers currently awaiting `discoveryTask`. The shared task is cancelled
    /// when the last one is cancelled, not when only one of several joiners is.
    @ObservationIgnored private var discoveryCallers: Set<UUID> = []

    var identity: Int { generation.current }
    func isCurrent(_ identity: Int) -> Bool { generation.isCurrent(identity, requiringNotCancelled: false) }

    /// `keepingTransition` is a sign-in to the same server while a transition
    /// owns the session: earlier sign-ins, discoveries and restores go stale,
    /// and the open or reimport in flight still publishes its outcome.
    func invalidate(keepingTransition: Bool = false) {
        generation.begin()
        if !keepingTransition { sessionGeneration.begin() }
        discoveryTask?.cancel()
        discoveryTask = nil
        state = .idle
    }

    func noteFailure(_ error: KeychainReadError, hasOpenBudget: Bool) {
        state = hasOpenBudget ? .localOnly(error) : .blocked(error)
    }

    func noteFailure(_ error: Error, hasOpenBudget: Bool) {
        if let accessError = error as? KeychainReadError {
            noteFailure(accessError, hasOpenBudget: hasOpenBudget)
        }
    }

    func clear() { state = .idle }

    func restore(settings: AppSettings, store: LocalFirstActualStore) async -> Outcome {
        let identity = generation.current
        guard let selectedBudgetID = settings.selectedBudgetID,
              let budget = ActualBudget.reconstructedFromSettings(settings) else { return .missingCache }
        // Reopening would cancel a background pull or Shortcut on this budget.
        if store.isOpen(budgetID: selectedBudgetID) { return .opened(budget) }
        do {
            let opened = try await store.openCachedBudget(budget, expectedGeneration: store.budgetSessionGeneration)
            guard generation.isCurrent(identity, requiringNotCancelled: true) else { return .superseded }
            guard opened else { return .missingCache }
            guard store.isOpen(budgetID: selectedBudgetID) else {
                store.reset()
                return .missingCache
            }
            return .opened(budget)
        } catch {
            guard generation.isCurrent(identity, requiringNotCancelled: true) else { return .superseded }
            // A store generation change with this identity unchanged means
            // another session change won; it owns the outcome.
            if error.isCancellation {
                return store.isOpen(budgetID: selectedBudgetID) ? .opened(budget) : .superseded
            }
            if let keychainError = error as? KeychainReadError {
                noteFailure(keychainError, hasOpenBudget: false)
            }
            return .failed(error)
        }
    }

    func restoreForLaunch(
        settings: AppSettings,
        keychain: KeychainStore,
        store: LocalFirstActualStore,
        isDemoMode: Bool
    ) async -> LaunchOutcome {
        let restore: @MainActor () async -> LaunchOutcome = { [self] in
            await performLaunchRestore(settings: settings, keychain: keychain, store: store, isDemoMode: isDemoMode)
        }
        guard let budgetID = settings.selectedBudgetID else { return await restore() }
        return await transitions.run(.restore, budgetID: budgetID, operation: restore) ?? .superseded
    }

    private func performLaunchRestore(
        settings: AppSettings,
        keychain: KeychainStore,
        store: LocalFirstActualStore,
        isDemoMode: Bool
    ) async -> LaunchOutcome {
        let identity = generation.current
        let status = restoredStatus(isDemoMode: isDemoMode, keychain: keychain)
        switch await restore(settings: settings, store: store) {
        case .opened(let budget):
            guard generation.isCurrent(identity, requiringNotCancelled: true) else { return .superseded }
            return .opened(budget, status)
        case .superseded: return .superseded
        case .missingCache, .failed: break
        }
        guard generation.isCurrent(identity, requiringNotCancelled: true) else { return .superseded }
        if isDemoMode { return .needsConnection }
        if let error = blockedError(keychain: keychain) { return .blocked(error) }

        do {
            let discovery = try await discoverBudgets(settings: settings, store: store)
            guard generation.isCurrent(identity, requiringNotCancelled: true) else { return .superseded }
            return .discovered(discovery)
        } catch {
            guard generation.isCurrent(identity, requiringNotCancelled: true), !error.isCancellation else { return .superseded }
            switch await restore(settings: settings, store: store) {
            case .opened(let budget):
                guard generation.isCurrent(identity, requiringNotCancelled: false) else { return .superseded }
                return .opened(budget, .offline)
            case .superseded: return .superseded
            case .missingCache, .failed: break
            }
            guard generation.isCurrent(identity, requiringNotCancelled: false) else { return .superseded }
            if let blocked = blockedError(keychain: keychain) { return .blocked(blocked) }
            if case .absent = refreshCredentialAvailability(keychain: keychain) { return .needsConnection }
            return .failed(error)
        }
    }

    func openSelectedBudget(
        _ budget: ActualBudget,
        serverURLString: String,
        encryptionPassword: String?,
        previousBudget: ActualBudget?,
        canRestorePreviousBudget: Bool,
        store: LocalFirstActualStore
    ) async -> SelectionOutcome {
        let identity = sessionGeneration.current
        do {
            let opened = try await store.openBudget(
                budget, serverURLString: serverURLString, encryptionPassword: encryptionPassword
            )
            guard sessionGeneration.isCurrent(identity, requiringNotCancelled: true) else { return .superseded }
            guard store.isOpen(budgetID: opened.syncID) else { throw LocalFirstError.budgetNotOpened }
            return .opened(opened)
        } catch {
            guard sessionGeneration.isCurrent(identity, requiringNotCancelled: false) else { return .superseded }
            // A cancellation that did not come from a teardown (sign-out and
            // erase invalidate this identity) is the picker's stall watchdog or
            // a replaced open.
            let cancelled = Task.isCancelled || error.isCancellation
            if canRestorePreviousBudget, let previousBudget {
                // The store replaces the open budget only once the new copy is
                // open, so a failed download or open leaves it as it was.
                if store.isOpen(budgetID: previousBudget.syncID) { return .keptPreviousBudget(error) }
                // A cancellation after the swap: put the previous budget back
                // instead of leaving the cancelled one, or none, open.
                store.closeOpenBudget()
                // An unstructured task is not cancelled with this one, so the
                // restore can run to completion after a cancelled open.
                let restored = await Task { @MainActor in
                    guard (try? await store.openCachedBudget(
                        previousBudget, expectedGeneration: store.budgetSessionGeneration
                    )) == true else { return false }
                    store.openedServerURLString = serverURLString
                    await store.budgetLaunch.warmLaunchCaches(budgetID: previousBudget.syncID)
                    return true
                }.value
                guard sessionGeneration.isCurrent(identity, requiringNotCancelled: false) else { return .superseded }
                if restored { return .keptPreviousBudget(error) }
            }
            return cancelled ? .superseded : .failed(error)
        }
    }

    func discoveryFailure(_ error: Error, hasOpenBudget: Bool, hasSelection: Bool) -> SetupPhase? {
        if let accessError = error as? KeychainReadError {
            noteFailure(accessError, hasOpenBudget: hasOpenBudget)
            return hasOpenBudget ? nil : .credentialUnavailable
        }
        if (error as? LocalFirstError) == .missingSyncToken
            || (error as? LocalFirstError) == .missingServerURL
            || !hasSelection { return .needsConnection }
        return nil
    }

    struct BudgetDiscovery {
        let budgets: [ActualBudget]
        let selectedBudget: ActualBudget?
        let selectedIsOpen: Bool
        /// The discovery opened the selected budget, which has not synced yet.
        let openedSelection: Bool
    }

    func discoverBudgets(settings: AppSettings, store: LocalFirstActualStore) async throws -> BudgetDiscovery {
        let identity = generation.current
        if let discoveryTask {
            let result = try await awaitDiscovery(discoveryTask)
            try Task.checkCancellation()
            guard generation.isCurrent(identity, requiringNotCancelled: false) else { throw CancellationError() }
            return result
        }
        let task = Task {
            try requireDiscoveryCredentials(settings: settings, keychain: store.keychain)
            return try await performDiscovery(settings: settings, store: store)
        }
        discoveryTask = task
        defer { if generation.isCurrent(identity, requiringNotCancelled: false) { discoveryTask = nil } }
        let result = try await awaitDiscovery(task)
        try Task.checkCancellation()
        guard generation.isCurrent(identity, requiringNotCancelled: false) else { throw CancellationError() }
        return result
    }

    private func awaitDiscovery(_ task: Task<BudgetDiscovery, Error>) async throws -> BudgetDiscovery {
        let caller = UUID()
        discoveryCallers.insert(caller)
        defer { discoveryCallers.remove(caller) }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            Task { @MainActor in self.discoveryCallerCancelled(caller, task: task) }
        }
    }

    private func discoveryCallerCancelled(_ caller: UUID, task: Task<BudgetDiscovery, Error>) {
        guard discoveryCallers.remove(caller) != nil, discoveryCallers.isEmpty else { return }
        task.cancel()
    }

    private func performDiscovery(settings: AppSettings, store: LocalFirstActualStore) async throws -> BudgetDiscovery {
        let identity = generation.current
        var budgets = AppBudgetList.unique(
            try await store.loadBudgets(serverURLString: settings.localFirstServerURLString)
        )
        try Task.checkCancellation()
        guard generation.isCurrent(identity, requiringNotCancelled: false) else { throw CancellationError() }
        guard let selectedBudgetID = settings.selectedBudgetID,
              var selected = budgets.first(where: { $0.syncID == selectedBudgetID }) else {
            return BudgetDiscovery(budgets: budgets, selectedBudget: nil, selectedIsOpen: false, openedSelection: false)
        }
        let wasOpen = store.isOpen(budgetID: selectedBudgetID)
        if !wasOpen {
            // Refused while another transition is in flight: the picker then
            // shows the selection as not open.
            if let opened = try await transitions.runThrowing(.discovery, budgetID: selectedBudgetID, operation: { [selected] in
                try await store.openBudget(selected, serverURLString: settings.localFirstServerURLString)
            }) {
                selected = opened
                budgets = budgets.map { $0.syncID == selectedBudgetID ? opened : $0 }
            }
        }
        try Task.checkCancellation()
        guard generation.isCurrent(identity, requiringNotCancelled: false) else { throw CancellationError() }
        let selectedIsOpen = store.isOpen(budgetID: selected.syncID)
        return BudgetDiscovery(
            budgets: budgets,
            selectedBudget: selected,
            selectedIsOpen: selectedIsOpen,
            openedSelection: selectedIsOpen && !wasOpen
        )
    }
}
