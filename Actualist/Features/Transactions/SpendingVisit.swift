import Foundation
import Observation

/// One window's Spending list. A host is disposable when the adaptive
/// shell changes. Only navigation or a long background stay ends a visit.
/// The list keeps its filters after navigation; only its search ends.
@MainActor
@Observable
final class SpendingVisit {
    let model = AccountTransactionsViewModel(scope: .spending)
    let review = NotificationTransactionVisit()
    let defaultFilter = SpendingDefaultFilter()
    /// The list's Make Transfer warning, which `RootView` presents because the list's host is disposable.
    var transferWarning: MakeTransferWarning?
    #if DEBUG && targetEnvironment(simulator)
    var simulateFold = false
    #endif
    private let now: () -> ContinuousClock.Instant

    private enum Presence {
        case away
        case foreground
        case background(ContinuousClock.Instant)
    }

    @ObservationIgnored private var presence = Presence.away
    @ObservationIgnored private var host: UUID?
    @ObservationIgnored private var anchor: String?
    @ObservationIgnored private var seen: Set<String> = []

    init(now: @escaping () -> ContinuousClock.Instant = { .now }) {
        #if DEBUG && targetEnvironment(simulator)
        self.now = NotificationReviewFixture.clock() ?? now
        #else
        self.now = now
        #endif
    }

    func mount(_ id: UUID, state: AppState) -> String? {
        if case .away = presence { presence = .foreground }
        if host != id { review.detachList() }
        host = id
        review.appeared(routes: state.routeCoordinator)
        return anchor ?? review.reveal?.rowID
    }

    func unmount(_ id: UUID) {
        guard host == id else { return }
        host = nil
        review.detachList()
    }

    func centered(_ row: String, in id: UUID) {
        guard host == id, case .foreground = presence else { return }
        anchor = row
    }

    func visibilityChanged(_ row: String, visible: Bool, in id: UUID, state: AppState, presented: Bool) {
        guard host == id else { return }
        review.visibilityChanged(id: row, visible: visible, state: state)
        if visible, presented, case .foreground = presence, let budget = state.settings.selectedBudgetID,
           state.pendingNewTransactionIDs(budgetID: budget).contains(row) {
            seen.insert(row)
        }
    }

    func enteredBackground() {
        guard case .foreground = presence else { return }
        presence = .background(now())
        review.pauseReview()
    }

    @discardableResult
    func returned(state: AppState) -> Task<Void, Never>? {
        guard case .background(let start) = presence else { return nil }
        presence = .foreground
        guard start.duration(to: now()) >= .seconds(30) else { return nil }
        defer { seen.removeAll() }
        // The alert only reviewed its original candidates. Later arrivals can still be pending.
        review.endHighlights()
        return clearPending(in: state, limitedTo: seen)
    }

    func leave(state: AppState) {
        if case .away = presence { return }
        presence = .away
        host = nil
        anchor = nil
        seen.removeAll()
        model.feedDidLeaveKeepingFilters()
        if review.disappeared(spending: true, routes: state.routeCoordinator) {
            _ = clearPending(in: state)
        }
    }

    private func clearPending(in state: AppState, limitedTo seen: Set<String>? = nil) -> Task<Void, Never>? {
        guard let budget = state.settings.selectedBudgetID else { return nil }
        let pending = state.pendingNewTransactionIDs(budgetID: budget)
        guard let intent = model.pendingNewTransactionReviewIntent(
            sessionGeneration: state.localFirstStore.budgetSessionGeneration, budgetID: budget,
            pendingTransactionIDs: seen?.intersection(pending) ?? pending
        ) else { return nil }
        return Task { await state.clearPendingNewTransactionIDs(intent) }
    }
}
