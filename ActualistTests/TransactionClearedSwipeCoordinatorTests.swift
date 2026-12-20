import Foundation
import GRDB
import Testing
@testable import Actualist

@MainActor
struct TransactionClearedSwipeCoordinatorTests {
    private typealias Fixture = TransactionBatchDeleteTests
    private let base = TransactionBatchMutationTests()

    private struct State: Equatable {
        let cleared: Int
        let reconciled: Int
    }

    private func state(
        _ bundle: LocalFirstActualStoreTests.OpenedWritableStoreBundle,
        _ id: String
    ) throws -> State? {
        try base.readRows(bundle) { db in
            try Row.fetchOne(db, sql: "SELECT cleared, reconciled FROM transactions WHERE id = ?", arguments: [id])
                .map { State(cleared: $0["cleared"] as Int? ?? 0, reconciled: $0["reconciled"] as Int? ?? 0) }
        }
    }

    private func row(
        _ id: String,
        cleared: Bool,
        reconciled: Bool = false,
        isChild: Bool = false
    ) -> ActualTransaction {
        ActualTransaction(
            id: id, account: "checking", date: "2026-07-05", amount: -500,
            payee: nil, payeeName: nil, importedPayee: nil, category: "groceries", notes: nil,
            cleared: .bool(cleared), reconciled: reconciled,
            isChild: isChild, parentID: isChild ? "p" : nil
        )
    }

    private func toggle(
        _ coordinator: TransactionClearedSwipeCoordinator,
        _ transaction: ActualTransaction,
        bundle: LocalFirstActualStoreTests.OpenedWritableStoreBundle
    ) async -> Int {
        var commits = 0
        await coordinator.toggle(
            transaction,
            context: base.context(for: bundle.store),
            batchRepository: bundle.store.transactionCommands,
            reconciliationRepository: bundle.store.reconciliation
        ) { _ in commits += 1 }
        return commits
    }

    @Test func swipingAnUnclearedRowClearsIt() async throws {
        let bundle = try await base.makeBatchFixture(additionalFixtureSQL: Fixture.row("t", amount: -500))
        let coordinator = TransactionClearedSwipeCoordinator()

        let commits = await toggle(coordinator, row("t", cleared: false), bundle: bundle)

        #expect(commits == 1)
        #expect(try state(bundle, "t") == State(cleared: 1, reconciled: 0))
        #expect(coordinator.successFeedback == 1)
        #expect(coordinator.errorMessage == nil)
        #expect(coordinator.pendingTransactionID == nil)
    }

    @Test func swipingAClearedRowUnclearsIt() async throws {
        let bundle = try await base.makeBatchFixture(additionalFixtureSQL: Fixture.row("t", amount: -500, cleared: true))
        let coordinator = TransactionClearedSwipeCoordinator()

        let commits = await toggle(coordinator, row("t", cleared: true), bundle: bundle)

        #expect(commits == 1)
        #expect(try state(bundle, "t") == State(cleared: 0, reconciled: 0))
    }

    @Test func swipingAReconciledRowAsksBeforeUnlockingAndKeepsItCleared() async throws {
        // Unlocking reads the account's reconciliation state, which needs `last_reconciled`.
        let bundle = try await base.makeBatchFixture(
            additionalFixtureSQL: "ALTER TABLE accounts ADD COLUMN last_reconciled TEXT;\n"
                + Fixture.row("t", amount: -500, cleared: true, reconciled: true)
        )
        let coordinator = TransactionClearedSwipeCoordinator()

        let commits = await toggle(coordinator, row("t", cleared: true, reconciled: true), bundle: bundle)

        #expect(commits == 0)
        #expect(try state(bundle, "t") == State(cleared: 1, reconciled: 1), "nothing changes before confirmation")
        let request = try #require(coordinator.unlockRequest)
        #expect(request.presentation.intent == .unlock)
        #expect(request.id == "t")
        coordinator.unlockRequest = nil // The dialog binding clears before the task starts.

        var unlocked = 0
        await coordinator.confirmUnlock(
            request, currentContext: base.context(for: bundle.store), reconciliationRepository: bundle.store.reconciliation
        ) { unlocked += 1 }

        #expect(unlocked == 1)
        #expect(coordinator.unlockRequest == nil)
        #expect(try state(bundle, "t") == State(cleared: 1, reconciled: 0))
    }

