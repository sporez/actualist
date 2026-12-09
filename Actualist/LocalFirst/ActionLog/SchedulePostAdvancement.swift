import Foundation

/// The schedule cells changed by an early post, with the rule and date
/// revision needed to avoid overwriting a newer schedule edit on Undo.
struct SchedulePostAdvancement: Codable, Equatable, Sendable {
    let scheduleID: String
    let ruleID: String
    let rule: ScheduleRuleRevision
    let nextDate: BudgetCellChange<ScheduleNextDateRevision>
    let completes: Bool
}
