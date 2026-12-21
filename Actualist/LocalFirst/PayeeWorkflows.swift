import Foundation
import Observation

@MainActor
@Observable
final class PayeeCacheState {
    fileprivate(set) var snapshot: PayeeManagementSnapshot?
    @ObservationIgnored fileprivate var reads = CacheReadOrder()
}

/// The repository survives a switch. Each opening owns its snapshot and read order.
@MainActor
final class PayeeWorkflows {
    private unowned let store: LocalFirstActualStore

    init(store: LocalFirstActualStore) {
        self.store = store
    }

    func cachedPayeeManagementSnapshot(budgetID: String) -> PayeeManagementSnapshot? {
        try? BudgetSession.require(store.session, for: budgetID).payees.snapshot
    }

    func refreshPayeeManagementSnapshot(budgetID: String) async throws {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        try await publishPayeeManagementSnapshot(in: opening)
    }

    func publishPayeeManagementSnapshot(in opening: BudgetSession) async throws {
        let database = opening.database
        let budgetID = opening.budgetID
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
        let cache = opening.payees
        let ticket = cache.reads.begin()
        let snapshot = try await PayeeManagementSQL.fetchPayeeManagementSnapshot(in: database)
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
        #if DEBUG
        if let hook = store.testSeams?.payeeSnapshotReadHook {
            try await hook(budgetID)
            try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
        }
        #endif
        if cache.reads.accept(ticket) { cache.snapshot = snapshot }
    }

    func createPayeeAndRefresh(budgetID: String, name: String) async throws {
        _ = try await createPayeeReturningID(budgetID: budgetID, name: name)
    }

    func createPayeeReturningID(budgetID: String, name: String) async throws -> String {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        var builder = LocalFirstSyncMessageBuilder()
        let payeeID = UUID().uuidString
        let mutation = try await PayeeManagementSQL.createPayeeMutation(
            name: name,
            payeeID: payeeID,
            builder: &builder,
            in: opening.database
        )

        try await commit(
            mutation.messages,
            descriptor: .payee(PayeeActionDescriptor(operation: .create, names: [name], writes: mutation.writes)),
            in: opening
        )
        return payeeID
    }

    func renamePayeeAndRefresh(
        budgetID: String,
        payeeID: String,
        name: String
    ) async throws {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        var builder = LocalFirstSyncMessageBuilder()
        let mutation = try await PayeeManagementSQL.renamePayeeMutation(
            payeeID: payeeID,
            name: name,
            builder: &builder,
            in: opening.database
        )

        try await commit(
            mutation.messages,
            descriptor: .payee(PayeeActionDescriptor(operation: .rename, names: [name], writes: mutation.writes)),
            in: opening
        )
    }

    func mergePayeesAndRefresh(
        budgetID: String,
        sourcePayeeIDs: Set<String>,
        targetPayeeID: String
    ) async throws {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let database = opening.database
        #if DEBUG
        await store.testSeams?.userActionBeforeCommitHook?()
        #endif
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
        // Built inside the write so mapping rows a sync pull added since the
        // review are retargeted too, instead of left pointing at a tombstone.
        let change = try await database.commitUserActionPlan(source: .ui) { database, db in
            var builder = LocalFirstSyncMessageBuilder()
            let mutation = try PayeeManagementSQL.mergePayeeMutation(
                sourcePayeeIDs: sourcePayeeIDs,
                targetPayeeID: targetPayeeID,
                builder: &builder,
                in: database,
                db: db
            )
            return UserActionPlan(
                drafts: mutation.messages,
                descriptor: .payee(PayeeActionDescriptor(operation: .merge, names: [], writes: mutation.writes)),
                outcome: ()
            )
        }.change
        await finish(change, in: opening)
    }

    func deletePayeeAndRefresh(budgetID: String, payeeID: String) async throws {
        try await deletePayeesAndRefresh(budgetID: budgetID, payeeIDs: [payeeID])
    }

    func deletePayeesAndRefresh(budgetID: String, payeeIDs: Set<String>) async throws {
        guard !payeeIDs.isEmpty else { return }
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let database = opening.database
        #if DEBUG
        await store.testSeams?.userActionBeforeCommitHook?()
        #endif
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
        // The "unused payee" check runs inside the write, so a transaction a
        // sync pull attached to the payee since the review blocks the delete.
        let change = try await database.commitUserActionPlan(source: .ui) { database, db in
            var builder = LocalFirstSyncMessageBuilder()
            let mutation = try PayeeManagementSQL.deletePayeesMutation(
                payeeIDs: payeeIDs,
                builder: &builder,
                in: database,
                db: db
            )
            return UserActionPlan(
                drafts: mutation.messages,
                descriptor: .payee(PayeeActionDescriptor(operation: .delete, names: [], writes: mutation.writes)),
                outcome: ()
            )
        }.change
        await finish(change, in: opening)
    }

    func updatePayeesAndRefresh(
        budgetID: String,
        updates: [PayeeManagementUpdate]
    ) async throws {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        var builder = LocalFirstSyncMessageBuilder()
        let mutation = try await PayeeManagementSQL.updatePayeesMutation(
            updates: updates,
            builder: &builder,
            in: opening.database
        )
        try await commit(
            mutation.messages,
            descriptor: .payee(PayeeActionDescriptor(operation: .update, names: [], writes: mutation.writes)),
            in: opening
        )
    }

    func setGlobalCategoryLearningAndRefresh(budgetID: String, enabled: Bool) async throws {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        var builder = LocalFirstSyncMessageBuilder()
        let messages = try await PayeeManagementSQL.setGlobalCategoryLearningMessages(
            enabled: enabled,
            builder: &builder,
            in: opening.database
        )
        try await commit(
            messages,
            descriptor: .learningPref(LearningPrefActionDescriptor(after: enabled)),
            in: opening
        )
    }

    private func commit(
        _ messages: [ActualSyncDecodedMessage], descriptor: BudgetActionDescriptor, in opening: BudgetSession
    ) async throws {
        try store.requireSyncSession(database: opening.database, budgetID: opening.budgetID, generation: opening.generation)
        guard !messages.isEmpty else { return }
        let change = try await opening.database.commitUserAction(messages, descriptor: descriptor, source: .ui).change
        await finish(change, in: opening)
    }

    private func finish(_ change: BudgetDataChange, in opening: BudgetSession) async {
        guard store.ownsSyncSession(database: opening.database, budgetID: opening.budgetID, generation: opening.generation) else { return }
        await store.finishCommittedWrite(database: opening.database, budgetID: opening.budgetID, change: change)
    }
}

extension PayeeWorkflows: PayeeRepositoryProtocol { }

extension PayeeWorkflows: BudgetCacheOwner {
    func invalidateCaches(_ caches: Set<BudgetCache>, in opening: BudgetSession) {
        opening.payees.reads.invalidate()
        opening.payees.snapshot = nil
    }

    /// Re-reads the snapshot whether or not a screen loaded it.
    func refreshCaches(
        _ caches: Set<BudgetCache>,
        after change: BudgetDataChange,
        database: BudgetDatabase,
        budgetID: String
    ) async throws {
        guard let opening = store.session else { throw CancellationError() }
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
        try await publishPayeeManagementSnapshot(in: opening)
    }
}
