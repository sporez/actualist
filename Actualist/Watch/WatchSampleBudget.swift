import Foundation

/// Made-up numbers for the complication gallery, previews and tests.
extension WatchBudgetState {
    static func sample(now: Date = Date()) -> WatchBudgetState {
        WatchBudgetState(
            order: WatchStateOrder(issuer: UUID(), number: 1), sentAt: now, theme: .actualPurple, budget: .sample(now: now)
        )
    }
}

extension WatchBudget {
    static func sample(now: Date = Date()) -> WatchBudget {
        let calendar = WidgetMonthID.gregorianCalendar()
        func day(_ daysAgo: Int) -> String {
            let date = calendar.date(byAdding: .day, value: -daysAgo, to: now) ?? now
            return date.formatted(Date.ISO8601FormatStyle(timeZone: calendar.timeZone).year().month().day())
        }
        func amount(_ value: Int, sign: Bool = false, tone: AmountTone? = nil) -> WatchAmount {
            let currency = BudgetCurrency.usd
            return WatchAmount(
                text: sign ? currency.signedFormatted(value) : currency.formatted(value),
                compact: currency.compactFormatted(value), tone: tone ?? AmountTone(signOf: value)
            )
        }
        func category(_ id: String, _ name: String, spent: Int, available: Int, tone: AmountTone? = nil) -> WatchCategory {
            let total = spent + available
            return WatchCategory(
                id: id, name: name,
                available: amount(available, tone: tone),
                spent: amount(spent), total: amount(total),
                spentFraction: total > 0 ? Double(spent) / Double(total) : nil
            )
        }
        let elapsed = calendar.component(.day, from: now)
        let steps: [Double] = [1450, 42, 18, 96, 0, 31, 64, 12, 0, 118, 27, 55, 9, 73, 210, 14, 38, 0, 66, 41, 22, 88, 0, 35, 47, 19, 102, 28, 0, 61, 44]
        func running(_ days: Int, scale: Double) -> [Double] {
            steps.prefix(days).reduce(into: [Double]()) { $0.append(($0.last ?? 0) + $1 * scale) }
        }
        // Today's total is the month's spending, whatever day the sample is shown on.
        let spent = 2_431.20
        let scale = spent / steps.prefix(elapsed).reduce(0, +)
        let current = running(elapsed, scale: scale)
        return WatchBudget(
            id: "sample", name: "Household", month: WidgetMonthID.current(now: now), usesSampleValues: false,
            overview: WatchOverview(
                headlineTitle: "To Budget", headline: amount(65_560), spent: amount(243_120),
                budgeted: amount(420_000), income: amount(585_000), spentFraction: 0.58,
                baseTitle: "Budgeted", base: amount(420_000), overspentCount: 1, uncategorizedCount: 2
            ),
            spending: WatchSpendingTrend(
                thisMonth: current, lastMonth: running(30, scale: scale * 1.08),
                total: amount(243_120),
                today: amount(4_210), difference: amount(19_450), isBelowLastMonth: true
            ),
            categoryGroups: [
                WatchCategoryGroup(id: "everyday", name: "Everyday", categories: [
                    category("groceries", "Groceries", spent: 41_260, available: 18_740),
                    category("dining", "Dining Out", spent: 23_810, available: -3_810),
                    category("fuel", "Fuel", spent: 9_420, available: 5_580, tone: .caution)
                ]),
                WatchCategoryGroup(id: "bills", name: "Bills", categories: [
                    category("rent", "Rent", spent: 145_000, available: 0),
                    category("utilities", "Utilities", spent: 12_340, available: 7_660)
                ])
            ],
            accounts: [
                WatchAccount(id: "checking", name: "Checking", isOffBudget: false, balance: amount(428_915)),
                WatchAccount(id: "savings", name: "Savings", isOffBudget: false, balance: amount(1_250_000)),
                WatchAccount(id: "card", name: "Credit Card", isOffBudget: false, balance: amount(-84_230)),
                WatchAccount(id: "fund", name: "Index Fund", isOffBudget: true, balance: amount(3_872_050))
            ],
            netWorth: WatchNetWorth(
                balance: amount(5_466_735), change: amount(312_400, sign: true), period: "6 months",
                points: [51_543, 51_980, 51_720, 52_890, 53_410, 54_667]
            ),
            transactions: [
                WatchTransaction(id: "1", payee: "Corner Market", day: day(0), amount: amount(-4_210), accountName: "Checking", categoryName: "Groceries"),
                WatchTransaction(id: "2", payee: "Blue Door Cafe", day: day(1), amount: amount(-1_275), accountName: "Credit Card", categoryName: "Dining Out"),
                WatchTransaction(id: "3", payee: "Payroll", day: day(3), amount: amount(292_500), accountName: "Checking", categoryName: "Income"),
                WatchTransaction(id: "4", payee: "City Power", day: day(4), amount: amount(-8_640), accountName: "Checking", categoryName: nil)
            ],
            entry: WatchEntryOptions(
                currencyCode: "USD", defaultAccountID: "checking",
                payees: [
                    .init(id: "market", name: "Corner Market", categoryID: "groceries"),
                    .init(id: "cafe", name: "Blue Door Cafe", categoryID: "dining"),
                    .init(id: "gas", name: "Gas Station", categoryID: "fuel"),
                    .init(id: "books", name: "Bookstore", categoryID: nil)
                ],
                incomeCategories: [.init(id: "income", name: "Income")]
            )
        )
    }
}
