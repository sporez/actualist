import Testing
@testable import Actualist

/// The registry that decides which caches a change makes stale.
struct CacheCoherenceRegistryTests {
    /// Local tables a change names (`BudgetDataChange`).
    private static let localTables: Set<String> = [
        "actualist_action_log", "actualist_pending_new_transactions", "actualist_schedule_auto_post_refusals",
        "actualist_wallet_links"
    ]

    @Test func everyTableAChangeCanNameIsClassified() {
        let read = BudgetCache.allCases.reduce(into: Set<String>()) { $0.formUnion($1.tables) }
        let nameable = ActualSyncDatasetPolicy.knownTables.union(Self.localTables)

        #expect(BudgetCache.allCases.filter(\.tables.isEmpty).isEmpty)
        #expect(read.intersection(BudgetCache.tablesNoCacheReads).isEmpty)
        #expect(nameable.subtracting(read).subtracting(BudgetCache.tablesNoCacheReads).isEmpty)
        #expect(read.union(BudgetCache.tablesNoCacheReads).subtracting(nameable).isEmpty)
    }

    /// Which caches read each table, in refresh order, written out from the
    /// SQL each cache runs.
    private static let readers: [String: [BudgetCache]] = [
        "accounts": [.categoryFeeds, .uncategorizedFeeds, .budgetMonth, .reports, .accounts, .payees, .transactionFeeds, .schedules],
        "account_groups": [.accountGroups],
        "categories": [.categoryFeeds, .uncategorizedFeeds, .budgetMonth, .reports, .transactionFeeds, .templateBrowser],
        "category_groups": [.uncategorizedFeeds, .budgetMonth, .reports, .templateBrowser],
        "category_mapping": [.categoryFeeds, .uncategorizedFeeds, .budgetMonth, .reports, .transactionFeeds],
        "dashboard": [.reports],
        "notes": [.uncategorizedFeeds, .budgetMonth, .accounts, .templateBrowser],
        "payee_mapping": [
            .categoryFeeds, .uncategorizedFeeds, .budgetMonth, .reports, .payees, .rules, .transactionFeeds, .schedules
        ],
        "payees": [.categoryFeeds, .uncategorizedFeeds, .budgetMonth, .reports, .payees, .transactionFeeds, .schedules],
        "preferences": [
            .monthList, .uncategorizedFeeds, .budgetMonth, .reports, .walletLinks, .payees, .transactionFeeds,
            .schedules, .templateBrowser
        ],
        "reflect_budgets": [.monthList, .uncategorizedFeeds, .budgetMonth, .reports],
        "zero_budgets": [.monthList, .uncategorizedFeeds, .budgetMonth, .reports],
        "zero_budget_months": [.uncategorizedFeeds, .budgetMonth],
        "rules": [.payees, .rules, .schedules],
        "schedules": [.payees, .rules, .schedules],
        "schedules_next_date": [.schedules],
        "transaction_filters": [.savedFilters],
        "transactions": [
            .monthList, .categoryFeeds, .uncategorizedFeeds, .budgetMonth, .reports, .accounts, .payees,
            .transactionFeeds, .schedules
        ],
        "actualist_wallet_links": [.walletLinks],
        "actualist_action_log": [.actionLogDiagnostics],
        "actualist_schedule_auto_post_refusals": [.schedules]
    ]

    @Test(arguments: ActualSyncDatasetPolicy.knownTables.union(localTables).sorted())
    func aChangeToATableReachesExactlyTheCachesThatReadIt(_ table: String) {
        let change = BudgetDataChange(tables: [table], scope: .tables)

        #expect(BudgetCache.stale(after: change) == Self.readers[table] ?? [])
        #expect(BudgetCache.stale(after: .wholeBudget) == BudgetCache.allCases)
        #expect(BudgetCache.stale(after: .none).isEmpty)
    }
}
