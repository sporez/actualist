import Foundation
import GRDB
import Testing
@testable import Actualist

/// History undo of an action whose transactions were reconciled afterwards, through the store
/// writes the reconcile bar and History use.
@MainActor
struct ReconciledRowUndoTests {
    private let support = LocalFirstActualStoreTests()
    private let budgetID = "group-1"

    enum Action: String, CaseIterable, Sendable {
        case adjustment, edit, categorize
    }

    @Test func firstUndoAfterReconcilingLeavesTheLockedAdjustmentUntilItIsUnlocked() async throws {
        let bundle = try await makeBundle()
        let store = bundle.store
        let adjustmentID = try await perform(.adjustment, store: store)
        try await reconcile(store)
        let record = try #require(try await undoCandidate(store))
        let locked = try await state(bundle)
        #expect(locked.rows.contains("\(adjustmentID)|2345|-|Reconciliation balance adjustment|1|1|0"))
        #expect(locked.clearedBalance == -10_000)
        #expect(locked.lastReconciled != nil)

        let preview = try await store.history.budgetActionUndoPreview(actionID: record.id, budgetID: budgetID)
        #expect(preview.block == .transactionReconciled)
        #expect(preview.transactionLines.isEmpty)
        await expectUndoRefused(record, store: store)
        #expect(try await state(bundle) == locked)

        _ = try await store.reconciliation.unlockReconciledTransactionAndRefresh(
            budgetID: budgetID, accountID: "checking", transactionID: adjustmentID
        )
        #expect(try await undoCandidate(store)?.id == record.id)
        try await store.history.undoBudgetActionAndRefresh(actionID: record.id, budgetID: budgetID)

        let undone = try await state(bundle)
        #expect(undone.rows.contains("\(adjustmentID)|2345|-|Reconciliation balance adjustment|1|0|1"))
        #expect(undone.clearedBalance == -12_345)
        #expect(undone.lastReconciled == locked.lastReconciled)
        #expect(undone.history == ["createTransaction|undone"])
    }

    @Test(arguments: Action.allCases)
    func aLockArrivingAfterThePreviewStopsTheUndoCommit(_ action: Action) async throws {
        let bundle = try await makeBundle()
        let store = bundle.store
        try await perform(action, store: store)
        let record = try #require(try await undoCandidate(store))
        let preview = try await store.history.budgetActionUndoPreview(actionID: record.id, budgetID: budgetID)
        #expect(preview.isUndoable)

        try await reconcile(store)
        let locked = try await state(bundle)

        await expectUndoRefused(record, store: store)
        #expect(try await state(bundle) == locked)
    }

    /// Actual undoes an edit made to a row that was already locked, and so does History: the
    /// person confirmed that edit, and nothing was reconciled since.
    @Test(arguments: [Action.edit, .categorize])
    func anActionConfirmedOnALockedTransactionStaysUndoable(_ action: Action) async throws {
        let bundle = try await makeBundle()
        let store = bundle.store
        try await reconcile(store)
        let before = try await state(bundle)
        let review = try #require(
            try await store.reconciliation.reconciledMutationReview(budgetID: budgetID, transactionID: "txn")
        )
        try await perform(action, store: store, authorization: review.authorization)
        #expect(try await state(bundle).rows != before.rows)

        let record = try #require(try await undoCandidate(store))
        try await store.history.undoBudgetActionAndRefresh(actionID: record.id, budgetID: budgetID)

