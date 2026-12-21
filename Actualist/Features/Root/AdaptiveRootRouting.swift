import Foundation

/// Root activation reveals a feature without consuming its payload.
enum AdaptiveRootRouting {
    static func destination(for route: AppRoute, accounts: [ActualAccount]) -> AdaptiveRootDestination? {
        switch route {
        case .tab(let tab): AdaptiveRootDestination(tab: tab)
        case .account(let id): accounts.first { $0.id == id }.map(AdaptiveRootDestination.account)
        case .category, .uncategorized, .history: .budget
        case .spendingSearch: .spending
        case .settings: .settings
        case .newTransaction, .sharedTransaction: nil
        }
    }

    @MainActor
    static func activate(_ destination: AdaptiveRootDestination, using appState: AppState, mode: AdaptiveRootPresentationMode = .compact) {
        if destination != .spending { appState.routeCoordinator.finishNotification() }
        if let tab = destination.appTab { appState.selectedTab = tab }
        switch destination {
        case .accounts: appState.accountNavigationPath = []
        case .account(let account) where mode == .compact: appState.accountNavigationPath = [account]
        default: break
        }
    }

    /// Carries the open screen into the layout that has just been presented and
    /// returns its selection. Settings is a cover in the compact layout and a
    /// sidebar selection in the wide one; its pages stay in `settingsPath`.
    ///
    /// Call this when a layout is presented, never when the window width changes:
    /// iPhone Duo lays the app out at the other width for its snapshots each time
    /// it goes to the background, without presenting the other layout.
    @MainActor
    static func selectionAfterPresenting(
        _ mode: AdaptiveRootPresentationMode,
        from selection: AdaptiveRootDestination?,
        using appState: AppState
    ) -> AdaptiveRootDestination {
        var current = selection
        switch mode {
        case .compact:
            if selection == .settings { appState.routeCoordinator.presentSettings() }
        case .sidebar:
            if appState.routeCoordinator.settingsHostRemoved() { current = .settings }
        }
        return AdaptiveRootTransition.selection(
            for: mode,
            appTab: appState.selectedTab,
            preserving: current,
            accountPath: appState.accountNavigationPath
        )
    }

    @MainActor
    static func applyPending(using appState: AppState, accounts: [ActualAccount], mode: AdaptiveRootPresentationMode = .compact) -> AdaptiveRootDestination? {
        guard let route = appState.routeCoordinator.pendingRoute,
              let destination = destination(for: route, accounts: accounts) else { return nil }
        activate(destination, using: appState, mode: mode)
        switch route {
        case .tab, .account, .settings:
            _ = appState.routeCoordinator.consume(if: { $0 == route })
        default: break
        }
        return destination
    }
}
