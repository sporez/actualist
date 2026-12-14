import Foundation
import Testing
@testable import Actualist

@MainActor
struct AdaptiveRootRoutingTests {
    @Test func budgetPayloadActivatesEvenWhenBudgetTabIsAlreadySelected() throws {
        let defaults = try #require(UserDefaults(suiteName: "ActualistTests.\(UUID())"))
        let state = AppState(settingsStore: AppSettingsStore(defaults: defaults))
        state.selectedTab = .budget
        for route in [AppRoute.category(id: "groceries", month: "2026-07"), .uncategorized(month: "2026-07"), .history] {
            state.routeCoordinator.enqueue(route)
            #expect(AdaptiveRootRouting.applyPending(using: state, accounts: []) == .budget)
            #expect(state.routeCoordinator.pendingRoute == route)
        }
    }

    @Test func overviewClearsAccountPathAndAccountSelectionRestoresItOnce() throws {
        let defaults = try #require(UserDefaults(suiteName: "ActualistTests.\(UUID())"))
        let state = AppState(settingsStore: AppSettingsStore(defaults: defaults))
        let account = ActualAccount(id: "a", name: "Checking", offbudget: false, closed: false)
        AdaptiveRootRouting.activate(.account(account), using: state)
        #expect(state.accountNavigationPath == [account])
        AdaptiveRootRouting.activate(.accounts, using: state)
        #expect(state.accountNavigationPath.isEmpty)
        state.routeCoordinator.enqueue(.account(id: "a"))
        #expect(AdaptiveRootRouting.applyPending(using: state, accounts: [account]) == .account(account))
        #expect(state.accountNavigationPath == [account])
        #expect(state.routeCoordinator.pendingRoute == nil)
    }

    @Test func removedSettingsHostReleasesQueuedNavigationOnce() {
        let coordinator = AppRouteCoordinator()
        coordinator.presentSettings()
        var count = 0
        coordinator.afterDismissingSettings { count += 1 }
        coordinator.settingsHostRemoved()
        coordinator.settingsDidDismiss()
        #expect(count == 1)
        #expect(!coordinator.isSettingsPresented)
        coordinator.afterDismissingSettings { count += 1 }
        #expect(count == 2)
    }

    @Test(arguments: [
        [SettingsPage.budgetData, .payees], [.budgetData, .rules], [.budgetData, .bankSync], [.rules], []
    ])
    func openSettingsPageSurvivesUnfoldingAndFolding(path: [SettingsPage]) throws {
        let defaults = try #require(UserDefaults(suiteName: "ActualistTests.\(UUID())"))
        let state = AppState(settingsStore: AppSettingsStore(defaults: defaults))
        let routes = state.routeCoordinator
        routes.presentSettings(path: path)

        let unfolded = AdaptiveRootRouting.selectionAfterPresenting(.sidebar, from: .budget, using: state)
        #expect(unfolded == .settings)
        #expect(!routes.isSettingsPresented)
        #expect(routes.settingsPath == path)

        let folded = AdaptiveRootRouting.selectionAfterPresenting(.compact, from: unfolded, using: state)
        #expect(folded == .budget)
        #expect(routes.isSettingsPresented)
        #expect(routes.settingsPath == path)

        // Closing Settings on the folded screen must not reopen it later.
        routes.setSettingsPresented(false)
        #expect(AdaptiveRootRouting.selectionAfterPresenting(.sidebar, from: folded, using: state) == .budget)
        #expect(AdaptiveRootRouting.selectionAfterPresenting(.compact, from: .budget, using: state) == .budget)
        #expect(!routes.isSettingsPresented)
    }

    /// A folded iPhone Duo lays the app out at 867 pt for its background
    /// snapshot, then returns to 382 pt before it is active again.
    @Test func settingsContainerHoldsWhileTheSceneIsNotActive() {
        #expect(!SettingsContainerLayout.isSplit(width: 382, scenePhase: .active, shown: nil))
        #expect(SettingsContainerLayout.isSplit(width: 867, scenePhase: .active, shown: false))
        #expect(!SettingsContainerLayout.isSplit(width: 867, scenePhase: .background, shown: false))
        #expect(SettingsContainerLayout.isSplit(width: 382, scenePhase: .inactive, shown: true))
        #expect(SettingsContainerLayout.isSplit(width: 867, scenePhase: .background, shown: nil))
    }

    @Test func sidebarDoesNotPushIntoTheDepartingCompactStack() throws {
        let defaults = try #require(UserDefaults(suiteName: "ActualistTests.\(UUID())"))
        let state = AppState(settingsStore: AppSettingsStore(defaults: defaults))
        let first = ActualAccount(id: "a", name: "Checking", offbudget: false, closed: false)
        let second = ActualAccount(id: "b", name: "Savings", offbudget: false, closed: false)
        state.accountNavigationPath = [first]
        AdaptiveRootRouting.activate(.account(second), using: state, mode: .sidebar)
        #expect(state.accountNavigationPath == [first])
        AdaptiveRootRouting.activate(.account(second), using: state, mode: .compact)
        #expect(state.accountNavigationPath == [second])
        AdaptiveRootRouting.activate(.accounts, using: state, mode: .sidebar)
        #expect(state.accountNavigationPath.isEmpty)
    }


    @Test func spendingSearchRevealsSpendingAndStaysPendingForTheFeed() throws {
        let defaults = try #require(UserDefaults(suiteName: "ActualistTests.\(UUID())"))
        let state = AppState(settingsStore: AppSettingsStore(defaults: defaults))
        state.selectedTab = .budget
        let route = AppRoute.spendingSearch(query: "Costco")
        #expect(AdaptiveRootRouting.destination(for: route, accounts: []) == .spending)
        state.routeCoordinator.enqueue(route)
        #expect(AdaptiveRootRouting.applyPending(using: state, accounts: [], mode: .sidebar) == .spending)
        #expect(state.selectedTab == .spending)
        #expect(state.routeCoordinator.pendingRoute == route)
        #expect(state.routeCoordinator.consume(if: { AppRouteApplication.spendingSearchQuery(from: $0) != nil }) == route)
        #expect(state.routeCoordinator.pendingRoute == nil)
    }

    @Test func spokenQueriesAreTrimmedAndEmptyOnesOnlyOpenSpending() {
        #expect(AppRouteApplication.spendingRoute(searchTerm: "  Costco \n") == .spendingSearch(query: "Costco"))
        #expect(AppRouteApplication.spendingRoute(searchTerm: "  ") == .tab(.spending))
        #expect(AppRouteApplication.spendingSearchQuery(from: .tab(.spending)) == nil)
    }
}