    @Test func aResetDropsAPendingUnlock() async throws {
        let bundle = try await base.makeBatchFixture(
            additionalFixtureSQL: Fixture.row("t", amount: -500, cleared: true, reconciled: true)
        )
        let coordinator = TransactionClearedSwipeCoordinator()
        _ = await toggle(coordinator, row("t", cleared: true, reconciled: true), bundle: bundle)

        let request = try #require(coordinator.unlockRequest)
        try await LocalFirstActualStoreTests().reopenSameBudget(bundle)
        var unlocked = 0
        await coordinator.confirmUnlock(
            request, currentContext: base.context(for: bundle.store), reconciliationRepository: bundle.store.reconciliation
        ) { unlocked += 1 }
        #expect(coordinator.unlockRequest != nil)
        coordinator.reset()
        #expect(coordinator.unlockRequest == nil)
        await coordinator.confirmUnlock(
            request, currentContext: base.context(for: bundle.store), reconciliationRepository: bundle.store.reconciliation
        ) { unlocked += 1 }

        #expect(unlocked == 0)
        #expect(try state(bundle, "t") == State(cleared: 1, reconciled: 1))
    }

    @Test func aCancelledClearCommitShowsNoMessage() async {
        let batchRepository = ThrowingCommitSwipeRepository(commitError: CancellationError())
        let coordinator = TransactionClearedSwipeCoordinator()

        await coordinator.toggle(
            row("t", cleared: false),
            context: makeCommandContext(),
            batchRepository: batchRepository,
            reconciliationRepository: RecordingReconciliationRepository()
        ) { _ in Issue.record("A cancelled commit must not report an outcome") }

        #expect(batchRepository.commitCalls == 1)
        #expect(coordinator.errorMessage == nil)
        #expect(coordinator.pendingTransactionID == nil)
        #expect(coordinator.successFeedback == 0)
    }

    @Test func aRefusedClearCommitShowsTheWriteFallback() async {
        let batchRepository = ThrowingCommitSwipeRepository(
            commitError: LocalFirstError.invalidLocalWrite("internal detail")
        )
        let coordinator = TransactionClearedSwipeCoordinator()

        await coordinator.toggle(
            row("t", cleared: false),
            context: makeCommandContext(),
            batchRepository: batchRepository,
            reconciliationRepository: RecordingReconciliationRepository()
        ) { _ in Issue.record("A refused commit must not report an outcome") }

        #expect(coordinator.errorMessage == "This transaction's cleared state was not changed. Try again.")
        #expect(coordinator.pendingTransactionID == nil)
        #expect(coordinator.successFeedback == 0)
    }

    @Test func aCancelledUnlockShowsNoMessage() async {
        let repository = unlockRepository(failingWith: CancellationError())
        let coordinator = TransactionClearedSwipeCoordinator()
        await requestUnlock(coordinator, repository: repository)

        guard let request = coordinator.unlockRequest else { return }
        await coordinator.confirmUnlock(request, currentContext: makeCommandContext(), reconciliationRepository: repository) {
            Issue.record("A cancelled unlock must not report success")
        }

        #expect(repository.unlockedTransactionIDs == ["t"])
        #expect(coordinator.errorMessage == nil)
        #expect(coordinator.pendingTransactionID == nil)
        #expect(coordinator.successFeedback == 0)
    }

    @Test func aRefusedUnlockShowsTheWriteFallback() async {
        let repository = unlockRepository(failingWith: LocalFirstError.invalidLocalWrite("internal detail"))
        let coordinator = TransactionClearedSwipeCoordinator()
        await requestUnlock(coordinator, repository: repository)

        guard let request = coordinator.unlockRequest else { return }
        await coordinator.confirmUnlock(request, currentContext: makeCommandContext(), reconciliationRepository: repository) {
            Issue.record("A refused unlock must not report success")
        }

        #expect(coordinator.errorMessage == "This transaction was not unlocked. Try again.")
        #expect(coordinator.pendingTransactionID == nil)
        #expect(coordinator.successFeedback == 0)
    }

