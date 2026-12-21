import Foundation
import Observation

/// A cache the store keeps for the open budget, and the tables its reads use.
/// The case order is the refresh order: the budget month (with the category
/// and uncategorized feeds it republishes), reports, accounts, Wallet links, payees, rules,
/// transaction feeds, schedules, the template browser, saved filters and the
/// History diagnostics.
enum BudgetCache: CaseIterable, Hashable, Sendable {
    case monthList, categoryFeeds, uncategorizedFeeds, budgetMonth
    case reports
    case accounts, accountGroups, walletLinks
    case payees
    case rules
    case transactionFeeds
    case schedules
    case templateBrowser
    case savedFilters
    case actionLogDiagnostics

    /// Every table the cache's reads use, from their SQL: a change to any of
    /// them makes the cache stale.
    var tables: Set<String> {
        switch self {
        case .monthList:
            ["preferences", "zero_budgets", "reflect_budgets", "transactions"]
        case .categoryFeeds:
            ["transactions", "accounts", "payees", "payee_mapping", "categories", "category_mapping"]
        case .uncategorizedFeeds:
            // Also the month read behind the category picker.
            Self.budgetMonth.tables
        case .budgetMonth:
            [
                "preferences", "zero_budgets", "reflect_budgets", "zero_budget_months", "transactions", "accounts",
                "category_mapping", "categories", "category_groups", "notes", "payees", "payee_mapping"
            ]
        case .reports:
            [
                "transactions", "accounts", "categories", "category_groups", "category_mapping", "payee_mapping",
                "payees", "zero_budgets", "reflect_budgets", "preferences", "dashboard"
            ]
        case .accounts:
            ["accounts", "transactions", "notes"]
        case .accountGroups:
            ["account_groups"]
        case .walletLinks:
            ["actualist_wallet_links", "preferences"]
        case .payees:
            ["payees", "accounts", "transactions", "payee_mapping", "rules", "schedules", "preferences"]
        case .rules:
            ["rules", "schedules", "payee_mapping"]
        case .transactionFeeds:
            ["transactions", "accounts", "payees", "payee_mapping", "categories", "category_mapping", "preferences"]
        case .schedules:
            [
                "schedules", "schedules_next_date", "rules", "accounts", "payees", "payee_mapping", "transactions",
                "preferences", "actualist_schedule_auto_post_refusals"
            ]
        case .templateBrowser:
            ["preferences", "categories", "category_groups", "notes"]
        case .savedFilters:
            ["transaction_filters"]
        case .actionLogDiagnostics:
            ["actualist_action_log"]
        }
    }

    /// Tables a change can name that no cache reads. Listed so a table that
    /// gains a reader, or a new synced table, must be classified.
    static let tablesNoCacheReads: Set<String> = [
        "banks", "cleanup_groups", "created_budgets", "custom_reports", "dashboard_pages", "payee_locations",
        "pending_transactions", "schedules_json_paths", "tags", "actualist_pending_new_transactions"
    ]

    /// The caches `change` makes stale, in refresh order.
    static func stale(after change: BudgetDataChange) -> [BudgetCache] {
        if change.scope == .wholeBudget { return allCases }
        return allCases.filter { !$0.tables.isDisjoint(with: change.tables) }
    }
}

/// A workflow that keeps some of the store's caches. It brings them in line
/// with the database after a change.
@MainActor
protocol BudgetCacheOwner: AnyObject {
    /// A durable change outlived its refresh. Make the next read miss and
    /// prevent older reads from putting the previous values back.
    func invalidateCaches(_ caches: Set<BudgetCache>, in opening: BudgetSession)

    /// Clears or re-reads `caches` of `budgetID`, as each cache's owner
    /// decides, and publishes them only while the session is still open.
    func refreshCaches(
        _ caches: Set<BudgetCache>,
        after change: BudgetDataChange,
        database: BudgetDatabase,
        budgetID: String
    ) async throws
}

/// A retired refresh releases its own gate. The next opening starts with
/// no waiters, pending changes or reads to supersede.
@MainActor
final class CacheRefreshState {
    fileprivate let gate = CacheRefreshGate()
    fileprivate var pending = BudgetDataChange.none
    var publicationRevision = 0
}

/// The one path from a change to the caches and the screens. Every write
/// tail, History undo, every sync apply and the calendar day change call
/// `apply`, which refreshes or clears each cache that reads a table the change
/// touched, then publishes the change in `revisions`. A screen that copies a
/// cache refetches when its caches' revision moves (`BudgetChangeCursor`),
/// never from a signal of its own. Revisions outlive each opening's caches.
///
/// A change is the session's pending change until a refresh that covers it
/// succeeds. A sync round records it as soon as its messages are in SQLite and
/// `apply` records it before anything can throw, so a failed or cancelled
/// round loses nothing. Closing the budget drops it with the caches.
///
/// Refreshes run one at a time. One that waited covers everything pending by
/// then, so an overlapping change neither drops the running refresh nor
/// publishes before it.
@MainActor
@Observable
final class CacheCoherenceWorkflows {
    // The store creates this lazily and keeps it for its whole life, so the
    // store outlives every holder of it.
    @ObservationIgnored private unowned let store: LocalFirstActualStore
    /// Published once per finished refresh, whether or not it succeeded: the
    /// change is in SQLite either way. A session that opens publishes the whole
    /// budget; one that closes publishes nothing.
    private(set) var revisions = BudgetChangeRevisions()

