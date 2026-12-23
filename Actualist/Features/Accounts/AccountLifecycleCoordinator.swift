import Foundation
import Observation

enum AccountLifecycleRecoveryState: Hashable, Sendable {
    case rename(AccountRenameDraft)
    case reopen(AccountReopenSession)
    case review(AccountLifecycleReviewRequest)
}

enum AccountLifecycleState: Hashable, Sendable {
    case idle
    case renaming(AccountRenameDraft)
    case submittingRename(AccountRenameDraft)
    case reopening(AccountReopenSession)
    case submittingReopen(AccountReopenSession)
    case loadingReview(AccountLifecycleReviewRequest)
    case refreshingReview(AccountLifecycleReviewRequest, previous: AccountLifecycleReview)
    case reviewing(AccountLifecycleReview)
    case reviewChanged(AccountLifecycleReview)
    case submittingReview(AccountLifecycleReview)
    case completed(AccountLifecycleOutcome)
    case failed(AccountLifecycleRecoveryState, message: String)
}

@MainActor
@Observable
final class AccountLifecycleCoordinator {
    struct DeleteConfirmation: Identifiable, Equatable, Sendable {
        let id: AccountLifecycleReviewIdentity
        let opening: Int
        let token = UUID()
    }

    private(set) var deleteConfirmation: DeleteConfirmation?
    private(set) var state: AccountLifecycleState = .idle
    private(set) var isPrivacyModeEnabled: Bool
    /// Incremented once per applied rename, reopen, close or delete; never for no-ops or failures.
    private(set) var successFeedback = 0

    @ObservationIgnored private var operationTask: Task<Void, Never>?
    @ObservationIgnored private var generation = 0

    init(isPrivacyModeEnabled: Bool = false) {
        self.isPrivacyModeEnabled = isPrivacyModeEnabled
    }

    var renameDraft: AccountRenameDraft? {
        switch state {
        case .renaming(let draft), .submittingRename(let draft):
            draft
        case .failed(.rename(let draft), _):
            draft
        default:
            nil
        }
    }

    var reopenSession: AccountReopenSession? {
        switch state {
        case .reopening(let session), .submittingReopen(let session):
            session
        case .failed(.reopen(let session), _):
            session
        default:
            nil
        }
    }

    var review: AccountLifecycleReview? {
        switch state {
        case .reviewing(let review), .reviewChanged(let review), .submittingReview(let review):
            review
        case .refreshingReview(_, let previous):
            previous
        default:
            nil
        }
    }

    var isSubmitting: Bool {
        switch state {
        case .submittingRename, .submittingReopen, .submittingReview:
            true
        default:
            false
        }
    }

    var isRefreshingReview: Bool {
        if case .refreshingReview = state { return true }
        return false
    }

    var errorMessage: String? {
        guard case .failed(_, let message) = state else { return nil }
        return message
    }

    var canEditRename: Bool {
        guard !isPrivacyModeEnabled, case .renaming = state else { return false }
        return true
    }

    var canSubmitRename: Bool {
        canEditRename && renameDraft?.canSubmit == true
    }

    var canConfirmReopen: Bool {
        guard !isPrivacyModeEnabled, case .reopening = state else { return false }
        return true
    }

    var canConfirmReview: Bool {
        guard !isPrivacyModeEnabled, let review,
              state.isReviewingWithoutSubmission else { return false }
        return review.blockers.isEmpty && review.resolvedAction != nil
    }

    var didReplaceReview: Bool {
        if case .reviewChanged = state { return true }
        return false
    }

    func beginRename(
        identity: AccountLifecycleIdentity,
        account: AccountLifecycleAccount,
        existingAccounts: [AccountLifecycleAccount]
    ) {
        guard !isPrivacyModeEnabled, !isSubmitting else { return }
        cancelOperation()
        state = .renaming(AccountRenameDraft(
            identity: identity,
            account: account,
            existingAccounts: existingAccounts,
            name: account.name,
            validationMessage: nil
        ))
    }

    func updateRenameName(_ name: String) {
        guard case .renaming(var draft) = state else { return }
        draft.name = name
        draft.validationMessage = nil
        state = .renaming(draft)
    }

