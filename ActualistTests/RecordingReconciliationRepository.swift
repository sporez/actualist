import Foundation
@testable import Actualist

@MainActor
final class RecordingReconciliationRepository: AccountReconciliationRepositoryProtocol {
    private var reviews: [String: ReconciledTransactionMutationReview]
    private let unlockError: (any Error)?
    private(set) var unlockedTransactionIDs: [String] = []

    init(reviews: [ReconciledTransactionMutationReview] = [], unlockError: (any Error)? = nil) {
        self.reviews = Dictionary(uniqueKeysWithValues: reviews.map { ($0.transactionID, $0) })
        self.unlockError = unlockError
    }

    func reconciledMutationReview(
        budgetID: String, transactionID: String
    ) async throws -> ReconciledTransactionMutationReview? {
        reviews[transactionID]
    }

    func unlockReconciledTransactionAndRefresh(
        budgetID: String, accountID: String, transactionID: String
    ) async throws -> AccountReconciliationMutationResult {
        unlockedTransactionIDs.append(transactionID)
        if let unlockError { throw unlockError }
        reviews[transactionID] = nil
        return AccountReconciliationMutationResult(
            snapshot: AccountReconciliationSnapshot(
                accountID: accountID, accountName: "Checking", workingBalance: 0, clearedBalance: 0,
                lastSyncedBalance: nil, lastReconciledMilliseconds: nil, capability: .available
            ),
            changed: ChangedResources(accounts: [accountID], months: ["2026-06"], transactions: [transactionID])
        )
    }

    func accountReconciliationSnapshot(
        budgetID: String, accountID: String
    ) async throws -> AccountReconciliationSnapshot {
        throw LocalFirstError.unsupportedWrite
    }

    func createReconciliationAdjustmentAndRefresh(
        budgetID: String, accountID: String, targetBalance: Int
    ) async throws -> AccountReconciliationMutationResult {
        throw LocalFirstError.unsupportedWrite
    }

    func finishReconciliationAndRefresh(
        budgetID: String, accountID: String, targetBalance: Int
    ) async throws -> AccountReconciliationMutationResult {
        throw LocalFirstError.unsupportedWrite
    }

    func exitReconciliationAndRefresh(
        budgetID: String, accountID: String
    ) async throws -> AccountReconciliationMutationResult {
        throw LocalFirstError.unsupportedWrite
    }
}
