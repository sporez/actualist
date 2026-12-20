import Foundation

/// Account reconciliation on the store: the session snapshot and the
/// adjustment, finish and exit writes, plus review and unlock of reconciled rows.
@MainActor
final class ReconciliationWorkflows {
    // The store creates this lazily and keeps it for its whole life, so the
    // store outlives every holder of it.
    private unowned let store: LocalFirstActualStore

    init(store: LocalFirstActualStore) {
        self.store = store
    }

    func accountReconciliationSnapshot(
        budgetID: String,
        accountID: String
    ) async throws -> AccountReconciliationSnapshot {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        return try await snapshot(accountID: accountID, in: opening)
    }

    private func snapshot(accountID: String, in opening: BudgetSession) async throws -> AccountReconciliationSnapshot {
        let snapshot = try await ReconciliationSQL.accountReconciliationSnapshot(accountID: accountID, in: opening.database)
        try store.requireSyncSession(database: opening.database, budgetID: opening.budgetID, generation: opening.generation)
        return snapshot
    }

    func createReconciliationAdjustmentAndRefresh(
        budgetID: String,
        accountID: String,
        targetBalance: Int
    ) async throws -> AccountReconciliationMutationResult {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let write = try await ReconciliationSQL.createReconciliationAdjustment(
            accountID: accountID,
            targetBalance: targetBalance,
            now: Date(),
            in: opening.database
        )
        return try await finishReconciliationWrite(
            write,
            opening: opening,
            accountID: accountID
        )
    }

    func finishReconciliationAndRefresh(
        budgetID: String,
        accountID: String,
        targetBalance: Int
    ) async throws -> AccountReconciliationMutationResult {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let write = try await ReconciliationSQL.finishReconciliation(
            accountID: accountID,
            targetBalance: targetBalance,
            now: Date(),
            in: opening.database
        )
        return try await finishReconciliationWrite(
            write,
            opening: opening,
            accountID: accountID
        )
    }

    func exitReconciliationAndRefresh(
        budgetID: String,
        accountID: String
    ) async throws -> AccountReconciliationMutationResult {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let write = try await ReconciliationSQL.exitReconciliation(
            accountID: accountID,
            now: Date(),
            in: opening.database
        )
        return try await finishReconciliationWrite(
            write,
            opening: opening,
            accountID: accountID
        )
    }

    func reconciledMutationReview(
        budgetID: String,
        transactionID: String
    ) async throws -> ReconciledTransactionMutationReview? {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let review = try await ReconciledMutationReviewSQL.reconciledMutationReview(
            transactionID: transactionID, in: opening.database
        )
        try store.requireSyncSession(database: opening.database, budgetID: budgetID, generation: opening.generation)
        return review
    }

    func unlockReconciledTransactionAndRefresh(
        budgetID: String,
        accountID: String,
        transactionID: String
    ) async throws -> AccountReconciliationMutationResult {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let write = try await ReconciliationSQL.unlockReconciledTransaction(
            accountID: accountID,
            transactionID: transactionID,
            now: Date(),
            in: opening.database
        )
        return try await finishReconciliationWrite(
            write,
            opening: opening,
            accountID: accountID
        )
    }

    private func finishReconciliationWrite(
        _ write: AccountReconciliationDatabaseWrite,
        opening: BudgetSession,
        accountID: String
    ) async throws -> AccountReconciliationMutationResult {
        if write.committed {
            await store.finishCommittedWrite(
                database: opening.database,
                budgetID: opening.budgetID,
                change: write.change.adding(accountIDs: write.changed.accounts)
            )
        }
        try store.requireSyncSession(database: opening.database, budgetID: opening.budgetID, generation: opening.generation)
        let snapshot = try await snapshot(accountID: accountID, in: opening)
        return AccountReconciliationMutationResult(snapshot: snapshot, changed: write.changed)
    }
}

extension ReconciliationWorkflows: AccountReconciliationRepositoryProtocol { }
