import Foundation
import Testing
@testable import Actualist

@MainActor
struct TransactionEditorMutationCoordinatorTests {
    @Test func reconciledEditRequiresReviewThenPassesExactAuthorization() async {
        let review = self.review(target: ["txn"])
        let repository = RecordingTransactionRepository(reconciliationReview: review)
        let coordinator = TransactionEditorMutationCoordinator(transaction: transaction())

        let first = await coordinator.submit(
            validation: .valid,
            draft: draft(),
            budgetID: "budget",
            repository: repository
        )

        #expect(first == .awaitingReview)
        #expect(coordinator.presentation?.intent == .update)
        #expect(coordinator.presentation?.title == "Edit Reconciled Transaction?")
        #expect(coordinator.beginConfirmation())

        let confirmed = await coordinator.confirmPending(
            validation: .valid,
            draft: draft(),
            date: Date(timeIntervalSince1970: 1_783_070_400),
            budgetID: "budget",
            repository: repository,
            reconciliationRepository: RecordingReconciliationRepository(),
            deleteReview: TransactionRuleDeleteReview(),
            didMutate: {}
        )

        #expect(confirmed == .saved)
        #expect(await repository.recordedUpdateAuthorizations().count == 2)
        #expect(await repository.recordedUpdateAuthorizations().last! == review.authorization)
    }

    @Test func updateCarriesTheLoadedTransactionAsTheDiffBaseline() async {
        let repository = RecordingTransactionRepository()
        let loaded = transaction()
        let coordinator = TransactionEditorMutationCoordinator(transaction: loaded)

        let outcome = await coordinator.submit(
            validation: .valid,
            draft: draft(),
            budgetID: "budget",
            repository: repository
        )

        #expect(outcome == .saved)
        #expect(await repository.recordedUpdateBaselines() == [loaded])
    }

    @Test func reconciledClearRequestsUnlockAndPreservesClearedState() async throws {
        let review = self.review(target: ["txn", "child"])
        let repository = RecordingReconciliationRepository(reviews: [review])
        let coordinator = TransactionEditorMutationCoordinator(transaction: transaction())

        let displayedCleared = try await coordinator.requestClearedChange(
            false,
            budgetID: "budget",
            reconciliationRepository: repository
        )

        #expect(displayedCleared)
        #expect(coordinator.presentation?.intent == .unlock)
        #expect(coordinator.presentation?.message.contains("stays cleared") == true)
        #expect(coordinator.beginConfirmation())

        let outcome = await coordinator.confirmPending(
            validation: .valid,
            draft: nil,
            date: Date(timeIntervalSince1970: 1_783_070_400),
            budgetID: "budget",
            repository: RecordingTransactionRepository(),
            reconciliationRepository: repository,
            deleteReview: TransactionRuleDeleteReview(),
            didMutate: {}
        )

        #expect(outcome == .unlocked)
        #expect(!coordinator.isTransactionReconciled)
        #expect(repository.unlockedTransactionIDs == ["txn"])
    }

    @Test func ruleDeleteChainsIntoReconciledWarningBeforeDeletion() async {
        let review = self.review(target: [], paired: ["paired"])
        let repository = RecordingTransactionRepository(reconciliationReview: review)
        let coordinator = TransactionEditorMutationCoordinator(transaction: transaction())
        let ruleDelete = TransactionRuleDeleteReview()
        ruleDelete.consider(TransactionRulePreview(
            categoryID: nil,
            notes: nil,
            deletesTransaction: true
        ))

        let first = await coordinator.confirmRuleDelete(
            date: Date(timeIntervalSince1970: 1_783_070_400),
            budgetID: "budget",
            repository: repository,
            deleteReview: ruleDelete,
            didDelete: {}
        )

        #expect(first == .awaitingReview)
        #expect(coordinator.presentation?.intent == .ruleDelete)
        #expect(coordinator.presentation?.message.contains("other side of this transfer") == true)
        #expect(coordinator.beginConfirmation())

        let confirmed = await coordinator.confirmPending(
            validation: .valid,
            draft: draft(),
            date: Date(timeIntervalSince1970: 1_783_070_400),
            budgetID: "budget",
            repository: repository,
            reconciliationRepository: RecordingReconciliationRepository(),
            deleteReview: ruleDelete,
            didMutate: {}
        )

        #expect(confirmed == .saved)
        #expect(await repository.recordedDeleteAuthorizations().last! == review.authorization)
    }

