import Foundation
import GRDB
import Testing
@testable import Actualist

extension LocalFirstActualStoreTests {
    @Test func structuredQueryCachesRemainDistinctAndBulkRefreshUsesTheirTypedKeys() async throws {
        let database = try await TransactionStatusFilterTestSupport.database()
        let store = makeStore()
        store.installTestSession(database: database, budgetID: "status-budget")
        try await store.accounts.refreshAccountsWithBalances(budgetID: "status-budget")
        let categoryQuery = TransactionFeedQuery(
            conditions: [.category(.equals("groceries"))]
        )
        let accountQuery = TransactionFeedQuery(
            conditions: [.account(.equals("savings"))]
        )

        try await store.transactions.refreshTransactions(
            budgetID: "status-budget",
            scope: .spending,
            query: categoryQuery
        )
        try await store.transactions.refreshTransactions(
            budgetID: "status-budget",
            scope: .spending,
            query: accountQuery
        )

        let categoryPage = try #require(store.transactions.cachedTransactions(
            budgetID: "status-budget",
            scope: .spending,
            query: categoryQuery
        ))
        let accountPage = try #require(store.transactions.cachedTransactions(
            budgetID: "status-budget",
            scope: .spending,
            query: accountQuery
        ))
        #expect(categoryPage.querySignature == categoryQuery.signature)
        #expect(accountPage.querySignature == accountQuery.signature)
        #expect(categoryPage != accountPage)

        try await store.transactions.refreshCaches([.transactionFeeds], after: .none, database: database, budgetID: "status-budget")

        #expect(store.transactions.cachedTransactions(
            budgetID: "status-budget",
            scope: .spending,
            query: categoryQuery
        ) == categoryPage)
        #expect(store.transactions.cachedTransactions(
            budgetID: "status-budget",
            scope: .spending,
            query: accountQuery
        ) == accountPage)
    }

    @Test func filteredFeedCachesRemainDistinctAcrossSearchPaginationAndCacheRefresh() async throws {
        let database = try await TransactionStatusFilterTestSupport.database()
        let store = makeStore()
        store.installTestSession(database: database, budgetID: "status-budget")
        try await store.accounts.refreshAccountsWithBalances(budgetID: "status-budget")

        try await store.transactions.refreshTransactions(budgetID: "status-budget", scope: .account("checking"), query: TransactionFeedQuery())
        try await store.transactions.refreshTransactions(
            budgetID: "status-budget", scope: .account("checking"), query: TransactionFeedQuery(status: .cleared)
        )
        try await store.transactions.refreshTransactions(
            budgetID: "status-budget", scope: .spending, query: TransactionFeedQuery(status: .uncategorized)
        )

        let all = try #require(store.transactions.cachedTransactions(budgetID: "status-budget", scope: .account("checking"), query: TransactionFeedQuery()))
        let cleared = try #require(store.transactions.cachedTransactions(
            budgetID: "status-budget", scope: .account("checking"), query: TransactionFeedQuery(status: .cleared)
        ))
        let uncategorized = try #require(store.transactions.cachedTransactions(
            budgetID: "status-budget", scope: .spending, query: TransactionFeedQuery(status: .uncategorized)
        ))
        #expect(all.transactions.contains { $0.id == "status-reconciled" })
        #expect(cleared.transactions.compactMap(\.id).filter { $0.hasPrefix("status-") } == ["status-cleared"])
        #expect(cleared.balance == all.balance)
        #expect(uncategorized.transactions.contains { $0.id == "mixed-parent" })

        let firstSearch = try await store.transactions.transactionPage(
            budgetID: "status-budget",
            scope: .spending,
            query: TransactionFeedQuery(status: .uncleared, text: "status-search-needle"),
            limit: 50,
            offset: 0
        )
        let secondSearch = try await store.transactions.transactionPage(
            budgetID: "status-budget",
            scope: .spending,
            query: TransactionFeedQuery(status: .uncleared, text: "status-search-needle"),
            limit: 50,
            offset: firstSearch.nextOffset
        )
        #expect(firstSearch.transactions.count == 50)
        #expect(firstSearch.nextOffset == 50)
        #expect(!firstSearch.reachedEnd)
        #expect(secondSearch.transactions.count == 3)
        #expect(secondSearch.nextOffset == 53)
        #expect(secondSearch.reachedEnd)

        try await store.transactions.refreshCaches([.transactionFeeds], after: .none, database: database, budgetID: "status-budget")
        #expect(store.transactions.cachedTransactions(budgetID: "status-budget", scope: .account("checking"), query: TransactionFeedQuery()) == all)
        #expect(store.transactions.cachedTransactions(
            budgetID: "status-budget", scope: .account("checking"), query: TransactionFeedQuery(status: .cleared)
        ) == cleared)
        #expect(store.transactions.cachedTransactions(
            budgetID: "status-budget", scope: .spending, query: TransactionFeedQuery(status: .uncategorized)
        ) == uncategorized)
    }

    @Test func newerRefreshRejectsOlderPageAndLeavesNextPageAvailable() async throws {
        let database = try await TransactionStatusFilterTestSupport.database()
        let gate = TransactionFeedReadGate()
        let store = LocalFirstActualStore()
        store.seams.transactionFeedPageReadHook = { key, query, limit, offset in
            await gate.pauseIfRequested(key: key, query: query, limit: limit, offset: offset)
        }
        store.installTestSession(database: database, budgetID: "status-budget")
        try await store.accounts.refreshAccountsWithBalances(budgetID: "status-budget")
        try await store.transactions.refreshTransactions(budgetID: "status-budget", scope: .account("checking"), query: TransactionFeedQuery())

        let nextOffset = try #require(store.transactions.cachedTransactions(
            budgetID: "status-budget", scope: .account("checking"), query: .all
        )).nextOffset
        gate.holdNextRead { key, query, _, offset in
            key == .account(budgetID: "status-budget", accountID: "checking")
                && query == nil && offset == nextOffset
        }
        let olderLoad = Task {
            try await store.transactions.loadOlderTransactions(
            budgetID: "status-budget", scope: .account("checking"), query: TransactionFeedQuery()
        )
        }
        await gate.waitUntilSuspended()

        try await store.transactions.refreshTransactions(budgetID: "status-budget", scope: .account("checking"), query: TransactionFeedQuery())
        gate.release()
        await #expect(throws: CancellationError.self) { try await olderLoad.value }

        try await store.transactions.loadOlderTransactions(
            budgetID: "status-budget", scope: .account("checking"), query: TransactionFeedQuery()
        )
        let completed = try #require(store.transactions.cachedTransactions(
            budgetID: "status-budget", scope: .account("checking"), query: TransactionFeedQuery()
        ))
        #expect(completed.transactions.count > 100)
        #expect(completed.reachedEnd)
    }

    @Test func concurrentOlderReadsKeepTheCommittedWindowAndNextOffset() async throws {
        let database = try await TransactionStatusFilterTestSupport.database()
        try await TransactionStatusFilterTestSupport.appendTransactions(
            count: 120,
            prefix: "concurrent-older",
            to: database
        )
        let gate = TransactionFeedReadGate()
        let store = LocalFirstActualStore()
        store.seams.transactionFeedPageReadHook = { key, query, limit, offset in
            await gate.pauseIfRequested(key: key, query: query, limit: limit, offset: offset)
        }
        store.installTestSession(database: database, budgetID: "status-budget")
        try await store.accounts.refreshAccountsWithBalances(budgetID: "status-budget")
        try await store.transactions.refreshTransactions(budgetID: "status-budget", scope: .account("checking"), query: TransactionFeedQuery())

        let nextOffset = try #require(store.transactions.cachedTransactions(
            budgetID: "status-budget", scope: .account("checking"), query: .all
        )).nextOffset
        gate.holdNextRead { key, query, _, offset in
            key == .account(budgetID: "status-budget", accountID: "checking")
                && query == nil && offset == nextOffset
        }
        let supersededLoad = Task {
            try await store.transactions.loadOlderTransactions(
            budgetID: "status-budget", scope: .account("checking"), query: TransactionFeedQuery()
        )
        }
        await gate.waitUntilSuspended()

        try await store.transactions.loadOlderTransactions(
            budgetID: "status-budget", scope: .account("checking"), query: TransactionFeedQuery()
        )
        let committedPage = try #require(store.transactions.cachedTransactions(
            budgetID: "status-budget", scope: .account("checking"), query: TransactionFeedQuery()
        ))
        gate.release()
        await #expect(throws: CancellationError.self) { try await supersededLoad.value }
        #expect(store.transactions.cachedTransactions(
            budgetID: "status-budget", scope: .account("checking"), query: TransactionFeedQuery()
        ) == committedPage)

        try await store.transactions.loadOlderTransactions(
            budgetID: "status-budget", scope: .account("checking"), query: TransactionFeedQuery()
        )
        let completed = try #require(store.transactions.cachedTransactions(
            budgetID: "status-budget", scope: .account("checking"), query: TransactionFeedQuery()
        ))
        #expect(completed.nextOffset > committedPage.nextOffset)
        #expect(completed.reachedEnd)
    }

    @Test func supersededBulkRefreshRetriesAndPublishesEveryFilter() async throws {
        let database = try await TransactionStatusFilterTestSupport.database()
        let fixtureURL = await database.databaseURL
        let gate = TransactionFeedReadGate()
        let store = LocalFirstActualStore()
        store.seams.transactionFeedPageReadHook = { key, query, limit, offset in
            await gate.pauseIfRequested(key: key, query: query, limit: limit, offset: offset)
        }
        store.installTestSession(database: database, budgetID: "status-budget")
        try await store.accounts.refreshAccountsWithBalances(budgetID: "status-budget")
        try await store.transactions.refreshTransactions(budgetID: "status-budget", scope: .account("checking"), query: TransactionFeedQuery())
        try await store.transactions.refreshTransactions(
            budgetID: "status-budget", scope: .account("checking"), query: TransactionFeedQuery(status: .cleared)
        )
        let initialCleared = try #require(store.transactions.cachedTransactions(
            budgetID: "status-budget", scope: .account("checking"), query: TransactionFeedQuery(status: .cleared)
        ))

        gate.holdNextRead { key, query, _, offset in
            key == .account(budgetID: "status-budget", accountID: "checking", statusFilter: .cleared)
                && query == nil && offset == 0
        }
        let bulkRefresh = Task {
            try await store.transactions.refreshCaches([.transactionFeeds], after: .none, database: database, budgetID: "status-budget")
        }
        await gate.waitUntilSuspended()

        let fixtureQueue = try DatabaseQueue(path: fixtureURL.path)
        try await fixtureQueue.write { db in
            try db.execute(sql: "UPDATE transactions SET reconciled = 1 WHERE id = 'status-cleared'")
        }
        try await store.transactions.refreshTransactions(budgetID: "status-budget", scope: .account("checking"), query: TransactionFeedQuery())
        let refreshedAll = try #require(store.transactions.cachedTransactions(
            budgetID: "status-budget", scope: .account("checking"), query: TransactionFeedQuery()
        ))
        #expect(refreshedAll.transactions.first { $0.id == "status-cleared" }?.reconciled == true)

        gate.release()
        try await bulkRefresh.value
        let refreshedCleared = try #require(store.transactions.cachedTransactions(
            budgetID: "status-budget", scope: .account("checking"), query: TransactionFeedQuery(status: .cleared)
        ))
        #expect(refreshedCleared != initialCleared)
        #expect(!refreshedCleared.transactions.contains { $0.id == "status-cleared" })
        #expect(store.transactions.cachedTransactions(budgetID: "status-budget", scope: .account("checking"), query: TransactionFeedQuery()) == refreshedAll)
    }

    @Test func searchResultFromClosedBudgetIsRejectedAfterReadCompletes() async throws {
        let database = try await TransactionStatusFilterTestSupport.database()
        let gate = TransactionFeedReadGate()
        let store = LocalFirstActualStore()
        store.seams.transactionFeedPageReadHook = { key, query, limit, offset in
            await gate.pauseIfRequested(key: key, query: query, limit: limit, offset: offset)
        }
        store.installTestSession(database: database, budgetID: "status-budget")
        try await store.accounts.refreshAccountsWithBalances(budgetID: "status-budget")

        gate.holdNextRead { key, query, _, _ in
            key == .spending(
                budgetID: "status-budget",
                query: TransactionFeedQuery(text: "status-search-needle")
            ) && query == "status-search-needle"
        }
        let search = Task {
            try await store.transactions.transactionPage(
                budgetID: "status-budget",
                scope: .spending,
                query: TransactionFeedQuery(text: "status-search-needle"),
                limit: 50,
                offset: 0
            )
        }
        await gate.waitUntilSuspended()
        store.closeOpenBudget()
        store.installTestSession(database: database, budgetID: "status-budget")
        gate.release()

        await #expect(throws: CancellationError.self) { _ = try await search.value }
    }
}
