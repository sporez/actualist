import SwiftUI

/// Drawing rules the watch app and its complications share.
extension ActualistThemePalette {
    func fill(_ tone: AmountTone) -> Color {
        switch tone {
        case .positive: positive
        case .zero: neutral
        case .negative: danger
        case .caution: warning
        }
    }

    func foreground(on tone: AmountTone) -> Color {
        switch tone {
        case .positive: positiveForeground
        case .zero: neutralForeground
        case .negative: dangerForeground
        case .caution: warningForeground
        }
    }
}

enum WatchMonthPace {
    /// How far through `month` the day of `now` is, counting that day as elapsed. Nil when
    /// the numbers belong to another month, whose days are not running.
    static func elapsedFraction(of month: String, now: Date = Date()) -> Double? {
        let calendar = WidgetMonthID.gregorianCalendar()
        guard month == WidgetMonthID.current(now: now, calendar: calendar),
              let days = calendar.range(of: .day, in: .month, for: now)?.count else { return nil }
        return Double(calendar.component(.day, from: now)) / Double(days)
    }
}
