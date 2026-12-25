import Foundation

enum RelativeDayText {
    /// Today, Yesterday, or a short date for a `yyyy-MM-dd` day. Stored text that is not a
    /// date is shown as is.
    static func text(dayID: String, now: Date, calendar: Calendar) -> String {
        let parts = dayID.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3,
              let day = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else {
            return dayID
        }
        if calendar.isDate(day, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(day, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        var style = Date.FormatStyle.dateTime.month(.abbreviated).day()
        style.timeZone = calendar.timeZone
        style.locale = calendar.locale ?? .autoupdatingCurrent
        return day.formatted(style)
    }
}