    init(store: LocalFirstActualStore) {
        self.store = store
    }

    /// Called where the store clears its budget session.
    func resetSession() {
        revisions.closeSession()
    }

    /// Called once a session's database is open, so every screen of the
    /// budget reads it afresh.
    func publishOpenedSession(budgetID: String) {
        revisions.publish(.wholeBudget, budgetID: budgetID)
    }

    /// The newest change to `budgetID` that touched one of `caches`
    /// (`BudgetChangeRevisions.revision`). Observed: a view that reads it
    /// updates only when that value moves.
    func revision(of caches: Set<BudgetCache>, budgetID: String?) -> UInt64? {
        revisions.revision(of: caches, budgetID: budgetID)
    }

    /// Keeps `change` for the next `apply`, while the session that made it is open.
    func recordPending(_ change: BudgetDataChange, database: BudgetDatabase, budgetID: String, generation: Int) {
        guard !change.isEmpty,
              store.ownsSyncSession(database: database, budgetID: budgetID, generation: generation) else { return }
        store.session?.cacheRefresh.pending.formUnion(change)
    }

    /// Refreshes every cache `change` and the pending change make stale, one
    /// owner at a time in the registry's order. `.none` refreshes only what is
    /// pending. Retirement stops the run between owners. The next opening
    /// owns fresh caches, so it cannot see partial results from this run.
    /// A failed refresh leaves the change pending in its own opening.
    ///
    /// No owner may call this from `refreshCaches`: it would wait for itself.
    func apply(_ change: BudgetDataChange, database: BudgetDatabase, budgetID: String) async throws {
        guard let opening = store.session,
              store.ownsSyncSession(database: database, budgetID: budgetID, generation: opening.generation) else {
            throw CancellationError()
        }
        let generation = opening.generation
        let refresh = opening.cacheRefresh
        if !change.isEmpty { refresh.pending.formUnion(change) }
        await refresh.gate.acquire()
        defer { refresh.gate.release() }
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
        // A preceding refresh may have covered this change while we waited.
        let combined = refresh.pending
        guard !combined.isEmpty else { return }
        refresh.pending = .none
        let stale = BudgetCache.stale(after: combined)
        guard !stale.isEmpty else { return }
        // A read already in flight started before this change, so it must not publish.
        refresh.publicationRevision &+= 1
        // Screens refetch after a failed refresh too: the change is durable.
        // A retired session publishes nothing, so no screen reads a closed budget.
        defer {
            if store.ownsSyncSession(database: database, budgetID: budgetID, generation: generation) {
                revisions.publish(combined, budgetID: budgetID)
            }
        }
        var remaining = ownerRuns(stale)[...]
        do {
            while let (owner, caches) = remaining.first {
                try await owner.refreshCaches(caches, after: combined, database: database, budgetID: budgetID)
                try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
                remaining.removeFirst()
            }
        } catch {
            refresh.pending.formUnion(combined)
            // Invalidate before the deferred publication, even on cancellation.
            if store.session === opening {
                for (owner, caches) in remaining {
                    owner.invalidateCaches(caches, in: opening)
                }
            }
            throw error
        }
    }

    /// Consecutive stale caches grouped by owner, in refresh order.
    private func ownerRuns(_ stale: [BudgetCache]) -> [(any BudgetCacheOwner, Set<BudgetCache>)] {
        var runs: [(any BudgetCacheOwner, Set<BudgetCache>)] = []
        for cache in stale {
            let owner = owner(of: cache)
            if let last = runs.last, last.0 === owner {
                runs[runs.count - 1].1.insert(cache)
            } else {
                runs.append((owner, [cache]))
            }
        }
        return runs
    }

    private func owner(of cache: BudgetCache) -> any BudgetCacheOwner {
        switch cache {
        case .monthList, .categoryFeeds, .uncategorizedFeeds, .budgetMonth: store.budget
        case .reports: store.reports
        case .accounts, .accountGroups: store.accounts
        case .walletLinks: store.walletImport
        case .payees: store.payees
        case .rules: store.rules
        case .transactionFeeds: store.transactions
        case .schedules: store.schedules
        case .templateBrowser: store.templates
        case .savedFilters: store.savedFilters
        case .actionLogDiagnostics: store.history
        }
    }
}
