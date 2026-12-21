import Foundation
import Observation

@MainActor
@Observable
final class TransactionFeedCacheState {
    fileprivate var pages: [TransactionFeedCacheKey: LoadedAccountTransactions] = [:]
    fileprivate var categories: [CategoryFeedCacheKey: LoadedAccountTransactions] = [:]
    fileprivate var uncategorized: [UncategorizedFeedCacheKey: LoadedUncategorizedTransactions] = [:]
    @ObservationIgnored fileprivate var requests = TransactionFeedRequestIdentity()
}

/// A page and every ticket that can replace it belong to one opening.
@MainActor
final class TransactionFeedCacheWorkflows {
    private unowned let store: LocalFirstActualStore
    private let pageSize = 100

    init(store: LocalFirstActualStore) {
        self.store = store
    }

    var cachedFeedCounts: (accounts: Int, spending: Int, categories: Int) {
        guard let cache = store.session?.transactionFeeds else { return (0, 0, 0) }
        let spending = cache.pages.keys.count { $0.scope == .spending }
        return (cache.pages.count - spending, spending, cache.categories.count)
    }

    func cachedPage(for key: TransactionFeedCacheKey) -> LoadedAccountTransactions? {
        store.session?.transactionFeeds.pages[key]
    }

    func refresh(_ key: TransactionFeedCacheKey) async throws {
        let opening = try BudgetSession.require(store.session, for: key.budgetID)
        let cache = opening.transactionFeeds
        let ticket = cache.requests.begin(for: key)
        let loaded = try await readWindow(key, in: opening)
        guard store.session === opening, cache.requests.accepts(ticket) else { throw CancellationError() }
        cache.pages[key] = loaded
    }

    func loadOlder(_ key: TransactionFeedCacheKey) async throws {
        let opening = try BudgetSession.require(store.session, for: key.budgetID)
        let cache = opening.transactionFeeds
        guard let current = cache.pages[key] else {
            try await refresh(key)
            return
        }
        guard !current.reachedEnd else { return }
        let ticket = cache.requests.begin(for: key)
        let older = try await readPage(key, in: opening, limit: pageSize, offset: current.nextOffset)
        guard store.session === opening, cache.requests.accepts(ticket),
              cache.pages[key]?.nextOffset == current.nextOffset else {
            throw CancellationError()
        }
        cache.pages[key] = current.appendingPage(older)
    }

    /// Searches neither compete for a browse ticket nor replace its window.
    func page(_ key: TransactionFeedCacheKey, limit: Int?, offset: Int) async throws -> LoadedAccountTransactions {
        let opening = try BudgetSession.require(store.session, for: key.budgetID)
        return try await readPage(key, in: opening, limit: limit, offset: offset)
    }

    private func readWindow(
        _ key: TransactionFeedCacheKey, in opening: BudgetSession
    ) async throws -> LoadedAccountTransactions {
        let limit = max(opening.transactionFeeds.pages[key]?.nextOffset ?? 0, pageSize)
        return try await readPage(key, in: opening, limit: limit, offset: 0)
    }

    private func readPage(
        _ key: TransactionFeedCacheKey, in opening: BudgetSession, limit: Int?, offset: Int
    ) async throws -> LoadedAccountTransactions {
        #if DEBUG
        try await store.testSeams?.transactionFeedPageReadHook?(key, key.query.text, limit, offset)
        #endif
        let database = opening.database
        let maps = try await TransactionReadSQL.nameMaps(database)
        let page: TransactionQuerySQL.TransactionQueryPage
        let balance: Int?
        let runningBalanceSetting: Bool?
        switch key.scope {
        case .account(let accountID):
            let account = try await TransactionQuerySQL.fetchAccountTransactionQueryPage(
                accountID: accountID, query: key.query, limit: limit, offset: offset, in: database
            )
            page = account.page
            balance = account.balance
            runningBalanceSetting = account.runningBalanceSetting
        case .spending:
            page = try await TransactionQuerySQL.fetchTransactionQueryPage(
                scope: .spending, query: key.query, limit: limit, offset: offset, in: database
            )
            balance = nil
            runningBalanceSetting = nil
        }
        #if DEBUG
        await store.testSeams?.readPublicationHook?(.transactionFeedPage)
        #endif
        guard store.session === opening, store.ownsSyncSession(database: database, budgetID: key.budgetID) else {
            throw CancellationError()
        }
        return LoadedAccountTransactions(
            transactions: page.transactions,
            balance: balance,
            accountNames: maps.accountNames,
            categoryNames: maps.categoryNames,
            payeeNames: maps.payeeNames,
            transferPayeeIDs: maps.transferPayeeIDs,
            transferAccountIDsByPayeeID: maps.transferAccountIDsByPayeeID,
            offBudgetAccountIDs: maps.offBudgetAccountIDs,
            reachedEnd: page.reachedEnd,
            nextOffset: page.nextOffset,
            queryMetadata: TransactionQueryPageMetadata(
                totalMatchCount: page.totalMatchCount,
                querySignature: page.querySignature,
                matchingTransactionIDs: page.matchingTransactionIDs,
                contributingTransactionIDs: page.contributingTransactionIDs,
                attachedContextTransactionIDs: page.attachedContextTransactionIDs
            ),
            runningBalanceSetting: runningBalanceSetting
        )
    }

