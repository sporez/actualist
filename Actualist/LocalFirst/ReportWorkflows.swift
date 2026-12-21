import Foundation
import Observation

@MainActor
@Observable
final class ReportCacheState {
    fileprivate var snapshots: [ReportDateRange: ReportsDashboardSnapshot] = [:]
    @ObservationIgnored fileprivate var reads: [ReportDateRange: CacheReadOrder] = [:]
}

/// Dashboard and Shortcut reads share the opening's cache. Explorer and drilldown reads are uncached.
@MainActor
final class ReportWorkflows {
    // The store creates this lazily and keeps it for its whole life, so the
    // store outlives every holder of it.
    private unowned let store: LocalFirstActualStore

    init(store: LocalFirstActualStore) {
        self.store = store
    }

    func reportExplorerSessionIdentity(budgetID: String) -> ReportExplorerSessionIdentity {
        ReportExplorerSessionIdentity(
            budgetID: budgetID,
            generation: store.budgetSessionGeneration
        )
    }

    var cachedDashboardCount: Int { store.session?.reports.snapshots.count ?? 0 }

    func cachedReportsDashboard(
        budgetID: String,
        range: ReportDateRange
    ) -> ReportsDashboardSnapshot? {
        try? BudgetSession.require(store.session, for: budgetID).reports.snapshots[range]
    }

    func refreshReportsDashboard(
        budgetID: String,
        range: ReportDateRange
    ) async throws -> ReportsDashboardSnapshot {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let database = opening.database
        let cache = opening.reports
        let revision = store.cachePublicationRevision
        let ticket = cache.reads[range, default: CacheReadOrder()].begin()
        let snapshot = try await ReportDashboardSQL.fetchReportsDashboard(range: range, in: database)
        #if DEBUG
        await store.testSeams?.readPublicationHook?(.reportsDashboard)
        #endif
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
        if revision == store.cachePublicationRevision, cache.reads[range]?.accept(ticket) == true {
            cache.snapshots[range] = snapshot
        }
        return snapshot
    }

    func reportExplorerSnapshot(
        budgetID: String,
        query: ReportExplorerQuery
    ) async throws -> ReportExplorerSnapshot {
        let database = try store.requireDatabase(for: budgetID)
        let generation = store.budgetSessionGeneration
        let snapshot = try await ReportExplorerSQL.fetchReportExplorer(query: query, in: database)
        guard store.ownsSyncSession(
            database: database,
            budgetID: budgetID,
            generation: generation
        ) else {
            throw CancellationError()
        }
        return snapshot
    }

    func reportTransactionDrilldown(
        budgetID: String,
        request: TransactionDrilldownRequest
    ) async throws -> ReportTransactionDrilldownSnapshot {
        let database = try store.requireDatabase(for: budgetID)
        let generation = store.budgetSessionGeneration
        let result = try await TransactionQuerySQL.fetchTransactionDrilldown(request, in: database)
        let maps = try await TransactionReadSQL.nameMaps(database)
        guard store.ownsSyncSession(
            database: database,
            budgetID: budgetID,
            generation: generation
        ) else {
            throw CancellationError()
        }
        let contributingIDs = Set(result.contributingTransactions.compactMap(\.id))
        let loaded = LoadedAccountTransactions(
            transactions: result.displayTransactions,
            balance: nil,
            accountNames: maps.accountNames,
            categoryNames: maps.categoryNames,
            payeeNames: maps.payeeNames,
            transferPayeeIDs: maps.transferPayeeIDs,
            transferAccountIDsByPayeeID: maps.transferAccountIDsByPayeeID,
            offBudgetAccountIDs: maps.offBudgetAccountIDs,
            reachedEnd: true,
            queryMetadata: TransactionQueryPageMetadata(
                totalMatchCount: result.totalMatchCount,
                querySignature: result.querySignature,
                matchingTransactionIDs: result.matchingTransactionIDs,
                contributingTransactionIDs: contributingIDs,
                attachedContextTransactionIDs: result.attachedContextTransactionIDs
            )
        )
        return ReportTransactionDrilldownSnapshot(
            request: request,
            loaded: loaded,
            contributingTransactionIDs: contributingIDs
        )
    }

    func invalidateReports(budgetID: String? = nil) {
        store.cachePublicationRevision &+= 1
        guard let opening = store.session, budgetID == nil || budgetID == opening.budgetID else { return }
        opening.reports.snapshots.removeAll()
        opening.reports.reads.removeAll()
    }
}

extension ReportWorkflows: ReportsRepositoryProtocol { }

extension ReportWorkflows: BudgetCacheOwner {
    func invalidateCaches(_ caches: Set<BudgetCache>, in opening: BudgetSession) {
        invalidateReports(budgetID: opening.budgetID)
    }

    /// Dashboards are keyed by range, so a stale one is dropped, not re-read.
    func refreshCaches(
        _ caches: Set<BudgetCache>,
        after change: BudgetDataChange,
        database: BudgetDatabase,
        budgetID: String
    ) async throws {
        invalidateReports(budgetID: budgetID)
    }
}
