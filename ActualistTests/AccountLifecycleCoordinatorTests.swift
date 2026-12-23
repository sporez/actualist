import Foundation
import Testing
@testable import Actualist

@MainActor
struct AccountLifecycleCoordinatorTests {
    @Test func renameValidatesInputAndPublishesAppliedOutcome() async throws {
        let repository = LifecycleCoordinatorRepository()
        let coordinator = AccountLifecycleCoordinator()
        var mutation: AccountLifecycleOutcome?
        coordinator.beginRename(
            identity: identity,
            account: openAccount,
            existingAccounts: [openAccount, savingsAccount]
        )

        coordinator.updateRenameName(" Savings ")
        coordinator.submitRename(repository: repository, currentSessionGeneration: { 1 }) { _, outcome in mutation = outcome }
        #expect(repository.renameCalls == 0)
        #expect(coordinator.renameDraft?.validationError == .duplicateName("Savings"))

        coordinator.updateRenameName(" Daily Spending ")
        coordinator.submitRename(repository: repository, currentSessionGeneration: { 1 }) { _, outcome in mutation = outcome }
        await ObservedTestState {
            if case .completed = coordinator.state { return true }
            return false
        }.wait()

        #expect(repository.renameCalls == 1)
        #expect(repository.lastRenameCommand?.newName == "Daily Spending")
        #expect(mutation?.account.name == "Daily Spending")
        #expect(coordinator.successFeedback == 1)
    }

    @Test func duplicateRenameIntentIsSerializedWhileRepositoryIsSuspended() async throws {
        let repository = LifecycleCoordinatorRepository()
        repository.suspendRename = true
        let coordinator = AccountLifecycleCoordinator()
        coordinator.beginRename(
            identity: identity,
            account: openAccount,
            existingAccounts: [openAccount]
        )
        coordinator.updateRenameName("Daily Spending")

        let operation = try #require(coordinator.submitRename(repository: repository, currentSessionGeneration: { 1 }) { _, _ in })
        coordinator.submitRename(repository: repository, currentSessionGeneration: { 1 }) { _, _ in }
        do {
            try await repository.waitForRenameStart()
        } catch {
            coordinator.cancel()
            repository.releasePendingResponses()
            await operation.value
            throw error
        }
        #expect(repository.renameCalls == 1)
        #expect(coordinator.isSubmitting)

        repository.finishRename(with: .applied(outcome(
            operation: .rename,
            account: AccountLifecycleAccount(
                id: "checking",
                name: "Daily Spending",
                offBudget: false,
                isClosed: false,
                accountGroupID: "group"
            )
        )))
        await operation.value
    }

    @Test func renameMutationCallbackCanCancelCompletedWorkflow() async {
        let repository = LifecycleCoordinatorRepository()
        let coordinator = AccountLifecycleCoordinator()
        coordinator.beginRename(
            identity: identity,
            account: openAccount,
            existingAccounts: [openAccount]
        )
        coordinator.updateRenameName("Daily Spending")

        let operation = coordinator.submitRename(repository: repository, currentSessionGeneration: { 1 }) { _, _ in
            coordinator.cancel()
        }
        #expect(operation != nil)
        await operation?.value

        #expect(coordinator.state == .idle)
    }

