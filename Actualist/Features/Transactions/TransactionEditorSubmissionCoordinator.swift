import Foundation
import Observation

/// Submission lifecycle for `TransactionEditorSubmissionCoordinator`.
enum TransactionSubmissionState: Equatable {
    case draft
    case submitting
    case refetching
    case clean
    case failed(String)
}

/// Observable submission state machine for the transaction editor.
///
/// Owns the create-vs-update identity, duplicate-submit rejection,
/// `.submitting` → `.refetching` → `.clean` sequencing, retryable `.failed`,
/// and a generation-based stale-result guard so a late completion callback after
/// a budget switch or editor dismissal is a no-op. The editor view model
/// composes this coordinator and maps its outcomes to its broader
/// `errorMessage` surface; this type owns submission state only.
@MainActor
@Observable
final class TransactionEditorSubmissionCoordinator {
    /// The authoritative submission status the editor view reads.
    private(set) var submissionState: TransactionSubmissionState = .draft

    /// Increments on every accepted submission and on `cancel()`/`reset()`.
    /// Late `willRefetch`/`complete`/`fail` callbacks carrying a stale token
    /// are ignored so a superseded submit cannot mutate the current state.
    @ObservationIgnored
    private var generation = OperationGeneration()

    var isSubmitting: Bool {
        switch submissionState {
        case .submitting, .refetching:
            true
        case .draft, .clean, .failed:
            false
        }
    }

    enum EditingIdentity: Equatable, Sendable {
        /// `transactionID` is minted once per editor presentation so a repeated
        /// Save after an ambiguous outcome cannot create a second transaction.
        case creating(transactionID: String)
        /// `baseline` is the transaction the editor loaded; the store diffs the
        /// draft against it so untouched fields are not rewritten.
        case updating(
            transactionID: String,
            originalAccountID: String,
            originalMonth: String,
            baseline: ActualTransaction? = nil
        )
    }

    /// Synchronous preflight outcome. `.proceed` hands back the resolved
    /// identity and draft so the caller does not force-unwrap; every rejected
    /// case leaves the state unchanged except `.rejectedSplitOverflow`, which
    /// transitions to `.failed` to mirror the prior in-line behavior.
    enum Preflight: Equatable {
        case proceed(identity: EditingIdentity, draft: TransactionDraft)
        case rejectedInvalidDraft
        case rejectedSplitMismatch
        case rejectedSplitOverflow(message: String)
        case rejectedAlreadySubmitting
        case rejectedInvalidEditingIdentity
    }

    /// The outcome of `execute(...)`.
    enum Outcome: Equatable {
        case succeeded(TransactionMutationResult?)
        case requiresReconciledReview(ReconciledTransactionMutationReview)
        case failed(message: String)
        case cancelled
    }

    /// Validates the category-split result, the in-flight duplicate guard, the
    /// draft, and the editing identity — in that order (matching the prior
    /// in-line guard sequence). Sets `.failed` and returns
    /// `.rejectedSplitOverflow` for an overflow split; all other rejections
    /// leave the state unchanged.
    func preflight(
        validation: TransactionSplitValidation,
        draft: TransactionDraft?,
        editingIdentity: EditingIdentity?
    ) -> Preflight {
        switch validation {
        case .overflow:
            let message = "The split amounts add up to more than this transaction can hold."
            submissionState = .failed(message)
            return .rejectedSplitOverflow(message: message)
        case .mismatch:
            return .rejectedSplitMismatch
        case .valid:
            break
        }

        guard !isSubmitting else {
            return .rejectedAlreadySubmitting
        }
        guard let draft else {
            return .rejectedInvalidDraft
        }
        guard let editingIdentity else {
            return .rejectedInvalidEditingIdentity
        }

        return .proceed(identity: editingIdentity, draft: draft)
    }

    /// Begins the submission (`.submitting`), runs the create/update call with
    /// a `didCreate`/`didUpdate` callback that transitions to `.refetching`,
    /// then completes to `.clean` or `.failed`. The generation token guards
    /// late callbacks from a superseded submission (see `cancel()`).
    func execute(
        editingIdentity: EditingIdentity,
        draft: TransactionDraft,
        budgetID: String,
        reconciliationAuthorization: ReconciledTransactionMutationAuthorization? = nil,
        repository: any TransactionRepositoryProtocol
    ) async -> Outcome {
        let token = generation.begin()
        submissionState = .submitting

        do {
            let result: TransactionMutationResult
            switch editingIdentity {
            case .creating(let transactionID):
                result = try await repository.createTransactionAndRefresh(
                    draft,
                    budgetID: budgetID,
                    transactionID: transactionID
                ) { [weak self] in
                    await MainActor.run {
                        self?.transitionToRefetching(token: token)
                    }
                }
            case .updating(let transactionID, let originalAccountID, let originalMonth, let baseline):
                result = try await repository.updateTransactionAndRefresh(
                    transactionID,
                    with: draft,
                    budgetID: budgetID,
                    originalAccountID: originalAccountID,
                    originalMonth: originalMonth,
                    reconciliationAuthorization: reconciliationAuthorization,
                    baseline: baseline
                ) { [weak self] in
                    await MainActor.run {
                        self?.transitionToRefetching(token: token)
                    }
                }
            }
            guard generation.isCurrent(token, requiringNotCancelled: false) else { return .cancelled }
            complete(token: token)
            return .succeeded(result)
        } catch {
            guard generation.isCurrent(token, requiringNotCancelled: false) else { return .cancelled }
            if case .confirmationRequired(let review) = error as? ReconciledTransactionMutationError {
                submissionState = .draft
                return .requiresReconciledReview(review)
            }
            guard let message = error.userFacingMessage else {
                submissionState = .draft
                return .cancelled
            }
            fail(token: token, message: message)
            return .failed(message: message)
        }
    }

    /// Cancels any in-flight submission: bumps the generation so late callbacks
    /// are ignored and resets to `.draft`. Used on budget switch / dismissal.
    func cancel() {
        generation.begin()
        submissionState = .draft
    }

    /// Resets to `.draft` (e.g. when preparing the editor for a new transaction).
    func reset() {
        generation.begin()
        submissionState = .draft
    }

    private func transitionToRefetching(token: Int) {
        guard generation.isCurrent(token, requiringNotCancelled: false) else { return }
        submissionState = .refetching
    }

    private func complete(token: Int) {
        guard generation.isCurrent(token, requiringNotCancelled: false) else { return }
        submissionState = .clean
    }

    private func fail(token: Int, message: String) {
        guard generation.isCurrent(token, requiringNotCancelled: false) else { return }
        submissionState = .failed(message)
    }
}
