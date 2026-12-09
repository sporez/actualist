import Foundation

extension BudgetTemplateEngine {
    /// One priority level's schedule templates, budgeted together by Actual's
    /// forecast.
    func computeScheduleAmount(
        _ entries: [BudgetTemplateEntry],
        monthValue: Int,
        category: Category,
        alreadyBudgeted: Int
    ) throws -> TemplateScheduleForecast.Budget {
        guard let forecast = category.scheduleForecast else {
            throw entries.first?.missingScheduleError ?? .unsupportedTemplate("schedule")
        }
        return try forecast.budget(
            for: entries,
            monthValue: monthValue,
            balance: try Self.checkedAdd(category.fromLastMonth, alreadyBudgeted),
            isIncome: category.isIncome
        )
    }
}
