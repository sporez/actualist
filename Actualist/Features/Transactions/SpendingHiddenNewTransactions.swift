import Foundation
import Observation

/// The new transactions that Spending's filters hide, and the one tap that marks them as seen.
/// `SpendingVisit` owns one. It asks the database, because a transaction can match the filters
/// without being on screen or loaded yet.
@MainActor
@Observable
final class SpendingHiddenNewTransactions {
    /// What the hidden transactions are hidden from. A result counts only for the scope it was read in.
    struct Scope: Equatable {
        let budgetID: String
        let generation: Int
        /// The list's status and conditions, without its search.
        let filters: TransactionFeedQuery
    }

    struct Request: Equatable {
        let scope: Scope
        let pendingIDs: Set<String>
        /// Moves when a change may have made a transaction match, or stop matching.
        let revision: UInt64?
    }

    private var scope: Scope?
    private var hiddenIDs: Set<String> = []
    private(set) var isMarking = false
    private(set) var markFailed = false
    /// Bumped once per tap that marked transactions as seen; the list plays the success haptic from it.
    private(set) var markedFeedback = 0
    @ObservationIgnored private var reads = OperationGeneration()

    /// Nil without filters or new transactions. A search alone is no filter.
    static func request(_ model: AccountTransactionsViewModel, state: AppState) -> Request? {
        let filters = model.activeFeedQuery.replacingText(nil)
        guard filters.status != .all || filters.hasStructuredConditions,
              let budgetID = state.settings.selectedBudgetID else { return nil }
        let pendingIDs = state.pendingNewTransactionIDs(budgetID: budgetID)
        guard !pendingIDs.isEmpty else { return nil }
        return Request(
            scope: Scope(
                budgetID: budgetID, generation: state.localFirstStore.budgetSessionGeneration, filters: filters
            ),
            pendingIDs: pendingIDs,
            revision: state.dataRevision(of: AccountTransactionsViewModel.followedCaches)
        )
    }

    /// Reads again what the filters hide. The last count stays up meanwhile, less what is no longer new.
    func update(_ request: Request?, state: AppState) async {
        let read = reads.begin()
        guard let request else {
            replace(scope: nil, hiddenIDs: [])
            return
        }
        if scope != request.scope { replace(scope: request.scope, hiddenIDs: []) }
        let hidden = try? await state.localFirstStore.pendingTransactions.newTransactionIDs(
            request.pendingIDs, hiddenBy: request.scope.filters, budgetID: request.scope.budgetID
        )
        guard reads.isCurrent(read, requiringNotCancelled: true) else { return }
        // Unknown is not hidden: without an answer nothing is offered.
        hiddenIDs = hidden ?? []
    }

    /// What the indicator counts, and all that a tap can mark.
    func ids(for request: Request?) -> Set<String> {
        guard let request, request.scope == scope else { return [] }
        return hiddenIDs.intersection(request.pendingIDs)
    }

    /// Marks the counted transactions, less any that came to match the filters since. `review` writes it.
    func markSeen(
        _ request: Request?,
        state: AppState,
        review: @MainActor (PendingNewTransactionReviewIntent) async -> Bool
    ) async {
        let ids = ids(for: request)
        guard !isMarking, let request, !ids.isEmpty else { return }
        isMarking = true
        markFailed = false
        defer { isMarking = false }
        let intent = PendingNewTransactionReviewIntent(
            sessionGeneration: request.scope.generation, budgetID: request.scope.budgetID, accountID: nil,
            transactionIDs: ids, hiddenBy: request.scope.filters
        )
        var isDone = await review(intent)
        // Another review can supersede this one's pending IDs. The write is repeatable, so read them again.
        if !isDone { isDone = await review(intent) }
        guard scope == request.scope else { return }
        if isDone { markedFeedback &+= 1 } else { markFailed = true }
    }

    private func replace(scope: Scope?, hiddenIDs: Set<String>) {
        self.scope = scope
        self.hiddenIDs = hiddenIDs
        markFailed = false
    }
}
