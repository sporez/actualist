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
        try await ReconciliationSQL.accountReconciliationSnapshot(
            accountID: accountID,
            in: store.requireDatabase(for: budgetID)
        )
    }

    func createReconciliationAdjustmentAndRefresh(
        budgetID: String,
        accountID: String,
        targetBalance: Int
    ) async throws -> AccountReconciliationMutationResult {
        let database = try store.requireDatabase(for: budgetID)
        let write = try await ReconciliationSQL.createReconciliationAdjustment(
            accountID: accountID,
            targetBalance: targetBalance,
            now: Date(),
            in: database
        )
        return try await finishReconciliationWrite(
            write,
            database: database,
            budgetID: budgetID,
            accountID: accountID
        )
    }

    func finishReconciliationAndRefresh(
        budgetID: String,
        accountID: String,
        targetBalance: Int
    ) async throws -> AccountReconciliationMutationResult {
        let database = try store.requireDatabase(for: budgetID)
        let write = try await ReconciliationSQL.finishReconciliation(
            accountID: accountID,
            targetBalance: targetBalance,
            now: Date(),
            in: database
        )
        return try await finishReconciliationWrite(
            write,
            database: database,
            budgetID: budgetID,
            accountID: accountID
        )
    }

    func exitReconciliationAndRefresh(
        budgetID: String,
        accountID: String
    ) async throws -> AccountReconciliationMutationResult {
        let database = try store.requireDatabase(for: budgetID)
        let write = try await ReconciliationSQL.exitReconciliation(
            accountID: accountID,
            now: Date(),
            in: database
        )
        return try await finishReconciliationWrite(
            write,
            database: database,
            budgetID: budgetID,
            accountID: accountID
        )
    }

    func reconciledMutationReview(
        budgetID: String,
        transactionID: String
    ) async throws -> ReconciledTransactionMutationReview? {
        try await ReconciledMutationReviewSQL.reconciledMutationReview(
            transactionID: transactionID,
            in: store.requireDatabase(for: budgetID)
        )
    }

    func unlockReconciledTransactionAndRefresh(
        budgetID: String,
        accountID: String,
        transactionID: String
    ) async throws -> AccountReconciliationMutationResult {
        let database = try store.requireDatabase(for: budgetID)
        let write = try await ReconciliationSQL.unlockReconciledTransaction(
            accountID: accountID,
            transactionID: transactionID,
            now: Date(),
            in: database
        )
        return try await finishReconciliationWrite(
            write,
            database: database,
            budgetID: budgetID,
            accountID: accountID
        )
    }

    private func finishReconciliationWrite(
        _ write: AccountReconciliationDatabaseWrite,
        database: BudgetDatabase,
        budgetID: String,
        accountID: String
    ) async throws -> AccountReconciliationMutationResult {
        if write.committed {
            try await store.finishCommittedTransactionWrite(
                database: database,
                budgetID: budgetID,
                change: write.change,
                accountIDs: write.changed.accounts
            )
        }
        let snapshot = try await ReconciliationSQL.accountReconciliationSnapshot(accountID: accountID, in: database)
        return AccountReconciliationMutationResult(snapshot: snapshot, changed: write.changed)
    }
}

extension ReconciliationWorkflows: AccountReconciliationRepositoryProtocol { }