    @Test func renameMutationCallbackCanBeginNewWorkflow() async {
        let repository = LifecycleCoordinatorRepository()
        let coordinator = AccountLifecycleCoordinator()
        coordinator.beginRename(
            identity: identity,
            account: openAccount,
            existingAccounts: [openAccount]
        )
        coordinator.updateRenameName("Daily Spending")

        let operation = coordinator.submitRename(repository: repository, currentSessionGeneration: { 1 }) { _, _ in
            coordinator.beginReopen(identity: self.identity, account: self.closedAccount)
        }
        #expect(operation != nil)
        await operation?.value

        #expect(coordinator.state == .reopening(AccountReopenSession(
            identity: identity,
            account: closedAccount
        )))
    }

    @Test func peerCompletedReopenCompletesWithoutPublishingMutation() async throws {
        let repository = LifecycleCoordinatorRepository()
        repository.reopenResult = .noChange(outcome(operation: .reopen, account: openAccount))
        let coordinator = AccountLifecycleCoordinator()
        var mutationCount = 0
        coordinator.beginReopen(identity: identity, account: closedAccount)

        coordinator.confirmReopen(repository: repository, currentSessionGeneration: { 1 }) { _, _ in mutationCount += 1 }
        await ObservedTestState {
            if case .completed = coordinator.state { return true }
            return false
        }.wait()

        #expect(repository.reopenCalls == 1)
        #expect(repository.lastReopenCommand == AccountReopenCommand(
            accountID: "checking",
            expectedClosed: true
        ))
        #expect(mutationCount == 0)
        #expect(coordinator.successFeedback == 0)
    }

    @Test func reopenMutationCallbackCanCancelCompletedWorkflow() async {
        let repository = LifecycleCoordinatorRepository()
        let coordinator = AccountLifecycleCoordinator()
        coordinator.beginReopen(identity: identity, account: closedAccount)

        let operation = coordinator.confirmReopen(repository: repository, currentSessionGeneration: { 1 }) { _, _ in
            coordinator.cancel()
        }
        #expect(operation != nil)
        await operation?.value

        #expect(coordinator.state == .idle)
    }

    @Test func reopenMutationCallbackCanBeginNewWorkflow() async {
        let repository = LifecycleCoordinatorRepository()
        let coordinator = AccountLifecycleCoordinator()
        coordinator.beginReopen(identity: identity, account: closedAccount)

        let operation = coordinator.confirmReopen(repository: repository, currentSessionGeneration: { 1 }) { _, _ in
            coordinator.beginRename(
                identity: self.identity,
                account: self.openAccount,
                existingAccounts: [self.openAccount]
            )
        }
        #expect(operation != nil)
        await operation?.value

        #expect(coordinator.renameDraft?.identity == identity)
    }

    @Test func reviewLoadAndRetryKeepOneExplicitRecoveryState() async throws {
        let repository = LifecycleCoordinatorRepository()
        repository.reviewError = AccountLifecycleCommandError.missingTransactionSchema
        let coordinator = AccountLifecycleCoordinator()
        let request = AccountLifecycleReviewRequest(
            budgetID: "budget",
            accountID: "checking",
            requestedAction: .close(destinationAccountID: nil, categoryID: nil)
        )

        coordinator.loadReview(request: request, repository: repository)
        await ObservedTestState { coordinator.errorMessage != nil }.wait()
        #expect(coordinator.errorMessage == "Account changes are not available for this budget.")

        repository.reviewError = nil
        repository.reviewResult = review(request: request)
        coordinator.retry(repository: repository)
        await ObservedTestState { coordinator.review != nil }.wait()

        #expect(repository.reviewCalls == 2)
        #expect(coordinator.review?.identity.accountID == "checking")
    }

    @Test func closeConfirmationPublishesMutationAndReplacesStaleReview() async throws {
        let repository = LifecycleCoordinatorRepository()
        let coordinator = AccountLifecycleCoordinator()
        let request = AccountLifecycleReviewRequest(
            budgetID: "budget",
            accountID: "checking",
            requestedAction: .close(destinationAccountID: nil, categoryID: nil)
        )
        let initial = review(request: request)
        repository.reviewResult = initial
        coordinator.loadReview(request: request, repository: repository)
        await ObservedTestState { coordinator.review != nil }.wait()

        let replacement = review(request: request)
        repository.closeResult = .reviewChanged(replacement)
        let stale = try #require(coordinator.confirmReview(repository: repository, currentSessionGeneration: { 1 }) { _, _ in
            Issue.record("A replacement review must not publish a mutation")
        })
        await stale.value
        #expect(coordinator.review == replacement)
        #expect(coordinator.didReplaceReview)
        #expect(repository.closeCalls == 1)
        #expect(coordinator.successFeedback == 0)

        repository.closeResult = .applied(outcome(operation: .close, account: closedAccount))
        var mutation: AccountLifecycleOutcome?
        let applied = try #require(coordinator.confirmReview(repository: repository, currentSessionGeneration: { 1 }) { _, outcome in
            mutation = outcome
        })
        // Cancel from the sheet cannot discard an in-flight close or its outcome.
        coordinator.cancel()
        #expect(coordinator.isSubmitting)
        await applied.value
        #expect(mutation?.operation == .close)
        #expect(repository.closeCalls == 2)
        #expect(coordinator.successFeedback == 1)
    }

    @Test func accountOrBudgetContextChangeCancelsPresentedWorkflow() async throws {
        let coordinator = AccountLifecycleCoordinator()
        coordinator.beginReopen(identity: identity, account: closedAccount)

        coordinator.contextDidChange(to: AccountLifecycleIdentity(
            budgetID: "other-budget",
            accountID: "checking"
        ))

        #expect(coordinator.state == .idle)

        let repository = LifecycleCoordinatorRepository()
        let opening = { @MainActor in repository.sessionGeneration }
        coordinator.beginRename(identity: identity, account: openAccount, existingAccounts: [openAccount])
        coordinator.updateRenameName("Daily Spending")
        let rename = try #require(coordinator.submitRename(repository: repository, currentSessionGeneration: opening) { _, _ in })
        repository.sessionGeneration += 1
        await rename.value
        #expect(repository.renameCalls == 0 && coordinator.state == .idle)

        coordinator.beginReopen(identity: identity, account: closedAccount)
        let reopen = try #require(coordinator.confirmReopen(repository: repository, currentSessionGeneration: opening) { _, _ in })
        repository.sessionGeneration += 1
        await reopen.value
        #expect(repository.reopenCalls == 0 && coordinator.state == .idle)

        let request = AccountLifecycleReviewRequest(
            budgetID: identity.budgetID, accountID: identity.accountID,
            requestedAction: .close(destinationAccountID: nil, categoryID: nil)
        )
        repository.reviewResult = review(request: request)
        await coordinator.loadReview(request: request, repository: repository)?.value
        let close = try #require(coordinator.confirmReview(repository: repository, currentSessionGeneration: opening) { _, _ in })
        repository.sessionGeneration += 1
        await close.value
        #expect(repository.closeCalls == 0 && coordinator.state == .idle)
    }

    @Test func suspendedLateRenameSuccessCannotRestoreChangedContext() async throws {
        let repository = LifecycleCoordinatorRepository()
        repository.suspendRename = true
        let coordinator = AccountLifecycleCoordinator()
        var mutationCount = 0
        coordinator.beginRename(
            identity: identity,
            account: openAccount,
            existingAccounts: [openAccount]
        )
        coordinator.updateRenameName("Daily Spending")
        let operation = try #require(coordinator.submitRename(repository: repository, currentSessionGeneration: { 1 }) { _, _ in
            mutationCount += 1
        })
        do {
            try await repository.waitForRenameStart()
        } catch {
            coordinator.cancel()
            repository.releasePendingResponses()
            await operation.value
            throw error
        }

        coordinator.contextDidChange(to: AccountLifecycleIdentity(
            budgetID: "other-budget",
            accountID: "checking"
        ))
        repository.finishRename(with: .applied(outcome(
            operation: .rename,
            account: AccountLifecycleAccount(
                id: "checking",
                name: "Daily Spending",
                offBudget: false,
                isClosed: false,
                accountGroupID: "group"
            )
        )))
        await operation.value

        #expect(coordinator.state == .idle)
        #expect(mutationCount == 0)
    }

    @Test func sampleValuesRefusesWorkflowBeginsAndSubmission() async {
        let repository = LifecycleCoordinatorRepository()
        let coordinator = AccountLifecycleCoordinator(isPrivacyModeEnabled: true)
        let request = AccountLifecycleReviewRequest(
            budgetID: "budget",
            accountID: "checking",
            requestedAction: .close(destinationAccountID: nil, categoryID: nil)
        )

        coordinator.beginRename(
            identity: identity,
            account: openAccount,
            existingAccounts: [openAccount]
        )
        coordinator.beginReopen(identity: identity, account: closedAccount)
        coordinator.loadReview(request: request, repository: repository)
        let renameOperation = coordinator.submitRename(repository: repository, currentSessionGeneration: { 1 }) { _, _ in }
        let reopenOperation = coordinator.confirmReopen(repository: repository, currentSessionGeneration: { 1 }) { _, _ in }

        #expect(coordinator.state == .idle)
        #expect(renameOperation == nil)
        #expect(reopenOperation == nil)
        #expect(repository.renameCalls == 0)
        #expect(repository.reopenCalls == 0)
        #expect(repository.reviewCalls == 0)
    }

    @Test func enablingSampleValuesCancelsSuspendedMutationAndRejectsLateSuccess() async throws {
        let repository = LifecycleCoordinatorRepository()
        repository.suspendReopen = true
        let coordinator = AccountLifecycleCoordinator()
        var mutationCount = 0
        coordinator.beginReopen(identity: identity, account: closedAccount)
        let operation = try #require(coordinator.confirmReopen(repository: repository, currentSessionGeneration: { 1 }) { _, _ in
            mutationCount += 1
        })
        do {
            try await repository.waitForReopenStart()
        } catch {
            coordinator.cancel()
            repository.releasePendingResponses()
            await operation.value
            throw error
        }

        coordinator.updatePrivacyMode(true)
        repository.finishReopen(with: .applied(outcome(
            operation: .reopen,
            account: openAccount
        )))
        await operation.value

        #expect(coordinator.isPrivacyModeEnabled)
        #expect(coordinator.state == .idle)
        #expect(coordinator.reopenSession == nil)
        #expect(mutationCount == 0)
    }

    private let identity = AccountLifecycleIdentity(budgetID: "budget", accountID: "checking")

    @Test func failedRenameRequiresReviewAgainBeforeEditingOrResubmitting() async throws {
        let repository = LifecycleCoordinatorRepository()
        repository.mutationError = AccountLifecycleCommandError.reviewChanged
        let coordinator = AccountLifecycleCoordinator()
        coordinator.beginRename(identity: identity, account: openAccount, existingAccounts: [openAccount])
        coordinator.updateRenameName("Daily Spending")
        let failed = try #require(coordinator.submitRename(repository: repository, currentSessionGeneration: { 1 }) { _, _ in })
        await failed.value
        #expect(coordinator.errorMessage != nil)
        #expect(coordinator.successFeedback == 0)
        #expect(!coordinator.canEditRename)
        #expect(!coordinator.canSubmitRename)
        #expect(AccountLifecyclePresentation.mutationSheet(for: coordinator.state) == .rename)
        coordinator.updateRenameName("Ignored Name")
        #expect(coordinator.renameDraft?.name == "Daily Spending")
        #expect(coordinator.submitRename(repository: repository, currentSessionGeneration: { 1 }) { _, _ in } == nil)
        #expect(repository.renameCalls == 1)

        coordinator.retry(repository: repository)
        #expect(coordinator.canEditRename)
        #expect(coordinator.canSubmitRename)
        repository.mutationError = nil
        coordinator.updateRenameName("Reviewed Name")
        let retried = try #require(coordinator.submitRename(repository: repository, currentSessionGeneration: { 1 }) { _, _ in })
        await retried.value
        #expect(repository.renameCalls == 2)
        #expect(repository.lastRenameCommand?.newName == "Reviewed Name")
        #expect(AccountLifecyclePresentation.mutationSheet(for: coordinator.state) == nil)
    }

    @Test func failedReopenRequiresReviewAgainBeforeResubmitting() async throws {
        let repository = LifecycleCoordinatorRepository()
        repository.mutationError = AccountLifecycleCommandError.reviewChanged
        let coordinator = AccountLifecycleCoordinator()
        coordinator.beginReopen(identity: identity, account: closedAccount)
        let failed = try #require(coordinator.confirmReopen(repository: repository, currentSessionGeneration: { 1 }) { _, _ in })
        await failed.value
        #expect(coordinator.errorMessage != nil)
        #expect(!coordinator.canConfirmReopen)
        #expect(AccountLifecyclePresentation.mutationSheet(for: coordinator.state) == .reopen)
        #expect(coordinator.confirmReopen(repository: repository, currentSessionGeneration: { 1 }) { _, _ in } == nil)
        #expect(repository.reopenCalls == 1)

        coordinator.retry(repository: repository)
        #expect(coordinator.canConfirmReopen)
        repository.mutationError = nil
        let retried = try #require(coordinator.confirmReopen(repository: repository, currentSessionGeneration: { 1 }) { _, _ in })
        await retried.value
        #expect(repository.reopenCalls == 2)
        #expect(AccountLifecyclePresentation.mutationSheet(for: coordinator.state) == nil)
    }

    @Test func cancelledRenameReturnsToEditingWithoutAMessage() async throws {
        let repository = LifecycleCoordinatorRepository()
        repository.mutationError = CancellationError()
        let coordinator = AccountLifecycleCoordinator()
        var mutationCount = 0
        coordinator.beginRename(identity: identity, account: openAccount, existingAccounts: [openAccount])
        coordinator.updateRenameName("Daily Spending")
        let draft = try #require(coordinator.renameDraft)

        let operation = try #require(coordinator.submitRename(repository: repository, currentSessionGeneration: { 1 }) { _, _ in
            mutationCount += 1
        })
        await operation.value

        #expect(repository.renameCalls == 1)
        #expect(coordinator.state == .renaming(draft))
        #expect(coordinator.errorMessage == nil)
        #expect(coordinator.successFeedback == 0)
        #expect(mutationCount == 0)
    }

    @Test func refusedRenameShowsTheWriteFallback() async throws {
        let repository = LifecycleCoordinatorRepository()
        repository.mutationError = LocalFirstError.invalidLocalWrite("internal detail")
        let coordinator = AccountLifecycleCoordinator()
        coordinator.beginRename(identity: identity, account: openAccount, existingAccounts: [openAccount])
        coordinator.updateRenameName("Daily Spending")
        let draft = try #require(coordinator.renameDraft)

        let operation = try #require(coordinator.submitRename(repository: repository, currentSessionGeneration: { 1 }) { _, _ in })
        await operation.value

        #expect(coordinator.state == .failed(.rename(draft), message: "The account was not renamed. Try again."))
        #expect(coordinator.successFeedback == 0)
    }

    @Test func cancelledReopenReturnsToConfirmationWithoutAMessage() async throws {
        let repository = LifecycleCoordinatorRepository()
        repository.mutationError = CancellationError()
        let coordinator = AccountLifecycleCoordinator()
        var mutationCount = 0
        coordinator.beginReopen(identity: identity, account: closedAccount)
        let session = try #require(coordinator.reopenSession)

        let operation = try #require(coordinator.confirmReopen(repository: repository, currentSessionGeneration: { 1 }) { _, _ in
            mutationCount += 1
        })
        await operation.value

        #expect(repository.reopenCalls == 1)
        #expect(coordinator.state == .reopening(session))
        #expect(coordinator.errorMessage == nil)
        #expect(coordinator.successFeedback == 0)
        #expect(mutationCount == 0)
    }

    @Test func refusedReopenShowsTheWriteFallback() async throws {
        let repository = LifecycleCoordinatorRepository()
        repository.mutationError = LocalFirstError.invalidLocalWrite("internal detail")
        let coordinator = AccountLifecycleCoordinator()
        coordinator.beginReopen(identity: identity, account: closedAccount)
        let session = try #require(coordinator.reopenSession)

        let operation = try #require(coordinator.confirmReopen(repository: repository, currentSessionGeneration: { 1 }) { _, _ in })
        await operation.value

        #expect(coordinator.state == .failed(.reopen(session), message: "The account was not reopened. Try again."))
        #expect(coordinator.successFeedback == 0)
    }

    private var openAccount: AccountLifecycleAccount {
        AccountLifecycleAccount(
            id: "checking",
            name: "Checking",
            offBudget: false,
            isClosed: false,
            accountGroupID: "group"
        )
    }

    private var closedAccount: AccountLifecycleAccount {
        AccountLifecycleAccount(
            id: "checking",
            name: "Checking",
            offBudget: false,
            isClosed: true,
            accountGroupID: "group"
        )
    }

    private var savingsAccount: AccountLifecycleAccount {
        AccountLifecycleAccount(
            id: "savings",
            name: "Savings",
            offBudget: false,
            isClosed: true,
            accountGroupID: nil
        )
    }

    private func outcome(
        operation: AccountLifecycleOperation,
        account: AccountLifecycleAccount
    ) -> AccountLifecycleOutcome {
        AccountLifecycleOutcome(operation: operation, account: account)
    }

    private func review(request: AccountLifecycleReviewRequest) -> AccountLifecycleReview {
        AccountLifecycleReview(
            identity: AccountLifecycleReviewIdentity(
                budgetID: request.budgetID,
                accountID: request.accountID,
                action: request.requestedAction,
                localDay: AccountLifecycleDay(
                    isoDate: "2026-09-27",
                    transactionDate: 20260927
                ),
                sourceFacts: AccountLifecycleSourceFacts(
                    account: openAccount,
                    liveBalance: 0,
                    liveTransactionCount: 1,
                    liveFamilyCount: 1,
                    pairedTransferCount: 0
                ),
                destinationFacts: nil,
                categoryFacts: nil,
                transactionGraphDigest: "graph",
                scheduleDigest: "schedule",
                bankLinkIdentity: nil
            ),
            account: openAccount,
            liveBalance: 0,
            liveTransactionCount: 1,
            liveFamilyCount: 1,
            pairedTransferCount: 0,
            bankLink: nil,
            activeScheduleReferences: [],
            eligibleDestinations: [],
            eligibleCategories: [],
            resolvedAction: .closeAtZero,
            blockers: []
        )
    }
}

