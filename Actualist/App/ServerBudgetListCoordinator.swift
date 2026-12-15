import Foundation

/// The server's budget list as this device last received it. It is saved
/// with the settings (`AppSettings.serverBudgetList`) for the server it came
/// from, so a launch that opens the copy on this device, offline or before
/// any list loads, still knows every budget. Budget folders on disk are never
/// listed instead: a server change leaves them, and their metadata names no
/// server. Each foreground session refreshes the list once, quietly: a
/// failure publishes nothing and nothing opens or changes screen.
@MainActor
final class ServerBudgetListCoordinator {
    /// Moves whenever a list is saved or cleared. A quiet refresh still
    /// loading then saves nothing: a newer list came in, or the connection
    /// ended, even when the same server and budget IDs come back.
    private var listGeneration = OperationGeneration()
    private var refreshedThisForeground = false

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
        refreshedThisForeground = false
    }

    /// The server's list, once per foreground session; nil when it already
    /// loaded, failed, or a newer list or another connection came meanwhile.
    /// It leaves a discovery in flight alone (`loadBudgets(supersedesDiscovery:)`).
    func refreshOnce(serverURLString: String, store: LocalFirstActualStore) async -> [ActualBudget]? {
        guard !refreshedThisForeground else { return nil }
        let generation = listGeneration.current
        guard let budgets = try? await store.loadBudgets(serverURLString: serverURLString, supersedesDiscovery: false),
              listGeneration.isCurrent(generation, requiringNotCancelled: true) else { return nil }
        refreshedThisForeground = true
        return AppBudgetList.unique(budgets)
    }
}
