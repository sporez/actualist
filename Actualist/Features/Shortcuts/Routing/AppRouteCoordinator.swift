import Foundation
import Observation

@MainActor
@Observable
final class AppRouteCoordinator {
    struct NotificationOpening: Equatable {
        let id: UUID
        let budgetID: String
        let generation: Int

        @MainActor func isCurrent(in state: AppState) -> Bool {
            state.settings.selectedBudgetID == budgetID
                && state.localFirstStore.isOpen(budgetID: budgetID)
                && state.localFirstStore.budgetSessionGeneration == generation
        }
    }

    enum NotificationReceipt: Equatable {
        case waitingForOpening(String, UUID)
        case awaitingSpending(NotificationOpening)
        case reviewing(NotificationOpening, Set<String>)
        case finished

        var opening: NotificationOpening? {
            switch self {
            case .awaitingSpending(let opening), .reviewing(let opening, _): opening
            default: nil
            }
        }
    }

    private(set) var notificationReceipt = NotificationReceipt.finished
    // A departing feed can disappear even after Spending has finished.
    // Compare its appearance stamp instead of consuming a one-shot flag.
    private(set) var lastNotificationID: UUID?

    func armNotification(budgetID: String, generation: Int?) -> UUID {
        let id = UUID()
        lastNotificationID = id
        notificationReceipt = .waitingForOpening(budgetID, id)
        if let generation { notificationBudgetOpened(budgetID: budgetID, generation: generation) }
        return id
    }

    func notificationBudgetOpened(budgetID: String, generation: Int) {
        switch notificationReceipt {
        case .waitingForOpening(let expected, let id) where expected == budgetID:
            notificationReceipt = .awaitingSpending(.init(id: id, budgetID: budgetID, generation: generation))
        case .awaitingSpending(let opening), .reviewing(let opening, _):
            if opening.budgetID != budgetID || opening.generation != generation { finishNotification() }
        default:
            finishNotification()
        }
    }

    func notificationProjectionReady(for opening: NotificationOpening, ids: Set<String>) {
        guard notificationReceipt == .awaitingSpending(opening) else { return }
        notificationReceipt = .reviewing(opening, ids)
    }

    func routeNotification(id: UUID, using state: AppState) {
        guard lastNotificationID == id, notificationReceipt != .finished else { return }
        switch notificationReceipt {
        case .waitingForOpening(let budgetID, _):
            guard state.settings.selectedBudgetID == budgetID else { return finishNotification() }
        case .awaitingSpending(let opening), .reviewing(let opening, _):
            guard opening.isCurrent(in: state) else { return finishNotification() }
        case .finished: return
        }
        state.accountNavigationPath = []
        state.selectedTab = .spending
        pendingRoute = .tab(.spending)
    }

    var settingsAreHidden: Bool {
        if case .hidden = settingsPresentation { return true }
        return false
    }

    func finishNotification() {
        notificationReceipt = .finished
    }

    private(set) var pendingRoute: AppRoute?
    private(set) var pendingAccountLifecycleReceipt: AccountLifecycleRouteReceipt?

    var readyAccountLifecycleReceiptID: UUID? { pendingAccountLifecycleReceipt?.id }
    var settingsPath: [SettingsPage] = []
    private var settingsPresentation: SettingsPresentation = .hidden

    private enum SettingsPresentation {
        case hidden
        case visible
        case dismissing((@MainActor () -> Void)?)
    }

    var isSettingsPresented: Bool {
        if case .visible = settingsPresentation { return true }
        return false
    }

    func presentSettings(path: [SettingsPage]? = nil) {
        if let path { settingsPath = path }
        settingsPresentation = .visible
    }

    func setSettingsPresented(_ presented: Bool) {
        if presented {
            presentSettings()
        } else if case .visible = settingsPresentation {
            settingsPresentation = .dismissing(nil)
        }
    }

    func afterDismissingSettings(_ navigate: @escaping @MainActor () -> Void) {
        switch settingsPresentation {
        case .hidden:
            navigate()
        case .visible, .dismissing:
            settingsPresentation = .dismissing(navigate)
        }
    }

    func settingsDidDismiss() {
        guard case .dismissing(let navigate) = settingsPresentation else { return }
        settingsPresentation = .hidden
        navigate?()
    }

    /// A width handoff removes the compact cover host; no UIKit dismissal
    /// callback remains to release a queued widget navigation. Returns whether
    /// Settings was still open, so the next layout can show it.
    @discardableResult
    func settingsHostRemoved() -> Bool {
        let wasOpen = isSettingsPresented
        if case .dismissing(let navigate) = settingsPresentation {
            settingsPresentation = .hidden
            navigate?()
        } else {
            settingsPresentation = .hidden
        }
        return wasOpen
    }

    /// A session teardown (disconnect, erase, sign-in-again) removes every
    /// settings host without a SwiftUI dismissal callback. Drop the queued
    /// continuation too: it navigates toward state the teardown destroyed.
    func reset() {
        finishNotification()
        pendingRoute = nil
        pendingAccountLifecycleReceipt = nil
        settingsPath = []
        settingsPresentation = .hidden
    }

    func enqueue(_ route: AppRoute) {
        finishNotification()
        pendingRoute = route
    }

    func publishAccountLifecycleReceipt(_ receipt: AccountLifecycleRouteReceipt) {
        pendingAccountLifecycleReceipt = receipt
    }

    func consumeAccountLifecycleReceipt(id: UUID) -> AccountLifecycleRouteReceipt? {
        guard let receipt = pendingAccountLifecycleReceipt,
              receipt.id == id else { return nil }
        pendingAccountLifecycleReceipt = nil
        return receipt
    }

    @discardableResult
    func consume() -> AppRoute? {
        let route = pendingRoute
        pendingRoute = nil
        return route
    }

    func consume(if matches: (AppRoute) -> Bool) -> AppRoute? {
        guard let pendingRoute, matches(pendingRoute) else {
            return nil
        }
        return consume()
    }
}
