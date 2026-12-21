import Foundation

/// Owns post-presentation work for one foreground app session.
///
/// Restoration marks the foreground session active; the Budget host separately
/// reports presentation. Enrichment starts only when both facts are true. The
/// completed task remains the session's deduplication token, while backgrounding
/// or replacing the presented budget cancels it deliberately. The work belongs
/// to one open copy of the budget: going back to a budget opens a new copy,
/// which warms and syncs again.
@MainActor
final class LaunchWarmupCoordinator {
    private struct PresentedCopy: Equatable {
        let budgetID: String
        /// The store session that opened it (`budgetSessionGeneration`).
        let session: Int

        @MainActor func isCurrent(in appState: AppState) -> Bool {
            appState.setupPhase == .ready
                && appState.settings.selectedBudgetID == budgetID
                && appState.localFirstStore.isOpen(budgetID: budgetID)
                && appState.localFirstStore.budgetSessionGeneration == session
        }
    }

    private var isForeground = false
    private var presented: PresentedCopy?
    private var active: PresentedCopy?
    private var task: Task<Void, Never>?

    @discardableResult
    func beginForeground(appState: AppState) -> Task<Void, Never>? {
        isForeground = true
        return startIfReady(appState: appState)
    }

    @discardableResult
    func present(budgetID: String, appState: AppState) -> Task<Void, Never>? {
        let copy = PresentedCopy(budgetID: budgetID, session: appState.localFirstStore.budgetSessionGeneration)
        appState.routeCoordinator.notificationBudgetOpened(budgetID: budgetID, generation: copy.session)
        if presented != copy {
            task?.cancel()
            task = nil
            active = nil
        }
        presented = copy
        return startIfReady(appState: appState)
    }
    func endPresentation() {
        presented = nil
        task?.cancel()
        task = nil
        active = nil
    }

    func endForeground() {
        isForeground = false
        task?.cancel()
        task = nil
        active = nil
    }

    private func startIfReady(appState: AppState) -> Task<Void, Never>? {
        guard isForeground, let presented else { return nil }
        if active == presented {
            return task
        }
        task?.cancel()
        active = presented
        let task = Task { [weak appState] in
            guard let appState, !Task.isCancelled else { return }
            await run(presented, appState: appState)
        }
        self.task = task
        return task
    }

    private func run(_ copy: PresentedCopy, appState: AppState) async {
        guard copy.isCurrent(in: appState) else { return }

        async let notificationPreparation: Void = LaunchSignpost.measure(
            LaunchStage.notificationPreparation
        ) {
            await appState.prepareBackgroundTransactionNotifications()
        }

        await appState.localFirstStore.budgetLaunch.warmLaunchCaches(budgetID: copy.budgetID)
        guard !Task.isCancelled, copy.isCurrent(in: appState) else {
            _ = await notificationPreparation
            return
        }
        // Also the first sync of a budget opened from this device, which
        // flushes its unsent changes.
        let synced = await LaunchSignpost.measure(LaunchStage.foregroundSync) {
            await appState.refreshLocalFirstData(budgetID: copy.budgetID, force: false)
        }
        // The server answered, also when it refused this copy: a budget whose
        // sync was reset finds its new entry in the list.
        let reachedServer = synced || appState.localFirstStore.syncStatus?.syncBlock != nil
        if reachedServer, !Task.isCancelled, copy.isCurrent(in: appState) {
            await appState.refreshServerBudgetListQuietly()
        }
        _ = await notificationPreparation
    }
}
