import Foundation
import GRDB
import Testing
@testable import Actualist

extension LocalFirstActualStoreTests {
    @Test func uncachedWidgetMonthReadDoesNotReplaceBudgetScreenCache() async throws {
        let database = try await TestDatabaseFixtures.openedDatabase(at: makeSQLiteFixture())
        let store = makeStore()
        store.openedBudgetID = "group-1"
        store.database = database
        let loaded = try await store.budgetMonth(
            budgetID: "group-1",
            selectedMonth: "2026-07"
        )

        let widgetSource = try await store.readBudgetMonth(
            budgetID: "group-1",
            month: "2026-08"
        )

        #expect(widgetSource.month.month == "2026-08")
        #expect(widgetSource.currency == loaded.currency)
        #expect(store.cachedBudgetMonth(budgetID: "group-1") == loaded)
    }

    @Test func widgetFleetUsesLocalFinancialReadsWithoutReplacingScreenCaches() async throws {
        let database = try await TestDatabaseFixtures.openedDatabase(at: makeSQLiteFixture())
        let store = makeStore()
        store.openedBudgetID = "group-1"
        store.database = database
        let loaded = try await store.budgetMonth(budgetID: "group-1", selectedMonth: "2026-07")
        let now = try #require(ReportCalendar.date(fromDayID: "2026-08-15", calendar: ReportCalendar.gregorianLocal))
        let source = try await store.widgetSource.fetchWidgetSource(budgetID: "group-1", now: now)
        let accounts = try await AccountSQL.fetchAccountDisplays(in: database)
        let transactions = try await TransactionReadSQL.fetchTransactionPage(limit: 16, splits: .grouped, in: database).transactions
        let reports = try await ReportDashboardSQL.fetchReportsDashboard(range: .dashboard(through: now), in: database)
        #expect(source.accounts == accounts)
        #expect(source.recentTransactions == transactions)
        #expect(source.netWorth == reports.netWorth)
        #expect(source.month.month == "2026-08")
        #expect(source.attention != nil)
        #expect(store.cachedBudgetMonth(budgetID: "group-1") == loaded)
        #expect(store.reports.cachedReportsDashboard(budgetID: "group-1", range: .dashboard(through: now)) == nil)
        #expect(store.transactions.cachedTransactions(budgetID: "group-1",scope: .spending,query: TransactionFeedQuery()) == nil)
    }

}