        let undone = try await state(bundle)
        #expect(undone.rows == before.rows)
        #expect(undone.clearedBalance == before.clearedBalance)
        #expect(undone.lastReconciled == before.lastReconciled)
    }

    // MARK: Steps

    private func makeBundle() async throws -> LocalFirstActualStoreTests.OpenedWritableStoreBundle {
        try await support.makeOpenedWritableStoreBundle(additionalFixtureSQL: """
            ALTER TABLE accounts ADD COLUMN last_reconciled TEXT;
            ALTER TABLE transactions ADD COLUMN reconciled INTEGER DEFAULT 0;
            UPDATE transactions SET cleared = 1 WHERE id = 'txn';
            """)
    }

    /// Returns the transaction the action wrote. The adjustment raises the cleared balance by 23.45.
    @discardableResult
    private func perform(
        _ action: Action,
        store: LocalFirstActualStore,
        authorization: ReconciledTransactionMutationAuthorization? = nil
    ) async throws -> String {
        switch action {
        case .adjustment:
            let result = try await store.reconciliation.createReconciliationAdjustmentAndRefresh(
                budgetID: budgetID, accountID: "checking", targetBalance: -10_000
            )
            return try #require(result.changed.transactions.first)
        case .edit:
            var draft = TransactionDraft(
                accountID: "checking", date: try support.makeDate(year: 2026, month: 7, day: 3),
                amountMinorUnits: -9_999, payeeID: nil, payeeName: "", categoryID: "groceries",
                notes: nil, cleared: true, isTransfer: false
            )
            draft.reconciled = authorization != nil
            _ = try await store.transactions.updateTransactionAndRefresh(
                "txn", with: draft, budgetID: budgetID, originalAccountID: "checking", originalMonth: "2026-07",
                reconciliationAuthorization: authorization
            ) {}
        case .categorize:
            let row = try #require(try await store.transactions.fetchTransaction(budgetID: budgetID, id: "txn"))
            _ = try await store.transactions.categorizeTransactionAndRefresh(
                row, categoryID: "utilities", budgetID: budgetID,
                reconciliationAuthorizations: authorization.map { ["txn": $0] } ?? [:]
            ) {}
        }
        return "txn"
    }

    private func reconcile(_ store: LocalFirstActualStore) async throws {
        let snapshot = try await store.reconciliation.accountReconciliationSnapshot(
            budgetID: budgetID, accountID: "checking"
        )
        _ = try await store.reconciliation.finishReconciliationAndRefresh(
            budgetID: budgetID, accountID: "checking", targetBalance: snapshot.clearedBalance
        )
    }

    private func undoCandidate(_ store: LocalFirstActualStore) async throws -> BudgetActionRecord? {
        BudgetActionUndoOrder.undoCandidate(in: try await store.history.recentBudgetActions(budgetID: budgetID))
    }

    private func expectUndoRefused(_ record: BudgetActionRecord, store: LocalFirstActualStore) async {
        await #expect(throws: LocalFirstError.actionUndoBlocked(
            BudgetActionUndoBlock.transactionReconciled.userFacingReason
        )) {
            try await store.history.undoBudgetActionAndRefresh(actionID: record.id, budgetID: budgetID)
        }
    }

    // MARK: State

    private struct StoredState: Equatable {
        /// id, amount, category, notes, cleared, reconciled, tombstone.
        let rows: [String]
        let clearedBalance: Int
        let lastReconciled: String?
        let history: [String]
        let messages: Int
        let outbox: Int
    }

    private func state(_ bundle: LocalFirstActualStoreTests.OpenedWritableStoreBundle) async throws -> StoredState {
        let clearedBalance = try await bundle.store.reconciliation.accountReconciliationSnapshot(
            budgetID: budgetID, accountID: "checking"
        ).clearedBalance
        let history = try await bundle.store.history.recentBudgetActions(budgetID: budgetID)
            .map { "\($0.kind.rawValue)|\($0.status.rawValue)" }
        let queue = await (try bundle.store.requireDatabase(for: budgetID)).queue
        return try await queue.read { db in
            StoredState(
                rows: try String.fetchAll(db, sql: """
                    SELECT id || '|' || amount || '|' || COALESCE(category, '-') || '|' || COALESCE(notes, '-') || '|'
                           || COALESCE(cleared, 0) || '|' || COALESCE(reconciled, 0) || '|' || COALESCE(tombstone, 0)
                    FROM transactions WHERE acct = 'checking' ORDER BY id
                    """),
                clearedBalance: clearedBalance,
                lastReconciled: try String.fetchOne(db, sql: "SELECT last_reconciled FROM accounts WHERE id = 'checking'"),
                history: history,
                messages: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM messages_crdt") ?? 0,
                outbox: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM actualist_outbox") ?? 0
            )
        }
    }
}