@MainActor
private final class LifecycleCoordinatorRepository: AccountLifecycleRepositoryProtocol {
    var sessionGeneration = 1
    var suspendRename = false
    var suspendReopen = false
    var renameResult: AccountLifecycleMutationResult?
    var reopenResult: AccountLifecycleMutationResult?
    var closeResult: AccountLifecycleCommitResult?
    var reviewResult: AccountLifecycleReview?
    var reviewError: Error?
    var mutationError: Error?
    private(set) var renameCalls = 0
    private(set) var reopenCalls = 0
    private(set) var reviewCalls = 0
    private(set) var closeCalls = 0
    private(set) var lastRenameCommand: AccountRenameCommand?
    private(set) var lastReopenCommand: AccountReopenCommand?

    private var renameContinuation: CheckedContinuation<AccountLifecycleMutationResult, any Error>?
    private var reopenContinuation: CheckedContinuation<AccountLifecycleMutationResult, any Error>?
    private let renameStarted = TestLatch()
    private let reopenStarted = TestLatch()

    func accountLifecycleReview(
        request: AccountLifecycleReviewRequest
    ) async throws -> AccountLifecycleReview {
        reviewCalls += 1
        if let reviewError { throw reviewError }
        guard let reviewResult else {
            throw AccountLifecycleCommandError.invalidPreparedMutation
        }
        return reviewResult
    }

