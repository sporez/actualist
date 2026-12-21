import Foundation

/// The server's budget list as this device last received it. It is saved
/// with the settings (`AppSettings.serverBudgetList`) for the server it came
/// from, so a launch that opens the copy on this device, offline or before
/// any list loads, still knows every budget. Budget folders on disk are never
/// listed instead: a server change leaves them, and their metadata names no
/// server. The list refreshes quietly on foreground and on Budget pull to
/// refresh. A failure publishes nothing and leaves the current screen open.
@MainActor
final class ServerBudgetListCoordinator {
    enum Trigger: Equatable {
        case foreground, pullToRefresh
    }

    /// Moves whenever a list is saved or cleared. A quiet refresh still
    /// loading then saves nothing: a newer list came in, or the connection
    /// ended, even when the same server and budget IDs come back.
    private var listGeneration = OperationGeneration()
    private var foregroundGeneration = OperationGeneration()
    private var refreshedThisForeground = false
    private var activeRefresh: Task<Void, Never>?

    var foregroundIdentity: Int { foregroundGeneration.current }

    /// The budgets to offer after a launch opened `opened` from this device.
    /// A copy whose sync was reset matches its entry by file ID.
    func launchBudgets(opened: ActualBudget, settings: AppSettings) -> [ActualBudget] {
        guard let saved = settings.serverBudgetList, !settings.localFirstServerURLString.isEmpty,
              saved.serverURLString == settings.localFirstServerURLString else { return [opened] }
        let fileID = opened.localFirstFileID
        let listed = saved.budgets.contains { budget in
            budget.syncID == opened.syncID || (fileID != nil && budget.localFirstFileID == fileID)
        }
        return listed ? saved.budgets : AppBudgetList.unique([opened] + saved.budgets)
    }

    func record(_ budgets: [ActualBudget], in settings: inout AppSettings) {
        listGeneration.begin()
        settings.serverBudgetList = SavedServerBudgetList(
            serverURLString: settings.localFirstServerURLString, budgets: AppBudgetList.unique(budgets)
        )
    }

    /// A server change, erase or demo.
    func endConnection(in settings: inout AppSettings) {
        listGeneration.begin()
        settings.serverBudgetList = nil
    }

    func endForeground() {
        foregroundGeneration.begin()
        refreshedThisForeground = false
        activeRefresh?.cancel()
    }

    /// SwiftUI can cancel the gesture while sync is still running. Once
    /// accepted, the pull belongs to its opening and foreground session.
    func refreshFromPull(
        isCurrent: @escaping @MainActor () -> Bool,
        sync: @escaping @MainActor () async -> Bool,
        reload: @escaping @MainActor () async -> Void,
        discover: @escaping @MainActor () async -> Void
    ) async {
        guard isCurrent() else { return }
        await Task { @MainActor in
            guard isCurrent() else { return }
            let synced = await sync()
            guard isCurrent() else { return }
            await reload()
            if synced, isCurrent() { await discover() }
        }.value
    }

    /// Serialize quiet reads through publication because each also updates
    /// the store's list. A pull waits for an older read and fetches again.
    func refresh(
        _ trigger: Trigger, serverURLString: String, store: LocalFirstActualStore,
        isCurrent: @escaping @MainActor () -> Bool, publish: @escaping @MainActor ([ActualBudget]) -> Void
    ) async {
        @MainActor func canRefresh() -> Bool {
            !Task.isCancelled && (trigger == .pullToRefresh || !refreshedThisForeground) && isCurrent()
        }
        while let activeRefresh, canRefresh() {
            await activeRefresh.value
        }
        guard canRefresh() else { return }

        let generation = listGeneration.current
        let task = Task { @MainActor in
            defer { activeRefresh = nil }
            guard canRefresh(),
                  let listed = try? await store.loadBudgets(serverURLString: serverURLString, supersedesDiscovery: false),
                  listGeneration.isCurrent(generation, requiringNotCancelled: true), canRefresh() else { return }
            refreshedThisForeground = true
            publish(AppBudgetList.unique(listed))
        }
        activeRefresh = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }
}
