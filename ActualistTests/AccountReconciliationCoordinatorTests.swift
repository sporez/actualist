import Foundation
import Testing
@testable import Actualist

@MainActor
struct AccountReconciliationCoordinatorTests {
    @Test func startLoadsTargetFromClearedAndCanUseLastSyncedBalance() async throws {
        let repository = ReconciliationCoordinatorRepository(
            snapshots: [snapshot(cleared: 12_345, synced: 15_000)]
        )
        let coordinator = AccountReconciliationCoordinator()

        coordinator.start(identity: identity, currency: .usd, repository: repository) { repository.sessionGeneration }
        await ObservedTestState { coordinator.targetEntry != nil }.wait()

        #expect(coordinator.targetEntry?.input.text == "123.45")
        let presentation = try #require(coordinator.targetPresentation(privacyModeEnabled: false))
        #expect(presentation.lastSyncedBalanceText == BudgetCurrency.usd.formatted(15_000))
        #expect(presentation.lastReconciledText.hasPrefix("Reconciled "))
        coordinator.useLastSyncedBalance()
        #expect(coordinator.targetEntry?.input.text == "150.00")
        coordinator.confirmTarget()
        #expect(coordinator.activeSession?.targetBalance == 15_000)
        #expect(!coordinator.presentsTargetSheet)
    }

    @Test func targetSignToggleKeepsMagnitudeAndAppliesNegativeBalance() async throws {
        let repository = ReconciliationCoordinatorRepository(
            snapshots: [snapshot(cleared: 12_345, synced: -15_000)]
        )
        let coordinator = AccountReconciliationCoordinator()
        coordinator.start(identity: identity, currency: .usd, repository: repository) { repository.sessionGeneration }
        await ObservedTestState { coordinator.targetEntry != nil }.wait()

        coordinator.toggleTargetSign()
        #expect(coordinator.targetEntry?.input.text == "-123.45")
        #expect(coordinator.targetPresentation(privacyModeEnabled: false)?.isNegative == true)
        coordinator.updateTargetText("20.00")
        #expect(coordinator.targetEntry?.input.text == "-20.00")
        coordinator.useLastSyncedBalance()
        #expect(coordinator.targetEntry?.input.text == "-150.00")
        coordinator.confirmTarget()
        #expect(coordinator.activeSession?.targetBalance == -15_000)
    }

