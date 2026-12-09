import Foundation
import Observation

@MainActor
@Observable
final class TransactionEditorMutationCoordinator {
    enum State: Hashable, Sendable {
        case idle
        case loadingUnlock
        case reviewing(ReconciledTransactionMutationPresentation)
        case confirming(ReconciledTransactionMutationPresentation)
        case unlocking(ReconciledTransactionMutationPresentation)
    }

    enum Outcome: Equatable {
        case saved
        case unlocked
        case awaitingReview
        case failed(String)
        case cancelled
    }

    let transactionID: String?
    private let baseline: ActualTransaction?
    let originalAccountID: String?
    let originalMonth: String?

    private(set) var state: State = .idle
    private(set) var isTransactionReconciled: Bool
    private let submission = TransactionEditorSubmissionCoordinator()
    /// Lives as long as this coordinator, which the editor view model creates
    /// once per presentation, so every Save attempt of a create reuses it.
    private let newTransactionID: String
    @ObservationIgnored private var generation = OperationGeneration()

    init(transaction: ActualTransaction?, newTransactionID: String = UUID().uuidString) {
        self.newTransactionID = newTransactionID
        transactionID = transaction?.id
        baseline = transaction
        originalAccountID = transaction?.account
        originalMonth = transaction?.date.actualYearMonth
        isTransactionReconciled = transaction?.reconciled ?? false
    }

    var isEditing: Bool {
        originalAccountID != nil
    }

    var submissionState: TransactionSubmissionState {
        submission.submissionState
    }

    var isSubmitting: Bool {
        submission.isSubmitting
    }

    var presentation: ReconciledTransactionMutationPresentation? {
        switch state {
        case .reviewing(let presentation):
            presentation
        case .idle, .loadingUnlock, .confirming, .unlocking:
            nil
        }
    }

    var isBusy: Bool {
        switch state {
        case .loadingUnlock, .confirming, .unlocking:
            true
        case .idle, .reviewing:
            submission.isSubmitting
        }
    }

    func submit(
        validation: TransactionSplitValidation,
        draft: TransactionDraft?,
        budgetID: String,
        repository: any TransactionRepositoryProtocol,
        authorization: ReconciledTransactionMutationAuthorization? = nil
    ) async -> Outcome {
        switch submission.preflight(
            validation: validation,
            draft: draft,
            editingIdentity: editingIdentity
        ) {
        case .proceed(let identity, let draft):
            switch await submission.execute(
                editingIdentity: identity,
                draft: draft,
                budgetID: budgetID,
                reconciliationAuthorization: authorization,
                repository: repository
            ) {
            case .succeeded:
                state = .idle
                return .saved
            case .requiresReconciledReview(let review):
                present(review, intent: .update)
                return .awaitingReview
            case .failed(let message):
                return .failed(message)
            case .cancelled:
                return .cancelled
            }
        case .rejectedSplitOverflow(let message):
            return .failed(message)
        case .rejectedSplitMismatch,
             .rejectedInvalidDraft,
             .rejectedAlreadySubmitting,
             .rejectedInvalidEditingIdentity:
            return .cancelled
        }
    }

    func confirmRuleDelete(
        date: Date,
        budgetID: String,
        repository: any TransactionRepositoryProtocol,
        deleteReview: TransactionRuleDeleteReview,
        authorization: ReconciledTransactionMutationAuthorization? = nil,
        didDelete: @escaping @MainActor @Sendable () async -> Void
    ) async -> Outcome {
        switch await deleteReview.confirmDeletion(
            transactionID: transactionID,
            accountID: originalAccountID,
            date: date,
            budgetID: budgetID,
            reconciliationAuthorization: authorization,
            repository: repository,
            didDelete: didDelete
        ) {
        case .success:
            state = .idle
            return .saved
        case .failure(let error):
            if case .confirmationRequired(let review) = error as? ReconciledTransactionMutationError {
                present(review, intent: .ruleDelete)
                return .awaitingReview
            }
            guard !error.isCancellation else { return .cancelled }
            return .failed(error.sanitizedMessage(fallback: "The transaction was not deleted. Try again."))
        }
    }

