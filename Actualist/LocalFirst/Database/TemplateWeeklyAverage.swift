import Foundation

/// Actual's weekly-average window (loot-core budget/weekly-average.ts) for one
/// budget month: complete 7-day weeks before the month starts, or before today
/// when the month has not started, so today is never averaged.
struct TemplateWeeklyAverage {
    /// The last day of every window, inclusive.
    let lastDayID: String
    /// On-budget category totals by day, through `lastDayID`.
    var spentByDay: [String: [String: Int]] = [:]

    init(monthValue: Int, today: String) throws {
        let monthStart = "\(YearMonth.id(packed: try BudgetTemplateCalendar.validatedMonth(monthValue)))-01"
        guard let lastDayID = ActualDateOnly.shiftedDayID(min(monthStart, today), byDays: -1) else {
            throw LocalFirstError.unsupportedTemplate("weeklyAverage")
        }
        self.lastDayID = lastDayID
    }

    /// The category's signed weekly mean for each window length its templates
    /// ask for. It is not rounded: the engine multiplies it first.
    func means(categoryID: String, entries: [BudgetTemplateEntry]) throws -> [Int: Double] {
        let requestedWeeks = Set(entries.compactMap { $0.type == "weeklyAverage" ? $0.numWeeks : nil })
        guard !requestedWeeks.isEmpty else { return [:] }
        let activity = spentByDay.compactMapValues { $0[categoryID] }
        var result: [Int: Double] = [:]
        for numWeeks in requestedWeeks {
            result[numWeeks] = try mean(numWeeks: numWeeks, activity: activity)
        }
        return result
    }

    /// Whole weeks ending before the category's first transaction are left out.
    private func mean(numWeeks: Int, activity: [String: Int]) throws -> Double {
        guard let firstDayID = activity.keys.min(),
              let age = ActualDateOnly.dayDistance(from: firstDayID, to: lastDayID),
              age >= 0 else {
            return 0
        }
        let weeks = min(numWeeks, age / 7 + 1)
        guard let startDayID = ActualDateOnly.shiftedDayID(lastDayID, byDays: 1 - weeks * 7) else {
            throw LocalFirstError.unsupportedTemplate("weeklyAverage")
        }
        var total = 0
        for (dayID, amount) in activity where dayID >= startDayID {
            total = try BudgetTemplateEngine.checkedAdd(total, amount)
        }
        return Double(total) / Double(weeks)
    }
}