    private func unlockRepository(failingWith error: any Error) -> RecordingReconciliationRepository {
        RecordingReconciliationRepository(
            reviews: [ReconciledTransactionMutationReview(
                transactionID: "t",
                targetReconciledTransactionIDs: ["t"],
                pairedReconciledTransactionIDs: []
            )],
            unlockError: error
        )
    }

    private func requestUnlock(
        _ coordinator: TransactionClearedSwipeCoordinator,
        repository: RecordingReconciliationRepository
    ) async {
        await coordinator.toggle(
            row("t", cleared: true, reconciled: true),
            context: makeCommandContext(),
            batchRepository: ThrowingCommitSwipeRepository(commitError: CancellationError()),
            reconciliationRepository: repository
        ) { _ in Issue.record("A reconciled row must ask before any commit") }
        #expect(coordinator.unlockRequest != nil)
    }

    @Test func splitPiecesAndRowsWithoutAnIDHaveNoSwipe() {
        #expect(TransactionClearedSwipeAction.isAvailable(for: row("t", cleared: false)))
        #expect(!TransactionClearedSwipeAction.isAvailable(for: row("c1", cleared: false, isChild: true)))
        let unsaved = ActualTransaction(
            id: nil, account: "checking", date: "2026-07-05", amount: -500,
            payee: nil, payeeName: nil, importedPayee: nil, category: nil, notes: nil, cleared: nil
        )
        #expect(!TransactionClearedSwipeAction.isAvailable(for: unsaved))
    }

    @Test func theActionFollowsTheRowStatus() {
        #expect(TransactionClearedSwipeAction(status: .uncleared) == .clear)
        #expect(TransactionClearedSwipeAction(status: .cleared) == .unclear)
        #expect(TransactionClearedSwipeAction(status: .reconciled) == .unlock)
    }

    @Test func aCategoryFeedSwipesThroughTheSpendingScope() throws {
        let account = ActualAccount(id: "checking", name: "Checking", offbudget: false, closed: false)
        let accountContext = try #require(TransactionClearedSwipeCoordinator.context(
            scope: .account(account), budgetID: "budget", sessionGeneration: 3
        ))
        #expect(accountContext.scope == .account("checking"))
        #expect(accountContext.sessionGeneration == 3)
        #expect(TransactionClearedSwipeCoordinator.context(
            scope: .spending, budgetID: "budget", sessionGeneration: 3
        )?.scope == .spending)
        #expect(TransactionClearedSwipeCoordinator.context(
            scope: .category(AccountTransactionsViewModelTests.categoryDetails), budgetID: "budget", sessionGeneration: 3
        )?.scope == .spending)
        #expect(TransactionClearedSwipeCoordinator.context(
            scope: .spending, budgetID: nil, sessionGeneration: 3
        ) == nil)
    }
}

/// Returns a submittable one-row Clear review, then fails the commit with a chosen error.
@MainActor
private final class ThrowingCommitSwipeRepository: TransactionBatchRepositoryProtocol {
    private let commitError: any Error
    private(set) var commitCalls = 0

    init(commitError: any Error) {
        self.commitError = commitError
    }

    func reviewTransactionBatch(
        context: TransactionSelectionContext,
        intent: TransactionBatchIntent,
        selections: [TransactionSelectionIdentity]
    ) async throws -> TransactionBatchReview {
        TransactionBatchReview(
            id: "review",
            context: context,
            intent: intent,
            selections: selections,
            dispositions: selections.map {
                .eligible(TransactionBatchEffectSummary(
                    selection: $0,
                    affectedTransactionIDs: [$0.transactionID],
                    description: "One row would be changed."
                ))
            },
            rowChanges: [],
            metadata: TransactionBatchReviewMetadata(
                currency: .usd,
                accountNames: [:],
                payeeNames: [:],
                categoryNames: [:]
            ),
            clearTarget: true,
            reviewFingerprint: "fingerprint",
            effectsDescription: "One row would be changed.",
            authorization: nil,
            canSubmit: true
        )
    }

    func commitTransactionBatch(
        review: TransactionBatchReview,
        authorization: TransactionBatchAuthorization?
    ) async throws -> TransactionBatchOutcome {
        commitCalls += 1
        throw commitError
    }
}