    @discardableResult
    func submitRename(
        repository: any AccountLifecycleRepositoryProtocol,
        currentSessionGeneration: @escaping @MainActor () -> Int,
        onCommitted: @escaping @MainActor (AccountLifecycleIdentity, AccountLifecycleOutcome) -> Void
    ) -> Task<Void, Never>? {
        guard !isPrivacyModeEnabled, case .renaming(var draft) = state else { return nil }
        guard let command = draft.command else {
            draft.validationMessage = draft.validationError?.localizedDescription
            state = .renaming(draft)
            return nil
        }
        let requestGeneration = beginOperation()
        let opening = currentSessionGeneration()
        state = .submittingRename(draft)
        operationTask = Task { [weak self] in
            guard let self, self.admitWrite(requestGeneration, opening: opening, current: currentSessionGeneration()) else { return }
            do {
                let result = try await repository.renameAccountAndRefresh(
                    budgetID: draft.identity.budgetID,
                    command: command
                )
                guard isCurrent(requestGeneration, identity: draft.identity) else { return }
                switch result {
                case .applied(let outcome):
                    state = .completed(outcome)
                    successFeedback += 1
                    finishOperation(requestGeneration)
                    onCommitted(draft.identity, outcome)
                    return
                case .noChange(let outcome):
                    state = .completed(outcome)
                }
                finishOperation(requestGeneration)
            } catch {
                guard isCurrent(requestGeneration, identity: draft.identity) else { return }
                if let message = message(for: error, writeFallback: "The account was not renamed. Try again.") {
                    state = .failed(.rename(draft), message: message)
                } else {
                    state = .renaming(draft)
                }
                finishOperation(requestGeneration)
            }
        }
        return operationTask
    }

    func beginReopen(
        identity: AccountLifecycleIdentity,
        account: AccountLifecycleAccount
    ) {
        guard !isPrivacyModeEnabled, !isSubmitting else { return }
        cancelOperation()
        state = .reopening(AccountReopenSession(identity: identity, account: account))
    }

    @discardableResult
    func confirmReopen(
        repository: any AccountLifecycleRepositoryProtocol,
        currentSessionGeneration: @escaping @MainActor () -> Int,
        onCommitted: @escaping @MainActor (AccountLifecycleIdentity, AccountLifecycleOutcome) -> Void
    ) -> Task<Void, Never>? {
        guard !isPrivacyModeEnabled, case .reopening(let session) = state else { return nil }
        let requestGeneration = beginOperation()
        let opening = currentSessionGeneration()
        state = .submittingReopen(session)
        operationTask = Task { [weak self] in
            guard let self, self.admitWrite(requestGeneration, opening: opening, current: currentSessionGeneration()) else { return }
            do {
                let result = try await repository.reopenAccountAndRefresh(
                    budgetID: session.identity.budgetID,
                    command: session.command
                )
                guard isCurrent(requestGeneration, identity: session.identity) else { return }
                switch result {
                case .applied(let outcome):
                    state = .completed(outcome)
                    successFeedback += 1
                    finishOperation(requestGeneration)
                    onCommitted(session.identity, outcome)
                    return
                case .noChange(let outcome):
                    state = .completed(outcome)
                }
                finishOperation(requestGeneration)
            } catch {
                guard isCurrent(requestGeneration, identity: session.identity) else { return }
                if let message = message(for: error, writeFallback: "The account was not reopened. Try again.") {
                    state = .failed(.reopen(session), message: message)
                } else {
                    state = .reopening(session)
                }
                finishOperation(requestGeneration)
            }
        }
        return operationTask
    }

    @discardableResult
    func loadReview(
        request: AccountLifecycleReviewRequest,
        repository: any AccountLifecycleRepositoryProtocol
    ) -> Task<Void, Never>? {
        guard !isPrivacyModeEnabled, !isSubmitting else { return nil }
        let requestGeneration = beginOperation()
        if let review, review.identity.budgetID == request.budgetID,
           review.identity.accountID == request.accountID {
            // Keep the sheet and its scroll position while validating picker changes.
            // This retained review is display-only until the new request completes.
            state = .refreshingReview(request, previous: review)
        } else {
            state = .loadingReview(request)
        }
        operationTask = Task { [weak self] in
            guard let self else { return }
            do {
                let review = try await repository.accountLifecycleReview(request: request)
                let identity = AccountLifecycleIdentity(
                    budgetID: request.budgetID,
                    accountID: request.accountID
                )
                guard isCurrent(requestGeneration, identity: identity) else { return }
                state = .reviewing(review)
                finishOperation(requestGeneration)
            } catch {
                let identity = AccountLifecycleIdentity(
                    budgetID: request.budgetID,
                    accountID: request.accountID
                )
                guard isCurrent(requestGeneration, identity: identity) else { return }
                if let message = message(for: error, writeFallback: nil) {
                    state = .failed(.review(request), message: message)
                } else {
                    state = .idle
                }
                finishOperation(requestGeneration)
            }
        }
        return operationTask
    }