    @Test func cancelledRuleDeleteReportsCancellation() async {
        let repository = RecordingTransactionRepository(createError: CancellationError())
        let coordinator = TransactionEditorMutationCoordinator(transaction: transaction())
        let ruleDelete = matchingRuleDelete()

        let outcome = await coordinator.confirmRuleDelete(
            date: Date(timeIntervalSince1970: 1_783_070_400),
            budgetID: "budget",
            repository: repository,
            deleteReview: ruleDelete,
            didDelete: {}
        )

        #expect(outcome == .cancelled)
        #expect(coordinator.state == .idle)
        #expect(ruleDelete.isReviewPresented)
        #expect(await repository.recordedDeleteAuthorizations().count == 1)
    }

    @Test func refusedRuleDeleteShowsTheWriteFallback() async {
        let repository = RecordingTransactionRepository(
            createError: LocalFirstError.invalidLocalWrite("internal detail")
        )
        let coordinator = TransactionEditorMutationCoordinator(transaction: transaction())

        let outcome = await coordinator.confirmRuleDelete(
            date: Date(timeIntervalSince1970: 1_783_070_400),
            budgetID: "budget",
            repository: repository,
            deleteReview: matchingRuleDelete(),
            didDelete: {}
        )

        #expect(outcome == .failed("The transaction was not deleted. Try again."))
    }

    @Test func cancelledUnlockReturnsToTheReview() async throws {
        let repository = RecordingReconciliationRepository(
            reviews: [review(target: ["txn"])], unlockError: CancellationError()
        )
        let coordinator = TransactionEditorMutationCoordinator(transaction: transaction())
        _ = try await coordinator.requestClearedChange(false, budgetID: "budget", reconciliationRepository: repository)
        let presentation = try #require(coordinator.presentation)
        #expect(coordinator.beginConfirmation())

        let outcome = await confirmUnlock(coordinator, repository: repository)

        #expect(outcome == .cancelled)
        #expect(coordinator.state == .reviewing(presentation))
        #expect(coordinator.isTransactionReconciled)
        #expect(repository.unlockedTransactionIDs == ["txn"])
    }

    @Test func refusedUnlockShowsTheWriteFallback() async throws {
        let repository = RecordingReconciliationRepository(
            reviews: [review(target: ["txn"])], unlockError: LocalFirstError.invalidLocalWrite("internal detail")
        )
        let coordinator = TransactionEditorMutationCoordinator(transaction: transaction())
        _ = try await coordinator.requestClearedChange(false, budgetID: "budget", reconciliationRepository: repository)
        #expect(coordinator.beginConfirmation())

        let outcome = await confirmUnlock(coordinator, repository: repository)

        #expect(outcome == .failed("The transaction was not unlocked. Try again."))
        #expect(coordinator.isTransactionReconciled)
    }

    private func confirmUnlock(
        _ coordinator: TransactionEditorMutationCoordinator,
        repository: RecordingReconciliationRepository
    ) async -> TransactionEditorMutationCoordinator.Outcome {
        await coordinator.confirmPending(
            validation: .valid,
            draft: nil,
            date: Date(timeIntervalSince1970: 1_783_070_400),
            budgetID: "budget",
            repository: RecordingTransactionRepository(),
            reconciliationRepository: repository,
            deleteReview: TransactionRuleDeleteReview(),
            didMutate: {}
        )
    }

    private func matchingRuleDelete() -> TransactionRuleDeleteReview {
        let ruleDelete = TransactionRuleDeleteReview()
        ruleDelete.consider(TransactionRulePreview(
            categoryID: nil,
            notes: nil,
            deletesTransaction: true
        ))
        return ruleDelete
    }

    private func review(
        target: [String],
        paired: [String] = []
    ) -> ReconciledTransactionMutationReview {
        ReconciledTransactionMutationReview(
            transactionID: "txn",
            targetReconciledTransactionIDs: target,
            pairedReconciledTransactionIDs: paired
        )
    }

    private func transaction() -> ActualTransaction {
        ActualTransaction(
            id: "txn",
            account: "checking",
            date: "2026-06-14",
            amount: -1_234,
            payee: "coffee",
            payeeName: "Coffee Shop",
            importedPayee: nil,
            category: "groceries",
            notes: nil,
            cleared: .bool(true),
            reconciled: true
        )
    }

    private func draft() -> TransactionDraft {
        var draft = TransactionDraft(
            accountID: "checking",
            date: Date(timeIntervalSince1970: 1_783_070_400),
            amountMinorUnits: -1_234,
            payeeID: "coffee",
            payeeName: "Coffee Shop",
            categoryID: "groceries",
            notes: "Edited",
            cleared: true,
            isTransfer: false
        )
        draft.reconciled = true
        return draft
    }
}
