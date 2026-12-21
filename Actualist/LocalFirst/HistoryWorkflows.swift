import Foundation
import Observation

@MainActor
@Observable
final class HistoryDiagnosticState {
    fileprivate private(set) var snapshot = ActionLogDiagnosticSnapshot.empty
    @ObservationIgnored fileprivate var reads = OperationGeneration()
    @ObservationIgnored private var lastSuccess = 0

    fileprivate func publish(_ result: ActionLogDiagnosticSnapshot?, sequence: Int) {
        guard sequence > lastSuccess else { return }
        // A refresh failure clears the display but leaves an earlier success eligible.
        if result != nil { lastSuccess = sequence }
        snapshot = result ?? .empty
    }
}

/// The repository survives budget switches. Each opening owns its diagnostics.
@MainActor
final class HistoryWorkflows {
    private unowned let store: LocalFirstActualStore

    init(store: LocalFirstActualStore) {
        self.store = store
    }

    /// Count and newest-row age for diagnostics. Uses the snapshot refreshed
    /// after open and local writes so Settings can stay synchronous.
    func actionLogDiagnosticStats(now: Date = Date()) -> (count: Int, newestAgeSeconds: Int?) {
        let snapshot = store.session?.history.snapshot ?? .empty
        let age = snapshot.newestCreatedAt.map { max(0, Int(now.timeIntervalSince($0))) }
        return (snapshot.count, age)
    }

    func refreshActionLogDiagnosticSnapshot(database: BudgetDatabase, bestEffort: Bool = false) async {
        guard let opening = store.session, !Task.isCancelled,
              store.ownsSyncSession(database: database, budgetID: opening.budgetID, generation: opening.generation) else { return }
        let sequence = opening.history.reads.begin()
        let snapshot = try? await ActionLogStorageSQL.actionLogDiagnosticSnapshot(in: database)
        #if DEBUG
        await store.testSeams?.readPublicationHook?(.actionLogDiagnostics)
        #endif
        guard store.session === opening, !Task.isCancelled, snapshot != nil || !bestEffort else { return }
        opening.history.publish(snapshot, sequence: sequence)
    }

    /// Newest-first local money-flow gestures for the open budget.
    func recentBudgetActions(budgetID: String) async throws -> [BudgetActionRecord] {
        let database = try store.requireDatabase(for: budgetID)
        let generation = store.budgetSessionGeneration
        let records = try await ActionLogStorageSQL.recentBudgetActions(in: database)
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
        return records
    }

    /// Live and historical category names for History rows. Deleted categories
    /// simply have no entry; the view model labels them.
    func budgetActionCategoryNames(budgetID: String) async throws -> [String: String] {
        let database = try store.requireDatabase(for: budgetID)
        let generation = store.budgetSessionGeneration
        let categories = try await CategorySQL.fetchCategories(in: database)
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
        return categories.namesByID
    }

    private func undoRecord(actionID: String, budgetID: String) async throws -> (BudgetSession, BudgetActionRecord) {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let record = try await ActionLogStorageSQL.actionLogRecord(id: actionID, in: opening.database)
        #if DEBUG
        await store.testSeams?.readPublicationHook?(.historyUndoRecord)
        #endif
        try store.requireSyncSession(database: opening.database, budgetID: budgetID, generation: opening.generation)
        guard let record else {
            throw LocalFirstError.refusedChange("This action is no longer in History.")
        }
        return (opening, record)
    }

    /// Current → proposed amounts for the undo review, or a typed block reason.
    /// The conflict check also runs inside the commit; this read is display only.
    func budgetActionUndoPreview(actionID: String, budgetID: String) async throws -> BudgetActionUndoPreview {
        let (opening, record) = try await undoRecord(actionID: actionID, budgetID: budgetID)
        let preview = try await ActionLogSQL.actionUndoPreview(record: record, in: opening.database)
        try store.requireSyncSession(database: opening.database, budgetID: budgetID, generation: opening.generation)
        return preview
    }

    /// An undo marks the original row. Retirement after commit skips only the tail.
    func undoBudgetActionAndRefresh(actionID: String, budgetID: String) async throws {
        let (opening, record) = try await undoRecord(actionID: actionID, budgetID: budgetID)
        let change = try await opening.database.commitActionUndo(record: record).change
        guard store.session === opening else { return }
        await store.finishCommittedWrite(database: opening.database, budgetID: budgetID, change: change)
    }
}

extension HistoryWorkflows: BudgetHistoryRepositoryProtocol { }

extension HistoryWorkflows: BudgetCacheOwner {
    func invalidateCaches(_ caches: Set<BudgetCache>, in opening: BudgetSession) {
        opening.history.publish(.empty, sequence: opening.history.reads.begin())
    }

    func refreshCaches(
        _ caches: Set<BudgetCache>,
        after change: BudgetDataChange,
        database: BudgetDatabase,
        budgetID: String
    ) async throws {
        await refreshActionLogDiagnosticSnapshot(database: database)
    }
}