    @Test func invalidTargetStaysInEntryWithPreparedMessage() async {
        let repository = ReconciliationCoordinatorRepository(snapshots: [snapshot(cleared: 0)])
        let coordinator = AccountReconciliationCoordinator()
        coordinator.start(identity: identity, currency: .usd, repository: repository) { repository.sessionGeneration }
        await ObservedTestState { coordinator.targetEntry != nil }.wait()

        coordinator.updateTargetText("abc")
        coordinator.confirmTarget()

        #expect(coordinator.activeSession == nil)
        #expect(
            coordinator.targetPresentation(privacyModeEnabled: false)?.validationMessage
                == "Enter a valid balance."
        )
    }

    @Test func sheetDismissalCancelsEntryButNotAConfirmedSession() async {
        let repository = ReconciliationCoordinatorRepository(
            snapshots: [snapshot(cleared: 1_000), snapshot(cleared: 1_000)]
        )
        let coordinator = AccountReconciliationCoordinator()
        coordinator.start(identity: identity, currency: .usd, repository: repository) { repository.sessionGeneration }
        await ObservedTestState { coordinator.targetEntry != nil }.wait()

        coordinator.targetSheetDismissed()
        #expect(coordinator.state == .idle)

        coordinator.start(identity: identity, currency: .usd, repository: repository) { repository.sessionGeneration }
        await ObservedTestState { coordinator.targetEntry != nil }.wait()
        coordinator.confirmTarget()
        coordinator.targetSheetDismissed()

        #expect(coordinator.activeSession?.targetBalance == 1_000)
    }

    @Test func adjustmentSerializesDuplicateIntentAndKeepsFreshDifference() async {
        let repository = ReconciliationCoordinatorRepository(snapshots: [snapshot(cleared: 1_000)])
        repository.suspendsAdjustment = true
        let coordinator = AccountReconciliationCoordinator()
        var mutationCount = 0
        coordinator.start(identity: identity, currency: .usd, repository: repository) { repository.sessionGeneration }
        await ObservedTestState { coordinator.targetEntry != nil }.wait()
        coordinator.updateTargetText("20.00")
        coordinator.confirmTarget()

        coordinator.createAdjustment(repository: repository) { mutationCount += 1 }
        coordinator.createAdjustment(repository: repository) { mutationCount += 1 }
        await repository.waitForAdjustmentCall()

        repository.finishAdjustment(
            with: mutationResult(snapshot: snapshot(cleared: 1_700), changed: true)
        )
        await ObservedTestState { coordinator.submittingAction == nil }.wait()

        #expect(repository.adjustmentCalls == 1)
        #expect(mutationCount == 1)
        #expect(coordinator.activeSession?.targetBalance == 2_000)
        #expect(coordinator.activeSession?.snapshot.clearedBalance == 1_700)
        #expect(
            coordinator.panelPresentation(privacyModeEnabled: false)?.differenceText
                == BudgetCurrency.usd.formatted(300)
        )
    }

    @Test func ruleDeletedAdjustmentDoesNotPublishMutation() async {
        let repository = ReconciliationCoordinatorRepository(snapshots: [snapshot(cleared: 1_000)])
        repository.adjustmentResult = mutationResult(
            snapshot: snapshot(cleared: 1_000),
            changed: false
        )
        let coordinator = AccountReconciliationCoordinator()
        var mutationCount = 0
        coordinator.start(identity: identity, currency: .usd, repository: repository) { repository.sessionGeneration }
        await ObservedTestState { coordinator.targetEntry != nil }.wait()
        coordinator.updateTargetText("20.00")
        coordinator.confirmTarget()

        coordinator.createAdjustment(repository: repository) { mutationCount += 1 }
        await ObservedTestState { coordinator.submittingAction == nil }.wait()

        #expect(mutationCount == 0)
        #expect(coordinator.activeSession?.snapshot.clearedBalance == 1_000)
    }

    @Test func balanceChangeRefreshesSessionAndKeepsRetryableFailure() async {
        let repository = ReconciliationCoordinatorRepository(
            snapshots: [snapshot(cleared: 1_000), snapshot(cleared: 900)]
        )
        repository.finishError = AccountReconciliationCommandError.balanceChanged
        let coordinator = AccountReconciliationCoordinator()
        coordinator.start(identity: identity, currency: .usd, repository: repository) { repository.sessionGeneration }
        await ObservedTestState { coordinator.targetEntry != nil }.wait()
        coordinator.confirmTarget()

        coordinator.lockTransactions(repository: repository) {}
        await ObservedTestState { coordinator.activeErrorMessage != nil }.wait()

        #expect(coordinator.activeSession?.snapshot.clearedBalance == 900)
        #expect(coordinator.activeErrorMessage == "The cleared balance changed. Check the new difference before you finish.")
        #expect(coordinator.panelPresentation(privacyModeEnabled: false)?.primaryAction == .createAdjustment)
    }

    @Test func cancelledAdjustmentReturnsToReconcilingWithoutAMessage() async throws {
        let repository = ReconciliationCoordinatorRepository(snapshots: [snapshot(cleared: 1_000)])
        repository.adjustmentError = CancellationError()
        let coordinator = AccountReconciliationCoordinator()
        var mutationCount = 0
        coordinator.start(identity: identity, currency: .usd, repository: repository) { repository.sessionGeneration }
        await ObservedTestState { coordinator.targetEntry != nil }.wait()
        coordinator.updateTargetText("20.00")
        coordinator.confirmTarget()
        let session = try #require(coordinator.activeSession)

        coordinator.createAdjustment(repository: repository) { mutationCount += 1 }
        await ObservedTestState { coordinator.submittingAction == nil }.wait()

        #expect(repository.adjustmentCalls == 1)
        #expect(coordinator.state == .reconciling(session))
        #expect(coordinator.activeErrorMessage == nil)
        #expect(mutationCount == 0)
    }

    @Test func refusedAdjustmentShowsTheWriteFallback() async throws {
        let repository = ReconciliationCoordinatorRepository(snapshots: [snapshot(cleared: 1_000)])
        repository.adjustmentError = LocalFirstError.invalidLocalWrite("internal detail")
        let coordinator = AccountReconciliationCoordinator()
        var mutationCount = 0
        coordinator.start(identity: identity, currency: .usd, repository: repository) { repository.sessionGeneration }
        await ObservedTestState { coordinator.targetEntry != nil }.wait()
        coordinator.updateTargetText("20.00")
        coordinator.confirmTarget()
        let session = try #require(coordinator.activeSession)

        coordinator.createAdjustment(repository: repository) { mutationCount += 1 }
        await ObservedTestState { coordinator.submittingAction == nil }.wait()

        #expect(coordinator.activeErrorMessage == "This reconciliation change was not saved. Try again.")
        #expect(coordinator.activeSession == session)
        #expect(mutationCount == 0)
    }

    @Test func successfulLockAndExitCloseTheWorkflow() async {
        let lockRepository = ReconciliationCoordinatorRepository(snapshots: [snapshot(cleared: 1_000)])
        let lockCoordinator = AccountReconciliationCoordinator()
        var lockMutationCount = 0
        lockCoordinator.start(identity: identity, currency: .usd, repository: lockRepository) { lockRepository.sessionGeneration }
        await ObservedTestState { lockCoordinator.targetEntry != nil }.wait()
        lockCoordinator.confirmTarget()
        lockCoordinator.lockTransactions(repository: lockRepository) { lockMutationCount += 1 }
        await ObservedTestState { lockCoordinator.state == .idle }.wait()
        #expect(lockMutationCount == 1)

        let exitRepository = ReconciliationCoordinatorRepository(snapshots: [snapshot(cleared: 1_000)])
        let exitCoordinator = AccountReconciliationCoordinator()
        exitCoordinator.start(identity: identity, currency: .usd, repository: exitRepository) { exitRepository.sessionGeneration }
        await ObservedTestState { exitCoordinator.targetEntry != nil }.wait()
        exitCoordinator.updateTargetText("20.00")
        exitCoordinator.confirmTarget()
        exitCoordinator.exit(repository: exitRepository) {}
        await ObservedTestState { exitCoordinator.state == .idle }.wait()
        #expect(exitRepository.exitCalls == 1)
    }

    @Test func cancellationDropsACompletionThatIgnoresTaskCancellation() async {
        let repository = ReconciliationCoordinatorRepository(snapshots: [])
        repository.suspendsSnapshot = true
        let coordinator = AccountReconciliationCoordinator()
        coordinator.start(identity: identity, currency: .usd, repository: repository) { repository.sessionGeneration }
        await repository.waitForPendingSnapshot()

        coordinator.cancel()
        repository.finishSnapshot(with: snapshot(cleared: 5_000))
        await Task.yield()

        #expect(coordinator.state == .idle)
        #expect(coordinator.targetEntry == nil)
    }

    @Test func budgetOrAccountIdentityChangeCancelsActiveSession() async {
        let repository = ReconciliationCoordinatorRepository(snapshots: [snapshot(cleared: 1_000)])
        let coordinator = AccountReconciliationCoordinator()
        coordinator.start(identity: identity, currency: .usd, repository: repository) { repository.sessionGeneration }
        await ObservedTestState { coordinator.targetEntry != nil }.wait()
        coordinator.confirmTarget()

        coordinator.reconcileContext(AccountReconciliationIdentity(
            budgetID: "other-budget",
            accountID: "checking",
            sessionGeneration: identity.sessionGeneration
        ))

        #expect(coordinator.state == .idle)

        repository.snapshots = [snapshot(cleared: 1_000)]
        coordinator.start(identity: identity, currency: .usd, repository: repository) { repository.sessionGeneration }
        #expect(await ObservedTestState { coordinator.targetEntry != nil }.holds())
        coordinator.confirmTarget()
        coordinator.lockTransactions(repository: repository) { Issue.record("Retired reconciliation committed") }
        repository.sessionGeneration += 1
        #expect(await ObservedTestState { coordinator.state == .idle }.holds())
        #expect(repository.finishCalls == 0)
    }

    @Test func privacyPresentationPreservesDifferenceRelationshipAndDisablesWrites() {
        let session = AccountReconciliationSession(
            identity: identity,
            targetBalance: 2_000,
            snapshot: snapshot(cleared: 1_000)
        )
        let presentation = AccountReconciliationPresentation.panel(
            session: session,
            submittingAction: nil,
            errorMessage: nil,
            currency: .usd,
            privacyModeEnabled: true
        )
        let privateCleared = PrivacyDisplay.amount(
            1_000,
            seed: "reconciliation-panel-cleared-checking",
            currency: .usd,
            maximumDollars: 1_200
        )
        let privateDifference = PrivacyDisplay.amount(
            1_000,
            seed: "reconciliation-panel-difference-checking",
            currency: .usd,
            maximumDollars: 250
        )

        #expect(presentation.clearedBalanceText == BudgetCurrency.usd.formatted(privateCleared))
        #expect(presentation.differenceText == BudgetCurrency.usd.formatted(privateDifference))
        #expect(presentation.targetText == BudgetCurrency.usd.formatted(privateCleared + privateDifference))
        #expect(presentation.isPrivacyProtected)

        let entry = AccountReconciliationTargetEntry(
            identity: identity,
            snapshot: snapshot(cleared: 1_000, synced: 2_500),
            input: AccountReconciliationAmountInput(minorUnits: 1_000, currency: .usd),
            validationMessage: nil
        )
        let target = AccountReconciliationPresentation.target(
            entry: entry,
            currency: .usd,
            privacyModeEnabled: true
        )
        #expect(!target.canContinue)
        #expect(target.isPrivacyProtected)
        #expect(target.lastReconciledText == "Hidden while Sample Values is on")
        #expect(target.amountText != BudgetCurrency.usd.formatted(1_000))
    }

    private let identity = AccountReconciliationIdentity(
        budgetID: "budget",
        accountID: "checking",
        sessionGeneration: 1
    )

    private func snapshot(
        cleared: Int,
        synced: Int? = nil
    ) -> AccountReconciliationSnapshot {
        AccountReconciliationSnapshot(
            accountID: "checking",
            accountName: "Checking",
            workingBalance: cleared,
            clearedBalance: cleared,
            lastSyncedBalance: synced,
            lastReconciledMilliseconds: 1_789_344_000_000,
            capability: .available
        )
    }

    private func mutationResult(
        snapshot: AccountReconciliationSnapshot,
        changed: Bool
    ) -> AccountReconciliationMutationResult {
        AccountReconciliationMutationResult(
            snapshot: snapshot,
            changed: ChangedResources(
                accounts: changed ? ["checking"] : [],
                months: changed ? ["2026-09"] : [],
                transactions: changed ? ["adjustment"] : []
            )
        )
    }

}

