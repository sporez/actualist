import Foundation

@MainActor
protocol ScheduleRepositoryProtocol: AnyObject {
    func cachedSchedules(budgetID: String) -> LoadedSchedules?

    /// Schedules the latest automatic posting run skipped. Read-only; replaced
    /// by each run and cleared on budget switch.
    var scheduleAutoPostRefusals: [ScheduleAutoPostRefusal] { get }

    /// The latest automatic posting run that posted something posted at least
    /// one transaction while skipping a rule. Those posts succeeded, so this is
    /// separate from the refusals. Replaced by each such run and cleared on
    /// budget switch.
    func hasAutoPostSkippedRuleNotice(budgetID: String) -> Bool

    func refreshSchedules(
        budgetID: String,
        asOf today: String
    ) async throws -> LoadedSchedules
}
