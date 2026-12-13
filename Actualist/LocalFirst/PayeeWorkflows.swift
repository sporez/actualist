import Foundation

/// Payees screen and Shortcuts payee access on the store: the payee
/// management snapshot and its writes, which `HistoryWorkflows` undoes. The
/// store owns it; the snapshot cache stays on the store, which clears it on
/// `closeOpenBudget`.
@MainActor
final class PayeeWorkflows {
    // The store creates this lazily and keeps it for its whole life, so the
    // store outlives every holder of it.
    private unowned let store: LocalFirstActualStore

    init(store: LocalFirstActualStore) {
        self.store = store
    }

    func cachedPayeeManagementSnapshot(budgetID: String) -> PayeeManagementSnapshot? {
        store.payeesByBudget[budgetID]
    }

    func refreshPayeeManagementSnapshot(budgetID: String) async throws {
        let database = try store.requireDatabase(for: budgetID)
        try await publishPayeeManagementSnapshot(database: database, budgetID: budgetID)
    }

    /// Reads the payee snapshot and publishes it only while the session that
    /// asked is still open, so a reload that outlives `closeOpenBudget` cannot
    /// repopulate cleared caches. The one publisher for the attached tails and
    /// the standalone refresh.
    func publishPayeeManagementSnapshot(database: BudgetDatabase, budgetID: String) async throws {
        let generation = store.budgetSessionGeneration
        let snapshot = try await PayeeManagementSQL.fetchPayeeManagementSnapshot(in: database)
        #if DEBUG
        await store.testSeams?.payeeSnapshotReadHook?(budgetID)
        #endif
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
        store.payeesByBudget[budgetID] = snapshot
    }

    func createPayeeAndRefresh(budgetID: String, name: String) async throws {
        let database = try store.requireDatabase(for: budgetID)
        var builder = LocalFirstSyncMessageBuilder()
        let payeeID = UUID().uuidString
        let mutation = try await PayeeManagementSQL.createPayeeMutation(
            name: name,
            payeeID: payeeID,
            builder: &builder,
            in: database
        )

        let change = try await database.commitUserAction(
            mutation.messages,
            descriptor: .payee(PayeeActionDescriptor(operation: .create, names: [name], writes: mutation.writes)),
            source: .ui
        ).change
        try await store.finishCommittedWrite(database: database, budgetID: budgetID, change: change) {
            try await reloadAfterPayeeMutation(database: database, budgetID: budgetID)
        }
    }

    func renamePayeeAndRefresh(
        budgetID: String,
        payeeID: String,
        name: String
    ) async throws {
        let database = try store.requireDatabase(for: budgetID)
        var builder = LocalFirstSyncMessageBuilder()
        let mutation = try await PayeeManagementSQL.renamePayeeMutation(
            payeeID: payeeID,
            name: name,
            builder: &builder,
            in: database
        )
        guard !mutation.messages.isEmpty else {
            return
        }

        let change = try await database.commitUserAction(
            mutation.messages,
            descriptor: .payee(PayeeActionDescriptor(operation: .rename, names: [name], writes: mutation.writes)),
            source: .ui
        ).change
        try await store.finishCommittedWrite(database: database, budgetID: budgetID, change: change) {
            try await reloadAfterPayeeMutation(database: database, budgetID: budgetID)
        }
    }

    func mergePayeesAndRefresh(
        budgetID: String,
        sourcePayeeIDs: Set<String>,
        targetPayeeID: String
    ) async throws {
        let database = try store.requireDatabase(for: budgetID)
        #if DEBUG
        await store.testSeams?.userActionBeforeCommitHook?()
        #endif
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
        try await store.finishCommittedWrite(database: database, budgetID: budgetID, change: change) {
            try await reloadAfterPayeeMutation(database: database, budgetID: budgetID)
        }
    }

    func deletePayeeAndRefresh(budgetID: String, payeeID: String) async throws {
        try await deletePayeesAndRefresh(budgetID: budgetID, payeeIDs: [payeeID])
    }

    func deletePayeesAndRefresh(budgetID: String, payeeIDs: Set<String>) async throws {
        guard !payeeIDs.isEmpty else { return }
        let database = try store.requireDatabase(for: budgetID)
        #if DEBUG
        await store.testSeams?.userActionBeforeCommitHook?()
        #endif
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
        try await store.finishCommittedWrite(database: database, budgetID: budgetID, change: change) {
            try await reloadAfterPayeeMutation(database: database, budgetID: budgetID)
        }
    }

    func updatePayeesAndRefresh(
        budgetID: String,
        updates: [PayeeManagementUpdate]
    ) async throws {
        let database = try store.requireDatabase(for: budgetID)
        var builder = LocalFirstSyncMessageBuilder()
        let mutation = try await PayeeManagementSQL.updatePayeesMutation(
            updates: updates,
            builder: &builder,
            in: database
        )
        guard !mutation.messages.isEmpty else { return }
        let change = try await database.commitUserAction(
            mutation.messages,
            descriptor: .payee(PayeeActionDescriptor(operation: .update, names: [], writes: mutation.writes)),
            source: .ui
        ).change
        try await store.finishCommittedWrite(database: database, budgetID: budgetID, change: change) {
            try await reloadAfterPayeeMutation(database: database, budgetID: budgetID)
        }
    }

    func setGlobalCategoryLearningAndRefresh(budgetID: String, enabled: Bool) async throws {
        let database = try store.requireDatabase(for: budgetID)
        var builder = LocalFirstSyncMessageBuilder()
        let messages = try await PayeeManagementSQL.setGlobalCategoryLearningMessages(
            enabled: enabled,
            builder: &builder,
            in: database
        )
        guard !messages.isEmpty else { return }
        let change = try await database.commitUserAction(
            messages,
            descriptor: .learningPref(LearningPrefActionDescriptor(after: enabled)),
            source: .ui
        ).change
        try await store.finishCommittedWrite(database: database, budgetID: budgetID, change: change) {
            try await reloadAfterPayeeMutation(database: database, budgetID: budgetID)
        }
    }

    func reloadAfterPayeeMutation(
        database: BudgetDatabase,
        budgetID: String
    ) async throws {
        try await store.reloadSelectedBudgetCache(budgetID: budgetID)
        try await publishPayeeManagementSnapshot(database: database, budgetID: budgetID)
        store.reports.invalidateReports(budgetID: budgetID)

        try await store.transactions.refreshLoadedTransactionFeedCaches(database: database, budgetID: budgetID)
        await store.history.refreshActionLogDiagnosticSnapshot(database: database)
    }
}

extension PayeeWorkflows: PayeeRepositoryProtocol { }
