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
    let hiddenNew = SpendingHiddenNewTransactions()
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
    /// New rows that came on screen, for the return from a long background stay.
    @ObservationIgnored private var seen: Set<String> = []
    /// Rows on screen now, covered or not.
    @ObservationIgnored private var visible: Set<String> = []
    /// New rows that were on screen with nothing over them during this visit, for leaving a filtered list.
    @ObservationIgnored private var appeared: Set<String> = []
    @ObservationIgnored private var reviewTask: Task<Bool, Never>?

    init(now: @escaping () -> ContinuousClock.Instant = { .now }) {
        #if DEBUG && targetEnvironment(simulator)
        self.now = NotificationReviewFixture.clock() ?? now
        #else
        self.now = now
        #endif
    }

    func mount(_ id: UUID, state: AppState) -> String? {
        if case .away = presence { presence = .foreground }
        if host != id {
            review.detachList()
            visible.removeAll()
        }
        host = id
        review.appeared(routes: state.routeCoordinator)
        return anchor ?? review.reveal?.rowID
    }

    func unmount(_ id: UUID) {
        guard host == id else { return }
        host = nil
        review.detachList()
        visible.removeAll()
    }

    func centered(_ row: String, in id: UUID) {
        guard host == id, case .foreground = presence else { return }
        anchor = row
    }

    func visibilityChanged(_ row: String, visible isVisible: Bool, in id: UUID, state: AppState, presented: Bool) {
        guard host == id else { return }
        review.visibilityChanged(id: row, visible: isVisible, state: state)
        if isVisible { visible.insert(row) } else { visible.remove(row) }
        presentationChanged(presented: presented, in: id, state: state)
        if isVisible, presented, case .foreground = presence, let budget = state.settings.selectedBudgetID,
           state.pendingNewTransactionIDs(budgetID: budget).contains(row) {
            seen.insert(row)
        }
    }

    /// The list came into view or was covered, or other transactions became new.
    func presentationChanged(presented: Bool, in id: UUID, state: AppState) {
        guard host == id, presented, let budget = state.settings.selectedBudgetID else { return }
        appeared.formUnion(visible.intersection(state.pendingNewTransactionIDs(budgetID: budget)))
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

    @discardableResult
    func leave(state: AppState) -> Task<Void, Never>? {
        if case .away = presence { return nil }
        // A filter or a search kept some new transactions from the person, so only those that appeared count.
        let query = model.activeFeedQuery
        let isNarrowed = query.status != .all || query.hasStructuredConditions || query.text != nil
        let reviewed = isNarrowed ? appeared : nil
        presence = .away
        host = nil
        anchor = nil
        seen.removeAll()
        visible.removeAll()
        appeared.removeAll()
        model.feedDidLeaveKeepingFilters()
        guard review.disappeared(spending: true, routes: state.routeCoordinator) else { return nil }
        return clearPending(in: state, limitedTo: reviewed)
    }

    /// The tap on the hidden-transactions indicator. It changes no filter and nothing on the list.
    func markHiddenNewSeen(state: AppState) async {
        await hiddenNew.markSeen(SpendingHiddenNewTransactions.request(model, state: state), state: state) { intent in
            await write(intent, state: state).value
        }
    }

    private func clearPending(in state: AppState, limitedTo seen: Set<String>? = nil) -> Task<Void, Never>? {
        guard let budget = state.settings.selectedBudgetID else { return nil }
        let pending = state.pendingNewTransactionIDs(budgetID: budget)
        guard let intent = model.pendingNewTransactionReviewIntent(
            sessionGeneration: state.localFirstStore.budgetSessionGeneration, budgetID: budget,
            pendingTransactionIDs: seen?.intersection(pending) ?? pending
        ) else { return nil }
        let task = write(intent, state: state)
        return Task { _ = await task.value }
    }

    /// One at a time: each review reads the pending IDs left by the one before it.
    private func write(_ intent: PendingNewTransactionReviewIntent, state: AppState) -> Task<Bool, Never> {
        let previous = reviewTask
        let task = Task {
            _ = await previous?.value
            return await state.clearPendingNewTransactionIDs(intent)
        }
        reviewTask = task
        return task
    }
}