    func renameAccountAndRefresh(
        budgetID: String,
        command: AccountRenameCommand
    ) async throws -> AccountLifecycleMutationResult {
        renameCalls += 1
        lastRenameCommand = command
        if let mutationError { throw mutationError }
        renameStarted.trip()
        if suspendRename {
            // Intentionally ignores cancellation until the test releases the
            // response so late-result rejection remains under test.
            return try await withCheckedThrowingContinuation { renameContinuation = $0 }
        }
        return renameResult ?? .applied(AccountLifecycleOutcome(
            operation: .rename,
            account: AccountLifecycleAccount(
                id: command.accountID,
                name: command.newName,
                offBudget: false,
                isClosed: false,
                accountGroupID: "group"
            )
        ))
    }

    func reopenAccountAndRefresh(
        budgetID: String,
        command: AccountReopenCommand
    ) async throws -> AccountLifecycleMutationResult {
        reopenCalls += 1
        lastReopenCommand = command
        if let mutationError { throw mutationError }
        reopenStarted.trip()
        if suspendReopen {
            // Intentionally ignores cancellation until the test releases the
            // response so late-result rejection remains under test.
            return try await withCheckedThrowingContinuation { reopenContinuation = $0 }
        }
        return reopenResult ?? .applied(AccountLifecycleOutcome(
            operation: .reopen,
            account: AccountLifecycleAccount(
                id: command.accountID,
                name: "Checking",
                offBudget: false,
                isClosed: false,
                accountGroupID: "group"
            )
        ))
    }