@MainActor
private final class ReconciliationCoordinatorRepository: AccountReconciliationRepositoryProtocol {
    var sessionGeneration = 1
    var snapshots: [AccountReconciliationSnapshot]
    var suspendsSnapshot = false
    var suspendsAdjustment = false
    var adjustmentResult: AccountReconciliationMutationResult?
    var finishResult: AccountReconciliationMutationResult?
    var exitResult: AccountReconciliationMutationResult?
    var finishError: Error?
    var adjustmentError: Error?
    private(set) var adjustmentCalls = 0
    private(set) var finishCalls = 0
    private(set) var exitCalls = 0
    private var snapshotContinuation: CheckedContinuation<AccountReconciliationSnapshot, any Error>?
    private var adjustmentContinuation: CheckedContinuation<AccountReconciliationMutationResult, any Error>?
    private let snapshotPaused = TestLatch()
    private let adjustmentStarted = TestLatch()

    init(snapshots: [AccountReconciliationSnapshot]) {
        self.snapshots = snapshots
    }

    func accountReconciliationSnapshot(
        budgetID: String,
        accountID: String
    ) async throws -> AccountReconciliationSnapshot {
        if suspendsSnapshot {
            return try await withCheckedThrowingContinuation { continuation in
                snapshotContinuation = continuation
                snapshotPaused.trip()
            }
        }
        return snapshots.removeFirst()
    }

