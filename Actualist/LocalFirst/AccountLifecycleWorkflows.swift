import Foundation
import OSLog

/// Account close, delete, rename and reopen on the store: the review and the
/// commit with its durable tail. The store owns it.
@MainActor
final class AccountLifecycleWorkflows {
    // The store creates this lazily and keeps it for its whole life, so the
    // store outlives every holder of it.
    private unowned let store: LocalFirstActualStore

    init(store: LocalFirstActualStore) {
        self.store = store
    }

    func accountLifecycleReview(
        request: AccountLifecycleReviewRequest
    ) async throws -> AccountLifecycleReview {
        let database = try store.requireDatabase(for: request.budgetID)
        let generation = store.budgetSessionGeneration
        var review = try await AccountLifecycleReviewSQL.accountLifecycleReview(request: request, in: database)
        try store.requireSyncSession(database: database, budgetID: request.budgetID, generation: generation)
        review.openingGeneration = generation
        return review
    }

    func renameAccountAndRefresh(
        budgetID: String,
        command: AccountRenameCommand
    ) async throws -> AccountLifecycleMutationResult {
        try await applyAccountLifecycle(.rename(command), budgetID: budgetID)
    }

    func reopenAccountAndRefresh(
        budgetID: String,
        command: AccountReopenCommand
    ) async throws -> AccountLifecycleMutationResult {
        try await applyAccountLifecycle(.reopen(command), budgetID: budgetID)
    }

    func commitAccountLifecycleAndRefresh(
        reviewed: AccountLifecycleReview
    ) async throws -> AccountLifecycleCommitResult {
        try Task.checkCancellation()
        let budgetID = reviewed.identity.budgetID
        let opening = try BudgetSession.require(store.session, for: budgetID)
        if reviewed.identity.action == .forceDelete, reviewed.openingGeneration != opening.generation {
            throw CancellationError()
        }
        if reviewed.identity.bankLinkIdentity != nil,
           case .reviewChanged(var fresh) = try await unlinkBeforeClose(reviewed, opening: opening) {
            fresh.openingGeneration = opening.generation
            return .reviewChanged(fresh)
        }
        do {
            try requireOpening(opening)
            let commit = try await AccountLifecycleCommitSQL.commitAccountLifecycleReview(
                reviewed, walletScope: try? store.walletImport.scope(budgetID), in: opening.database
            )
            if case .reviewChanged(var fresh) = commit.outcome {
                try requireOpening(opening)
                fresh.openingGeneration = opening.generation
                return .reviewChanged(fresh)
            }
            return await finishAccountLifecycleCommit(commit, opening: opening)
        } catch {
            guard reviewed.identity.bankLinkIdentity != nil else { throw error }
            throw reviewed.partialFailure
        }
    }

    /// Finish the irreversible unlink before the account action enters History.
    func unlinkBeforeClose(
        _ reviewed: AccountLifecycleReview, opening: BudgetSession
    ) async throws -> AccountLifecycleCommitSQL.UnlinkResult {
        guard reviewed.identity.budgetID == opening.budgetID else { throw CancellationError() }
        try requireOpening(opening)
        let commit = try await AccountLifecycleCommitSQL.commitUnlink(reviewed, in: opening.database)
        guard case .unlinked(let provider, let bankRowID) = commit.outcome else {
            try requireOpening(opening)
            return commit.outcome
        }
        opening.bankSync.generationByAccount[reviewed.identity.accountID] = nil
        _ = await store.finishDurableWrite(
            database: opening.database, budgetID: opening.budgetID,
            generation: opening.generation, change: commit.change
        )
        do {
            try requireOpening(opening)
            if provider == .goCardless {
                try await removeRequisitionIfUnused(bankRowID, opening: opening)
                try requireOpening(opening)
            }
            return commit.outcome
        } catch {
            throw reviewed.partialFailure
        }
    }

    private func removeRequisitionIfUnused(_ bankRowID: String, opening: BudgetSession) async throws {
        let referenced = try await BankSyncLinkSQL.hasBankReference(bankRowID, in: opening.database)
        try requireOpening(opening)
        guard !referenced, let token = try store.keychain.readActualSyncToken(emptyAsAbsent: true) else { return }
        let requisitionID = try await BankSyncLinkSQL.requisitionID(bankRowID, in: opening.database)
        try requireOpening(opening)
        let endpoint = try store.bankSync.bankSyncRoute()
        let transport = try store.transports.goCardlessTransport(for: endpoint.url, role: endpoint.role)
        do {
            try await transport.removeAccount(requisitionID: requisitionID, token: token)
        } catch {
            // Only the POST is best effort. Never include headers, response text or IDs.
            Logger(subsystem: "com.sporez.actualist", category: "BankSync")
                .warning("GoCardless requisition removal failed")
        }
    }

    private func requireOpening(_ opening: BudgetSession) throws {
        try store.requireSyncSession(
            database: opening.database, budgetID: opening.budgetID, generation: opening.generation
        )
    }

    private func applyAccountLifecycle(
        _ command: AccountLifecycleMutationPrecondition,
        budgetID: String
    ) async throws -> AccountLifecycleMutationResult {
        try Task.checkCancellation()
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let commit = try await AccountLifecycleCommitSQL.commitAccountLifecycleMutation(command, in: opening.database)

        return await finishAccountLifecycleCommit(commit, opening: opening)
    }

    private func finishAccountLifecycleCommit<Result: AccountLifecycleRefreshMarkable>(
        _ commit: LocalCommitResult<Result>,
        opening: BudgetSession
    ) async -> Result {
        let database = opening.database
        let budgetID = opening.budgetID
        // A committed account change is durable. Cancellation or refresh failure
        // must not turn it into a failed write that the UI invites the user to repeat.
        let tail = await store.finishDurableCommit(
            database: database,
            budgetID: budgetID,
            change: commit.change,
            invalidatesFeedCachesOnFailure: false,
            requireSession: { [self] in
                try requireOpening(opening)
            },
            reload: { [self] in
                try await store.cacheCoherence.apply(commit.change, database: database, budgetID: budgetID)
            }
        )
        return tail.refreshPending ? commit.outcome.markingRefreshPending() : commit.outcome
    }
}

extension AccountLifecycleWorkflows: AccountLifecycleRepositoryProtocol { }