    @discardableResult
    func switchReview(repository: any AccountLifecycleRepositoryProtocol) -> Task<Void, Never>? {
        guard let review, state.isReviewingWithoutSubmission else { return nil }
        let action: AccountLifecycleRequestedAction
        if review.identity.action == .forceDelete {
            action = .close(destinationAccountID: nil, categoryID: nil)
        } else {
            guard review.canRequestForceDelete else { return nil }
            action = .forceDelete
        }
        return loadReview(request: .init(
            budgetID: review.identity.budgetID, accountID: review.account.id, requestedAction: action
        ), repository: repository)
    }

    @discardableResult
    func selectCloseDestination(
        _ destinationAccountID: String?,
        repository: any AccountLifecycleRepositoryProtocol
    ) -> Task<Void, Never>? {
        guard let review, state.isReviewingWithoutSubmission,
              case .close = review.identity.action else { return nil }
        return loadReview(
            request: AccountLifecycleReviewRequest(
                budgetID: review.identity.budgetID,
                accountID: review.identity.accountID,
                requestedAction: .close(
                    destinationAccountID: destinationAccountID,
                    categoryID: nil
                )
            ),
            repository: repository
        )
    }

    @discardableResult
    func selectCloseCategory(
        _ categoryID: String?,
        repository: any AccountLifecycleRepositoryProtocol
    ) -> Task<Void, Never>? {
        guard let review, state.isReviewingWithoutSubmission,
               case .close(let destinationAccountID, _) = review.identity.action else { return nil }
        return loadReview(
            request: AccountLifecycleReviewRequest(
                budgetID: review.identity.budgetID,
                accountID: review.identity.accountID,
                requestedAction: .close(
                    destinationAccountID: destinationAccountID,
                    categoryID: categoryID
                )
            ),
            repository: repository
        )
    }

    func dismissDeleteConfirmation() {
        deleteConfirmation = nil
    }

    @discardableResult
    func confirmReview(
        confirmation: DeleteConfirmation? = nil,
        repository: any AccountLifecycleRepositoryProtocol,
        currentSessionGeneration: @escaping @MainActor () -> Int,
        onCommitted: @escaping @MainActor (AccountLifecycleIdentity, AccountLifecycleOutcome) -> Void
    ) -> Task<Void, Never>? {
        guard canConfirmReview, let review else { return nil }
        let opening = currentSessionGeneration()
        if review.identity.action == .forceDelete {
            guard review.openingGeneration == opening else {
                cancel()
                return nil
            }
            guard let confirmation else {
                deleteConfirmation = DeleteConfirmation(id: review.identity, opening: opening)
                return nil
            }
            guard confirmation == deleteConfirmation, confirmation.id == review.identity,
                  confirmation.opening == opening else { return nil }
        } else if confirmation != nil {
            return nil
        }
        let requestGeneration = beginOperation()
        state = .submittingReview(review)
        operationTask = Task { [weak self] in
            guard let self, self.admitWrite(requestGeneration, opening: opening, current: currentSessionGeneration()) else { return }
            do {
                let result = try await repository.commitAccountLifecycleAndRefresh(reviewed: review)
                let identity = AccountLifecycleIdentity(
                    budgetID: review.identity.budgetID,
                    accountID: review.identity.accountID
                )
                guard isCurrent(requestGeneration, identity: identity) else { return }
                switch result {
                case .applied(let outcome):
                    state = .completed(outcome)
                    successFeedback += 1
                    finishOperation(requestGeneration)
                    onCommitted(identity, outcome)
                    return
                case .reviewChanged(let fresh):
                    state = .reviewChanged(fresh)
                case .noChange(let outcome):
                    state = .completed(outcome)
                }
                finishOperation(requestGeneration)
            } catch {
                let identity = AccountLifecycleIdentity(
                    budgetID: review.identity.budgetID,
                    accountID: review.identity.accountID
                )
                guard isCurrent(requestGeneration, identity: identity) else { return }
                guard currentSessionGeneration() == opening else {
                    invalidate()
                    return
                }
                let request = review.identity.request
                let fallback = request.requestedAction == .forceDelete
                    ? "The account and its transactions were not deleted. Try again."
                    : "The account was not changed. Try again."
                if let message = message(for: error, writeFallback: fallback) {
                    state = .failed(.review(request), message: message)
                } else {
                    state = .reviewing(review)
                }
                finishOperation(requestGeneration)
            }
        }
        return operationTask
    }