    func createReconciliationAdjustmentAndRefresh(
        budgetID: String,
        accountID: String,
        targetBalance: Int
    ) async throws -> AccountReconciliationMutationResult {
        adjustmentCalls += 1
        adjustmentStarted.trip()
        if let adjustmentError { throw adjustmentError }
        if suspendsAdjustment {
            return try await withCheckedThrowingContinuation { adjustmentContinuation = $0 }
        }
        return adjustmentResult ?? Self.result(accountID: accountID, cleared: targetBalance)
    }

    func finishReconciliationAndRefresh(
        budgetID: String,
        accountID: String,
        targetBalance: Int
    ) async throws -> AccountReconciliationMutationResult {
        finishCalls += 1
        if let finishError { throw finishError }
        return finishResult ?? Self.result(accountID: accountID, cleared: targetBalance)
    }

    func exitReconciliationAndRefresh(
        budgetID: String,
        accountID: String
    ) async throws -> AccountReconciliationMutationResult {
        exitCalls += 1
        return exitResult ?? Self.result(accountID: accountID, cleared: 0)
    }

    func reconciledMutationReview(
        budgetID: String, transactionID: String
    ) async throws -> ReconciledTransactionMutationReview? {
        throw LocalFirstError.unsupportedWrite
    }

    func unlockReconciledTransactionAndRefresh(
        budgetID: String, accountID: String, transactionID: String
    ) async throws -> AccountReconciliationMutationResult {
        throw LocalFirstError.unsupportedWrite
    }

    func finishSnapshot(with snapshot: AccountReconciliationSnapshot) {
        suspendsSnapshot = false
        snapshotContinuation?.resume(returning: snapshot)
        snapshotContinuation = nil
    }

    func waitForPendingSnapshot() async {
        await snapshotPaused.wait()
    }

    func waitForAdjustmentCall() async {
        await adjustmentStarted.wait()
    }

    func finishAdjustment(with result: AccountReconciliationMutationResult) {
        suspendsAdjustment = false
        adjustmentContinuation?.resume(returning: result)
        adjustmentContinuation = nil
    }

    private static func result(
        accountID: String,
        cleared: Int
    ) -> AccountReconciliationMutationResult {
        AccountReconciliationMutationResult(
            snapshot: AccountReconciliationSnapshot(
                accountID: accountID,
                accountName: "Checking",
                workingBalance: cleared,
                clearedBalance: cleared,
                lastSyncedBalance: nil,
                lastReconciledMilliseconds: nil,
                capability: .available
            ),
            changed: ChangedResources(
                accounts: [accountID],
                months: [],
                transactions: []
            )
        )
    }
}
