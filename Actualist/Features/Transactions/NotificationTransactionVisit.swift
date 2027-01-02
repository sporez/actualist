import Foundation
import Observation

/// One presentation of a feed. An alert can arrive before presentation or
/// while the same Spending list is already on screen.
@MainActor
@Observable
final class NotificationTransactionVisit {
    typealias Opening = AppRouteCoordinator.NotificationOpening

    struct Presentation: Equatable {
        let receipt: AppRouteCoordinator.NotificationReceipt
        let isVisible: Bool
    }

    struct Reveal: Equatable {
        let opening: Opening
        let rowID: String
    }

    private enum Visit {
        case absent
        case ordinary(UUID?)
        case notification(Opening)
    }

    private var visit = Visit.absent
    private var currentOpening: Opening? {
        guard case .notification(let opening) = visit else { return nil }
        return opening
    }
    private var held: Set<String> = []
    private(set) var reveal: Reveal?
    @ObservationIgnored private var visible: Set<String> = []
    @ObservationIgnored private var review = OperationSlot()
    @ObservationIgnored private var queued: Set<String> = []
    @ObservationIgnored private var active: Opening?

    func appeared(routes: AppRouteCoordinator) {
        if case .absent = visit { visit = .ordinary(routes.lastNotificationID) }
    }

    func highlights(pending: Set<String>, state: AppState) -> Set<String> {
        guard case .notification(let opening) = visit, opening.isCurrent(in: state) else { return pending }
        return pending.union(held)
    }

    /// Synchronous, before the ordinary review task can outlive this feed.
    func disappeared(spending: Bool, routes: AppRouteCoordinator) -> Bool {
        defer {
            visit = .absent
            visible.removeAll()
            resetReview()
        }
        if spending, routes.notificationReceipt != .finished {
            routes.finishNotification()
            return false
        }
        guard case .ordinary(let stamp) = visit else { return false }
        return stamp == routes.lastNotificationID
    }

    func pauseReview() {
        active = nil
        queued.removeAll()
    }

    func detachList() {
        visible.removeAll()
        pauseReview()
    }

    func endHighlights() {
        held.removeAll()
    }

    private func resetReview() {
        review.cancel()
        queued.removeAll()
        held.removeAll()
        reveal = nil
        active = nil
    }

    func update(
        _ presentation: Presentation, model: AccountTransactionsViewModel, state: AppState,
        hideSearch: () -> Void
    ) async {
        guard model.scope == .spending, !Task.isCancelled else { return }
        if case .absent = visit { appeared(routes: state.routeCoordinator) }
        guard let opening = presentation.receipt.opening, opening.isCurrent(in: state),
              presentation.receipt == state.routeCoordinator.notificationReceipt else {
            resetReview()
            return
        }
        guard presentation.isVisible else {
            pauseReview()
            return
        }

        // Resuming the same visit preserves the highlight and scroll position.
        if currentOpening != opening {
            if case .notification(let previous) = visit, previous.generation != opening.generation {
                held.removeAll()
            }
            visit = .notification(opening)
            reveal = nil
            active = nil
            queued.removeAll()
            review.cancel()
            model.resetFeedSelection()
            hideSearch()
        }

        let repository = state.transactionRepository
        await model.loadUnfilteredIfNeeded(budgetID: opening.budgetID, repository: repository)
        guard case .reviewing(_, let candidates) = presentation.receipt else { return }
        if reveal == nil, !candidates.isEmpty {
            if repository.cachedTransactions(budgetID: opening.budgetID, scope: .spending, query: .all) == nil {
                await model.loadLocal(budgetID: opening.budgetID, repository: repository)
            }
            var previousOffset = -1
            for page in 1...5 {
                guard canReview(opening, state: state), model.activeFeedQuery == .all,
                      let snapshot = repository.cachedTransactions(
                        budgetID: opening.budgetID, scope: .spending, query: .all
                      ), snapshot.nextOffset > previousOffset else { break }
                if let first = snapshot.transactions.first(where: { candidates.contains($0.rowID) }) {
                    reveal = Reveal(opening: opening, rowID: first.rowID)
                    break
                }
                guard !snapshot.reachedEnd, page < 5 else { break }
                previousOffset = snapshot.nextOffset
                await model.loadOlder(budgetID: opening.budgetID, repository: repository)
            }
        }
        guard canReview(opening, state: state) else { return }
        active = opening
        enqueueVisible(state: state)
    }

    private func canReview(_ opening: Opening, state: AppState) -> Bool {
        guard !Task.isCancelled, case .notification(opening) = visit,
              state.selectedTab == .spending, state.routeCoordinator.settingsAreHidden,
              state.routeCoordinator.notificationReceipt.opening == opening else { return false }
        return opening.isCurrent(in: state)
    }

    @discardableResult
    func visibilityChanged(id: String, visible isVisible: Bool, state: AppState) -> Task<Void, Never>? {
        if isVisible {
            visible.insert(id)
            enqueueVisible(state: state)
        } else {
            visible.remove(id)
        }
        return review.task
    }

    private func enqueueVisible(state: AppState) {
        guard let active, canReview(active, state: state),
              case .reviewing(_, let candidates) = state.routeCoordinator.notificationReceipt else { return }
        queued.formUnion(visible.intersection(candidates).subtracting(held))
        guard !queued.isEmpty, review.task == nil else { return }
        let request = review.begin()
        review.task = Task { [weak self] in
            guard let self else { return }
            defer { review.finish(request) }
            while review.isCurrent(request), self.active == active, canReview(active, state: state) {
                let batch = queued.intersection(state.pendingNewTransactionIDs(budgetID: active.budgetID))
                queued.removeAll()
                guard !batch.isEmpty else { return }
                // Hold across publication so a successful clear never flashes off.
                held.formUnion(batch)
                let intent = PendingNewTransactionReviewIntent(
                    sessionGeneration: active.generation, budgetID: active.budgetID,
                    accountID: nil, transactionIDs: batch
                )
                // Once admitted, finish publishing the durable review even
                // if disappearance cancels the visit during the SQLite write.
                _ = await Task { await state.clearPendingNewTransactionIDs(intent) }.value
                guard review.isCurrent(request) else { return }
                // A failed write stays pending and can retry on the next visibility event.
                held.subtract(batch.intersection(state.pendingNewTransactionIDs(budgetID: active.budgetID)))
            }
        }
    }
}