    func commitAccountLifecycleAndRefresh(
        reviewed: AccountLifecycleReview
    ) async throws -> AccountLifecycleCommitResult {
        closeCalls += 1
        if let mutationError { throw mutationError }
        return closeResult ?? .applied(AccountLifecycleOutcome(
            operation: .close,
            account: AccountLifecycleAccount(
                id: reviewed.account.id,
                name: reviewed.account.name,
                offBudget: reviewed.account.offBudget,
                isClosed: true,
                accountGroupID: reviewed.account.accountGroupID
            )
        ))
    }

    func waitForRenameStart() async throws {
        try await waitForLifecycleLatch(renameStarted, description: "rename request")
    }

    func finishRename(with result: AccountLifecycleMutationResult) {
        suspendRename = false
        renameContinuation?.resume(returning: result)
        renameContinuation = nil
    }

    func waitForReopenStart() async throws {
        try await waitForLifecycleLatch(reopenStarted, description: "reopen request")
    }

    func finishReopen(with result: AccountLifecycleMutationResult) {
        suspendReopen = false
        reopenContinuation?.resume(returning: result)
        reopenContinuation = nil
    }

    func releasePendingResponses() {
        suspendRename = false
        suspendReopen = false
        renameContinuation?.resume(throwing: CancellationError())
        renameContinuation = nil
        reopenContinuation?.resume(throwing: CancellationError())
        reopenContinuation = nil
    }
}

private struct LifecycleLatchTimeout: LocalizedError {
    let description: String

    var errorDescription: String? {
        "Timed out waiting for \(description)."
    }
}

@MainActor
private func waitForLifecycleLatch(
    _ latch: TestLatch,
    description: String
) async throws {
    try await latch.waitOrThrow(timeoutError: LifecycleLatchTimeout(description: description))
}