    @discardableResult
    func retry(repository: any AccountLifecycleRepositoryProtocol) -> Task<Void, Never>? {
        guard !isPrivacyModeEnabled, case .failed(let recovery, _) = state else { return nil }
        switch recovery {
        case .rename(let draft):
            state = .renaming(draft)
        case .reopen(let session):
            state = .reopening(session)
        case .review(let request):
            return loadReview(request: request, repository: repository)
        }
        return nil
    }

    func contextDidChange(to identity: AccountLifecycleIdentity?) {
        guard stateIdentity != identity else { return }
        invalidate()
    }

    func updatePrivacyMode(_ isEnabled: Bool) {
        guard isPrivacyModeEnabled != isEnabled else { return }
        isPrivacyModeEnabled = isEnabled
        if isEnabled {
            cancel()
        }
    }

    func cancel() {
        // The provider may already have revoked access. Keep the result visible
        // until the local close or its partial-failure report has finished.
        if case .submittingReview = state { return }
        invalidate()
    }

    func invalidate() {
        cancelOperation()
        state = .idle
    }

    private var stateIdentity: AccountLifecycleIdentity? {
        switch state {
        case .renaming(let draft), .submittingRename(let draft):
            draft.identity
        case .reopening(let session), .submittingReopen(let session):
            session.identity
        case .loadingReview(let request), .refreshingReview(let request, _):
            AccountLifecycleIdentity(budgetID: request.budgetID, accountID: request.accountID)
        case .reviewing(let review), .reviewChanged(let review), .submittingReview(let review):
            AccountLifecycleIdentity(
                budgetID: review.identity.budgetID,
                accountID: review.identity.accountID
            )
        case .failed(let recovery, _):
            switch recovery {
            case .rename(let draft): draft.identity
            case .reopen(let session): session.identity
            case .review(let request):
                AccountLifecycleIdentity(budgetID: request.budgetID, accountID: request.accountID)
            }
        case .idle, .completed:
            nil
        }
    }

    private func admitWrite(_ requestGeneration: Int, opening: Int, current: Int) -> Bool {
        guard generation == requestGeneration, !Task.isCancelled else { return false }
        guard opening == current else {
            invalidate()
            return false
        }
        return true
    }

    private func beginOperation() -> Int {
        dismissDeleteConfirmation()
        operationTask?.cancel()
        generation &+= 1
        return generation
    }

    private func cancelOperation() {
        dismissDeleteConfirmation()
        operationTask?.cancel()
        operationTask = nil
        generation &+= 1
    }

    private func finishOperation(_ requestGeneration: Int) {
        guard generation == requestGeneration else { return }
        operationTask = nil
    }

    private func isCurrent(
        _ requestGeneration: Int,
        identity: AccountLifecycleIdentity
    ) -> Bool {
        !Task.isCancelled && generation == requestGeneration && stateIdentity == identity
    }

    /// The failure to show, or nil for a cancellation, which shows none. A
    /// write passes its own sentence for the refusals `sanitizedMessage` hides.
    private func message(for error: Error, writeFallback: String?) -> String? {
        if let commandError = error as? AccountLifecycleCommandError {
            return commandError.localizedDescription
        }
        guard let writeFallback else { return error.userFacingMessage }
        return error.isCancellation ? nil : error.sanitizedMessage(fallback: writeFallback)
    }
}

private extension AccountLifecycleState {
    var isReviewingWithoutSubmission: Bool {
        switch self {
        case .reviewing, .reviewChanged:
            true
        default:
            false
        }
    }
}