    /// Only after a failed replacement. Visible feeds reload a missing page on publication.
    func invalidateBudgetFeeds(_ caches: Set<BudgetCache>, in opening: BudgetSession) {
        if caches.contains(.categoryFeeds) { opening.transactionFeeds.categories.removeAll() }
        if caches.contains(.uncategorizedFeeds) { opening.transactionFeeds.uncategorized.removeAll() }
    }

    func invalidatePages(in opening: BudgetSession) {
        let cache = opening.transactionFeeds
        for key in cache.requests.keys(forBudget: opening.budgetID).union(cache.pages.keys) {
            _ = cache.requests.begin(for: key)
        }
        cache.pages.removeAll()
    }

    /// Reserve every key before the first read. If even one ticket loses,
    /// rebuild the whole set so filters never observe a partial replacement.
    func refreshLoadedPages(in opening: BudgetSession, accountIDs: Set<String>) async throws {
        let cache = opening.transactionFeeds
        let budgetID = opening.budgetID
        while true {
            try requireCurrent(opening)
            var keys = cache.requests.keys(forBudget: budgetID).union(cache.pages.keys)
            keys.formUnion(accountIDs.map { .account(budgetID: budgetID, accountID: $0) })
            let tickets = keys.sorted(by: transactionFeedCacheKeyOrder).map { cache.requests.begin(for: $0) }
            var candidates: [TransactionFeedCacheKey: LoadedAccountTransactions] = [:]
            for ticket in tickets {
                try Task.checkCancellation()
                let loaded = try await readWindow(ticket.key, in: opening)
                try requireCurrent(opening)
                guard cache.requests.accepts(ticket) else { break }
                candidates[ticket.key] = loaded
            }
            guard cache.requests.accepts(tickets) else { continue }
            try requireCurrent(opening)
            cache.pages.merge(candidates) { _, refreshed in refreshed }
            return
        }
    }

    private func transactionFeedCacheKeyOrder(
        _ lhs: TransactionFeedCacheKey,
        _ rhs: TransactionFeedCacheKey
    ) -> Bool {
        let lhsScope = transactionFeedScopeOrder(lhs.scope)
        let rhsScope = transactionFeedScopeOrder(rhs.scope)
        if lhsScope != rhsScope { return lhsScope < rhsScope }
        return lhs.querySignature.stableSortKey < rhs.querySignature.stableSortKey
    }

    private func transactionFeedScopeOrder(_ scope: TransactionFeedCacheScope) -> String {
        switch scope {
        case .account(let accountID): "account|\(accountID)"
        case .spending: "spending"
        }
    }

    func cachedCategory(_ key: CategoryFeedCacheKey) -> LoadedAccountTransactions? {
        store.session?.transactionFeeds.categories[key]
    }

    func refreshCategory(_ key: CategoryFeedCacheKey) async throws {
        let opening = try BudgetSession.require(store.session, for: key.budgetID)
        while true {
            let revision = store.cachePublicationRevision
            let maps = try await TransactionReadSQL.nameMaps(opening.database)
            let transactions = try await TransactionReadSQL.fetchTransactions(in: opening.database)
            #if DEBUG
            await store.testSeams?.readPublicationHook?(.categoryFeed)
            #endif
            try requireCurrent(opening)
            if revision == store.cachePublicationRevision {
                publishCategory(key, in: opening, allTransactions: transactions, maps: maps)
                return
            }
            // A change refreshed an existing feed. An unread key still needs its first snapshot.
            if cachedCategory(key) != nil { return }
        }
    }

