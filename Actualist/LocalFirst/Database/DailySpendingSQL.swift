import Foundation
import GRDB

struct DailySpending: Sendable {
    let thisMonth: [Int]
    let lastMonth: [Int]
}

enum DailySpendingSQL {
    static func fetch(
        now: Date, groups: [BudgetMonthCategoryGroup], in database: isolated BudgetDatabase, db: Database
    ) throws -> DailySpending {
        let table = try database.budgetTable(db: db)
        let ids = BudgetFinancialCalculation.expenseGroups(groups, table: table).flatMap {
            BudgetFinancialCalculation.includedCategories($0.categories, table: table).map(\.id)
        }
        let today = ActualDateOnly.today(now: now)
        let month = WidgetMonthID.current(now: now)
        let first = month + "-01"
        let previous = YearMonth.shiftedID(month, by: -1) + "-01"
        let days = try BudgetCategoryValueSQL.categorySpendingByPeriod(
            .day(from: previous, through: today, categoryIDs: ids), in: database, db: db
        )
        func series(start: String, count: Int) throws -> [Int] {
            try (0..<count).map { offset in
                guard let day = ActualDateOnly.shiftedDayID(start, byDays: offset), let values = days[day] else { return 0 }
                let activity = try BudgetFinancialCalculation.sum(Array(values.values), table: table)
                guard activity != Int.min else { throw LocalFirstError.numericValueOutOfRange }
                return -activity
            }
        }
        return try DailySpending(
            thisMonth: series(start: first, count: (ActualDateOnly.dayDistance(from: first, to: today) ?? 0) + 1),
            lastMonth: series(start: previous, count: ActualDateOnly.dayDistance(from: previous, to: first) ?? 0)
        )
    }
}
