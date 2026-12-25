import Foundation
import Testing
@testable import Actualist

struct WatchStateBuilderTests {
    private let order = WatchStateOrder(issuer: UUID(), number: 1)

    private func snapshot(sample: Bool = false, tracking: Bool = false) -> WidgetSnapshot {
        let category = BudgetMonthCategory(
            id: "food", name: "Private food", isIncome: false, hidden: false, groupID: "group",
            budgeted: 10000, spent: -12345, balance: -2345, carryover: false
        )
        let hidden = BudgetMonthCategory(
            id: "old", name: "Private hidden", isIncome: false, hidden: true, groupID: "group",
            budgeted: 0, spent: 0, balance: 0, carryover: false
        )
        let group = BudgetMonthCategoryGroup(
            id: "group", name: "Private group", isIncome: false, hidden: false, budgeted: 10000,
            spent: -12345, balance: -2345, categories: [category, hidden]
        )
        let month = BudgetMonth(
            month: WidgetMonthID.current(), incomeAvailable: 0, lastMonthOverspent: 0, forNextMonth: 0,
            totalBudgeted: tracking ? 0 : 10000, toBudget: 23456, fromLastMonth: 0, totalIncome: 50000,
            totalSpent: -12345, totalBalance: -2345, categoryGroups: [group],
            trackingSummary: tracking ? TrackingBudgetSummary(
                budgetedIncome: 50000, budgetedExpenses: 0, receivedIncome: 50000, expenseActivity: -12345,
                plannedSavings: 50000, actualSavings: 37655
            ) : nil
        )
        let source = WidgetBudgetSource(
            month: month, currency: .usd,
            accounts: ["off", "closed", "a", "b"].map {
                AccountDisplay(account: ActualAccount(
                    id: $0, name: "Private account", offbudget: $0 == "off", closed: $0 == "closed"
                ), balance: 876543)
            },
            attention: .init(uncategorizedCount: 2, overspentCategoryIDs: ["food"]),
            recentTransactions: [ActualTransaction(
                id: "item", account: "a", date: "2026-07-02", amount: -12345, payee: "cafe",
                payeeName: nil, importedPayee: nil, category: "food", notes: nil, cleared: .bool(true)
            )],
            transactionLookup: TransactionRowLookup(payeeNames: ["cafe": "Private cafe"], categoryNames: ["food": "Private food"]),
            netWorth: nil
        )
        return WidgetFinancialSnapshotBuilder.make(
            source: source, budgetID: "budget", budgetName: "Private budget", privacyEnabled: sample
        )
    }

    private func source(last: [Int] = [14000, 1000]) -> WatchBudgetSource {
        WatchBudgetSource(
            currency: .usd, accountIDs: ["b", "a", "off"],
            spending: DailySpending(thisMonth: [10000, 2000, 345], lastMonth: last),
            entry: .init(currencyCode: "USD", defaultAccountID: "a", payees: [
                .init(id: "p", name: "Private suggestion", categoryID: nil)
            ], incomeCategories: [])
        )
    }

    @Test(arguments: [false, true])
    func monthAndComparisonUseDisplayUnits(tracking: Bool) throws {
        let state = WatchStateBuilder.make(order: order, snapshot: snapshot(tracking: tracking), source: source(), appearance: .fixed(.blueCurrent))
        let budget = try #require(state.budget)
        #expect(state.theme == .blueCurrent)
        #expect(budget.overview.headlineTitle == (tracking ? "Projected Savings" : "To Budget"))
        #expect(budget.overview.baseTitle == (tracking ? "Income" : "Budgeted"))
        #expect(budget.overview.spentFraction == (tracking ? 0.2469 : 1.2345))
        #expect(budget.categoryGroups.flatMap(\.categories).map(\.id) == ["food"])
        #expect(budget.categoryGroups.first?.categories.first?.spentFraction == 1.2345)
        #expect(budget.accounts.map(\.id) == ["b", "a", "off"])
        #expect(budget.transactions.first?.categoryName == "Private food")
        #expect(budget.spending?.thisMonth == [100, 120, 123.45])
        #expect(budget.spending?.today.text == BudgetCurrency.usd.formatted(345))
        #expect(budget.spending?.difference?.text == BudgetCurrency.usd.formatted(2655))
        #expect(budget.spending?.isBelowLastMonth == true)
    }

    @Test func sampleReplacesAmountsNamesAndRatiosAndScalesTheEntireTrend() throws {
        var masked = snapshot(sample: true)
        masked.updatedAt = Date(timeIntervalSince1970: 0)
        let state = WatchStateBuilder.make(
            order: order, snapshot: masked, source: source(), appearance: .fixed(.coastalSageLight), now: Date(timeIntervalSince1970: 0)
        )
        #expect(state.theme == SystemThemePair.seeded(from: .coastalSageLight).dark)
        let budget = try #require(state.budget)
        #expect(budget.entry == nil)
        let trend = try #require(budget.spending)
        let spent = try #require(masked.overview?.spent.minorUnits)
        #expect(trend.total == budget.overview.spent)
        #expect(trend.thisMonth.last == BudgetCurrency.usd.displayUnits(fromMinorUnits: spent))
        let encoded = String(decoding: try JSONEncoder().encode(state), as: UTF8.self)
        for secret in ["Private", "123.45", "1.2345", "8,765.43", "234.56"] {
            #expect(!encoded.contains(secret))
        }
        let other = WatchStateBuilder.make(order: order, snapshot: masked, source: source(last: [0, 0]), appearance: .fixed(.actualPurple))
        #expect(other.budget?.spending == trend)
    }

    @Test func largeBudgetFitsTheConnectivityLimit() throws {
        var widget = snapshot()
        let category = try #require(widget.categories.first)
        widget.categories = (0..<300).map { index in
            var row = category
            row.id = UUID().uuidString
            row.displayName = "A long category name for a household expense \(UUID().uuidString)"
            row.groupID = "group-\(index / 10)"
            return row
        }
        widget.accounts = (0..<60).map { index in
            WidgetAccountSnapshot(
                id: UUID().uuidString, name: "A long name for a bank account \(UUID().uuidString)",
                group: "On budget", isClosed: false, balance: .placeholder(1234 + index)
            )
        }
        let state = WatchStateBuilder.make(
            order: order, snapshot: widget, source: source(last: [0, 0]),
            appearance: .matchingSystem(.init(light: .actualPurpleLight, dark: .emberAmber))
        )
        #expect(state.theme == .emberAmber)
        #expect(state.budget?.spending?.difference == nil)
        #expect(state.budget?.categoryGroups.flatMap(\.categories).count == 300)
        #expect(state.budget?.accounts.count == 60)
        let dictionary = try WatchMessage.state(state).dictionary()
        let data = try PropertyListSerialization.data(fromPropertyList: dictionary, format: .binary, options: 0)
        #expect(data.count < 65_536)
    }
}