    private func publishCategory(
        _ key: CategoryFeedCacheKey, in opening: BudgetSession,
        allTransactions: [ActualTransaction], maps: TransactionReadSQL.NameMaps
    ) {
        let transactions = allTransactions.filter { $0.belongs(toCategory: key.categoryID, month: key.month) }
        opening.transactionFeeds.categories[key] = LoadedAccountTransactions(
            transactions: transactions,
            balance: nil,
            accountNames: maps.accountNames,
            categoryNames: maps.categoryNames,
            payeeNames: maps.payeeNames,
            transferPayeeIDs: maps.transferPayeeIDs,
            transferAccountIDsByPayeeID: maps.transferAccountIDsByPayeeID,
            offBudgetAccountIDs: maps.offBudgetAccountIDs,
            reachedEnd: true
        )
    }

    func cachedUncategorized(_ key: UncategorizedFeedCacheKey) -> LoadedUncategorizedTransactions? {
        store.session?.transactionFeeds.uncategorized[key]
    }

    func uncategorized(_ key: UncategorizedFeedCacheKey) async throws -> LoadedUncategorizedTransactions {
        let opening = try BudgetSession.require(store.session, for: key.budgetID)
        while true {
            try requireCurrent(opening)
            let revision = store.cachePublicationRevision
            let maps = try await TransactionReadSQL.nameMaps(opening.database)
            let rows = try await TransactionReadSQL.fetchUncategorizedTransactions(in: opening.database)
            #if DEBUG
            await store.testSeams?.readPublicationHook?(.uncategorizedFeed)
            #endif
            if let loaded = try await publishUncategorized(key, in: opening, revision: revision, rows: rows, maps: maps) {
                return loaded
            }
            // Callers consume the returned rows directly. A change during the
            // read invalidates both those rows and the month's picker.
        }
    }

    private func publishUncategorized(
        _ key: UncategorizedFeedCacheKey, in opening: BudgetSession, revision: Int,
        rows: [ActualTransaction], maps: TransactionReadSQL.NameMaps
    ) async throws -> LoadedUncategorizedTransactions? {
        let month = try await BudgetMonthSQL.fetchBudgetMonth(month: key.month, in: opening.database)
        try requireCurrent(opening)
        guard revision == store.cachePublicationRevision else { return nil }
        let loaded = LoadedUncategorizedTransactions(
            transactions: rows,
            accountNames: maps.accountNames,
            categoryNames: maps.categoryNames,
            payeeNames: maps.payeeNames,
            transferPayeeIDs: maps.transferPayeeIDs,
            transferAccountIDsByPayeeID: maps.transferAccountIDsByPayeeID,
            offBudgetAccountIDs: maps.offBudgetAccountIDs,
            categoryGroups: month.editorCategoryGroups(currency: store.budgetCurrency(budgetID: key.budgetID))
        )
        opening.transactionFeeds.uncategorized[key] = loaded
        return loaded
    }

    /// Share one name lookup and one table read per feed kind across all loaded months.
    func republishFeeds(categories: Bool, uncategorized: Bool, in opening: BudgetSession) async throws {
        let cache = opening.transactionFeeds
        let scopes = categories ? Array(cache.categories.keys) : []
        let pickers = uncategorized ? Array(cache.uncategorized.keys) : []
        guard !scopes.isEmpty || !pickers.isEmpty else { return }
        let revision = store.cachePublicationRevision
        let maps = try await TransactionReadSQL.nameMaps(opening.database)
        if !scopes.isEmpty {
            let transactions = try await TransactionReadSQL.fetchTransactions(in: opening.database)
            try requireCurrent(opening)
            for key in scopes {
                publishCategory(key, in: opening, allTransactions: transactions, maps: maps)
            }
        }
        if !pickers.isEmpty {
            let rows = try await TransactionReadSQL.fetchUncategorizedTransactions(in: opening.database)
            #if DEBUG
            await store.testSeams?.readPublicationHook?(.uncategorizedFeed)
            #endif
            for key in pickers {
                _ = try await publishUncategorized(key, in: opening, revision: revision, rows: rows, maps: maps)
            }
        }
        try requireCurrent(opening)
    }

    private func requireCurrent(_ opening: BudgetSession) throws {
        guard store.session === opening else { throw CancellationError() }
        try store.requireSyncSession(database: opening.database, budgetID: opening.budgetID, generation: opening.generation)
    }
}
