import Foundation
import Testing
@testable import Actualist

extension LocalFirstActualStoreTests {
    private static let balanceAccount = ActualAccount(
        id: "checking", name: "Checking", offbudget: false, closed: false
    )
    private static let balanceKey = "show-balances-checking"

    private func pendingCells(_ bundle: OpenedWritableStoreBundle) async throws -> [String] {
        try await bundle.store.database?.pendingLocalSyncMessages().map {
            "\($0.message.dataset)|\($0.message.row)|\($0.message.column)|\($0.message.serializedValue)"
        } ?? []
    }

    @Test func runningBalanceWriteQueuesOnlyTheValueCellAndShowsBalances() async throws {
        let bundle = try await makeOpenedWritableStoreBundle(
            additionalFixtureSQL: """
                CREATE TABLE preferences (id TEXT PRIMARY KEY, value TEXT);
                INSERT INTO transactions (id, acct, date, amount, category, tombstone, is_parent)
                VALUES ('prior', 'checking', 20260701, -200, 'groceries', 0, 0);
                """
        )
        let store = bundle.store
        let model = AccountTransactionsViewModel(scope: .account(Self.balanceAccount))
        await model.loadLocal(budgetID: "group-1", repository: store.transactions)
        func rows() -> [AccountTransactionRowPresentation] {
            model.displayState(
                budgetID: "group-1", repository: store.transactions,
                pendingNewTransactionIDs: [], privacyModeEnabled: false
            ).groups.flatMap(\.rows)
        }
        #expect(rows().allSatisfy { $0.runningBalanceText == nil })

        try await store.transactions.setShowsRunningBalance(budgetID: "group-1", accountID: "checking", enabled: true)

        #expect(try await pendingCells(bundle) == ["preferences|\(Self.balanceKey)|value|S:true"])
        let shown = rows()
        #expect(!shown.isEmpty)
        #expect(shown.allSatisfy { $0.runningBalanceText != nil })
        #expect(try await ActionLogStorageSQL.recentBudgetActions(in: try #require(bundle.store.database)).isEmpty == true)

        try await store.transactions.setShowsRunningBalance(budgetID: "group-1", accountID: "checking", enabled: false)

        #expect(rows().allSatisfy { $0.runningBalanceText == nil })
        #expect(try await pendingCells(bundle).suffix(1) == ["preferences|\(Self.balanceKey)|value|S:false"])

        try await store.transactions.setShowsRunningBalance(budgetID: "group-1", accountID: "checking", enabled: true)
        let draft = TransactionDraft(
            accountID: "checking", date: try makeDate(year: 2026, month: 7, day: 3),
            amountMinorUnits: -500, payeeID: nil, payeeName: "", categoryID: "groceries",
            notes: nil, cleared: false, isTransfer: false
        )
        _ = try await store.transactions.updateTransactionAndRefresh(
            "txn", with: draft, budgetID: "group-1", originalAccountID: "checking", originalMonth: "2026-07"
        ) {}
        let page = try #require(store.transactions.cachedTransactions(
            budgetID: "group-1", scope: .account("checking"), query: .all
        ))
        #expect(page.balance == -700)
        #expect(rows().map(\.runningBalanceText) == [BudgetCurrency.usd.formatted(-700), BudgetCurrency.usd.formatted(-200)])
    }

    @Test func runningBalanceWriteOfTheCurrentValueWritesAndReloadsNothing() async throws {
        let bundle = try await makeOpenedWritableStoreBundle(additionalFixtureSQL: """
            CREATE TABLE preferences (id TEXT PRIMARY KEY, value TEXT);
            INSERT INTO preferences VALUES ('\(Self.balanceKey)', 'true');
            """)
        let store = bundle.store
        try await store.transactions.refreshTransactions(
            budgetID: "group-1", scope: .account("checking"), query: TransactionFeedQuery()
        )
        let before = store.transactions.cachedTransactions(
            budgetID: "group-1", scope: .account("checking"), query: TransactionFeedQuery()
        )
        #expect(before?.runningBalanceSetting == true)

        try await store.transactions.setShowsRunningBalance(budgetID: "group-1", accountID: "checking", enabled: true)

        #expect(try await pendingCells(bundle).isEmpty)
        #expect(store.transactions.cachedTransactions(
            budgetID: "group-1", scope: .account("checking"), query: TransactionFeedQuery()
        ) == before)
    }

    @Test func newPreferenceRowWithTombstoneColumnQueuesTheTombstoneCellToo() async throws {
        let bundle = try await makeOpenedWritableStoreBundle(additionalFixtureSQL: """
            CREATE TABLE preferences (id TEXT PRIMARY KEY, value TEXT, tombstone INTEGER);
            """)

        try await bundle.store.transactions.setShowsRunningBalance(budgetID: "group-1", accountID: "checking", enabled: true)

        #expect(Set(try await pendingCells(bundle)) == [
            "preferences|\(Self.balanceKey)|value|S:true",
            "preferences|\(Self.balanceKey)|tombstone|N:0",
        ])
    }

    @Test func columnLayoutFromDesktopShowsBalancesWithoutShowBalancesPreference() async throws {
        let layout = #"[{"id":"date","hidden":false},{"id":"balance","hidden":false}]"#
        let bundle = try await makeOpenedWritableStoreBundle(additionalFixtureSQL: """
            CREATE TABLE preferences (id TEXT PRIMARY KEY, value TEXT);
            INSERT INTO preferences VALUES ('transaction-table-columns-checking', '\(layout)');
            """)
        let store = bundle.store
        try await store.transactions.refreshTransactions(
            budgetID: "group-1", scope: .account("checking"), query: TransactionFeedQuery()
        )
        #expect(store.transactions.cachedTransactions(
            budgetID: "group-1", scope: .account("checking"), query: TransactionFeedQuery()
        )?.runningBalanceSetting == true)

        try await store.transactions.setShowsRunningBalance(budgetID: "group-1", accountID: "checking", enabled: false)

        let cells = try await pendingCells(bundle)
        #expect(cells.contains("preferences|\(Self.balanceKey)|value|S:false"))
        let layoutCell = try #require(cells.first { $0.hasPrefix("preferences|transaction-table-columns-checking|value|S:") })
        let written = String(layoutCell.dropFirst("preferences|transaction-table-columns-checking|value|S:".count))
        #expect(RunningBalancePreference.parseColumns(written).first { $0.id == "balance" }?.hidden == true)
        #expect(store.transactions.cachedTransactions(
            budgetID: "group-1", scope: .account("checking"), query: TransactionFeedQuery()
        )?.runningBalanceSetting == false)
    }

    @Test func budgetWideLayoutIsCopiedIntoTheAccountAndLeftUnchanged() async throws {
        let bundle = try await makeOpenedWritableStoreBundle(additionalFixtureSQL: """
            CREATE TABLE preferences (id TEXT PRIMARY KEY, value TEXT);
            INSERT INTO preferences VALUES ('transaction-table-columns', '[{"id":"date","hidden":false}]');
            """)
        try await bundle.store.transactions.refreshTransactions(
            budgetID: "group-1", scope: .account("checking"), query: TransactionFeedQuery()
        )
        #expect(bundle.store.transactions.cachedTransactions(
            budgetID: "group-1", scope: .account("checking"), query: TransactionFeedQuery()
        )?.runningBalanceSetting == false)

        try await bundle.store.transactions.setShowsRunningBalance(budgetID: "group-1", accountID: "checking", enabled: true)

        let cells = try await pendingCells(bundle)
        #expect(cells.count == 2)
        #expect(cells.contains("preferences|\(Self.balanceKey)|value|S:true"))
        #expect(cells.contains { $0.hasPrefix("preferences|transaction-table-columns-checking|value|S:") })
        #expect(!cells.contains { $0.hasPrefix("preferences|transaction-table-columns|") })
        #expect(bundle.store.transactions.cachedTransactions(
            budgetID: "group-1", scope: .account("checking"), query: TransactionFeedQuery()
        )?.runningBalanceSetting == true)
    }

    @Test func runningBalanceWriteWithoutPreferencesTableThrowsAndQueuesNothing() async throws {
        let bundle = try await makeOpenedWritableStoreBundle()

        await #expect(throws: LocalFirstError.self) {
            try await bundle.store.transactions.setShowsRunningBalance(
                budgetID: "group-1", accountID: "checking", enabled: true
            )
        }
        #expect(try await pendingCells(bundle).isEmpty)
    }
}