    func requestClearedChange(
        _ isCleared: Bool,
        budgetID: String,
        reconciliationRepository: any AccountReconciliationRepositoryProtocol
    ) async throws -> Bool {
        guard !isCleared, isTransactionReconciled,
              let transactionID else {
            return isCleared
        }
        let requestGeneration = generation.begin()
        state = .loadingUnlock
        do {
            let review = try await reconciliationRepository.reconciledMutationReview(
                budgetID: budgetID,
                transactionID: transactionID
            )
            guard generation.isCurrent(requestGeneration, requiringNotCancelled: false) else { return true }
            guard let review, review.targetRequiresUnlock else {
                isTransactionReconciled = false
                state = .idle
                return false
            }
            present(review, intent: .unlock)
            return true
        } catch {
            guard generation.isCurrent(requestGeneration, requiringNotCancelled: false) else { return true }
            state = .idle
            throw error
        }
    }

    func confirmPending(
        validation: TransactionSplitValidation,
        draft: TransactionDraft?,
        date: Date,
        budgetID: String,
        repository: any TransactionRepositoryProtocol,
        reconciliationRepository: any AccountReconciliationRepositoryProtocol,
        deleteReview: TransactionRuleDeleteReview,
        didMutate: @escaping @MainActor @Sendable () async -> Void
    ) async -> Outcome {
        guard let presentation = pendingPresentation else { return .cancelled }
        let outcome: Outcome
        switch presentation.intent {
        case .update:
            outcome = await submit(
                validation: validation,
                draft: draft,
                budgetID: budgetID,
                repository: repository,
                authorization: presentation.review.authorization
            )
        case .ruleDelete:
            outcome = await confirmRuleDelete(
                date: date,
                budgetID: budgetID,
                repository: repository,
                deleteReview: deleteReview,
                authorization: presentation.review.authorization,
                didDelete: didMutate
            )
        case .unlock:
            guard let transactionID, let originalAccountID else { return .cancelled }
            state = .unlocking(presentation)
            do {
                _ = try await reconciliationRepository.unlockReconciledTransactionAndRefresh(
                    budgetID: budgetID,
                    accountID: originalAccountID,
                    transactionID: transactionID
                )
                isTransactionReconciled = false
                state = .idle
                await didMutate()
                outcome = .unlocked
            } catch {
                outcome = error.isCancellation
                    ? .cancelled
                    : .failed(error.sanitizedMessage(fallback: "The transaction was not unlocked. Try again."))
            }
        case .delete, .categorize:
            outcome = .cancelled
        }
        if case .confirming = state {
            state = .reviewing(presentation)
        } else if case .unlocking = state {
            state = .reviewing(presentation)
        }
        return outcome
    }

    func beginConfirmation() -> Bool {
        guard case .reviewing(let presentation) = state else { return false }
        state = .confirming(presentation)
        return true
    }

    func dismissReview() {
        guard case .reviewing = state else { return }
        generation.begin()
        state = .idle
    }

    func cancel() {
        generation.begin()
        submission.cancel()
        state = .idle
    }

    private var editingIdentity: TransactionEditorSubmissionCoordinator.EditingIdentity? {
        if !isEditing { return .creating(transactionID: newTransactionID) }
        guard let transactionID, let originalAccountID, let originalMonth else { return nil }
        return .updating(
            transactionID: transactionID,
            originalAccountID: originalAccountID,
            originalMonth: originalMonth,
            baseline: baseline
        )
    }

    private var pendingPresentation: ReconciledTransactionMutationPresentation? {
        switch state {
        case .reviewing(let presentation),
             .confirming(let presentation),
             .unlocking(let presentation):
            presentation
        case .idle, .loadingUnlock:
            nil
        }
    }

    private func present(
        _ review: ReconciledTransactionMutationReview,
        intent: ReconciledTransactionMutationIntent
    ) {
        state = .reviewing(.make(review: review, intent: intent))
    }
}
