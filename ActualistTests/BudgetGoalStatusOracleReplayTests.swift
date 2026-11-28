import Foundation
import Testing
@testable import Actualist

/// Replays the budget goal status contract. The sequence cases run through the production Apply
/// Templates and budget writes and are compared on the stored goals, budgets and displayed values
/// after every step. The tone cases record Actual's balance-cell coloring; they are checked for
/// shape here and replayed against the app's tone once it derives one.
@MainActor
struct BudgetGoalStatusOracleReplayTests {
    /// Read by the `@Test(arguments:)` macro outside the suite's main-actor isolation.
    nonisolated private static let replayedSequenceIDs = [
        "refill-short",
        "refill-short-no-carry-in",
        "refill-priority-zero",
        "fixed-short-priority",
        "fixed-with-cap-short",
        "manual-edit-after-apply",
        "next-month-before-apply",
        "never-applied",
        "fill-empty-skips-budgeted",
        "remainder-only",
        "remainder-plus-template",
        "long-goal",
        "long-goal-with-funded-monthly",
        "save-by-date-funded",
        "save-by-date-short",
        "tracking-income-template",
    ]

    @Test(arguments: replayedSequenceIDs)
    func replaysSequenceCase(caseID: String) async throws {
        let entry = try BudgetGoalStatusOracleReplay.sequenceCase(caseID)
        let months = try BudgetGoalStatusOracleReplay.sheetMonths()
        let expected = try BudgetGoalStatusOracleReplay.expected(entry, months: months)
        let actual = try await BudgetGoalStatusOracleReplay.replay(entry, months: months)
        var comparison = OracleComparison()
        comparison.compare(expected: expected, actual: actual)
        let values = "\nexpected \(expected.canonical)\nactual \(actual.canonical)"
        #expect(comparison.mismatches.isEmpty, Comment(rawValue: OracleComparison.report(caseID, comparison.mismatches) + values))
    }

    /// Every sequence case is replayed, and every tone case names a known state.
    @Test func partitionsEveryFixtureCase() throws {
        let contract = try BudgetGoalStatusOracleReplay.contract()
        let sequenceIDs = try OracleJSON.objects(contract["sequenceCases"], "sequenceCases").compactMap { $0["id"] as? String }
        #expect(sequenceIDs == Self.replayedSequenceIDs)
        let states = Set((try OracleJSON.object(contract["states"], "states")).values.compactMap { $0 as? String })
        let toneCases = try OracleJSON.objects(contract["toneCases"], "toneCases")
        #expect(!toneCases.isEmpty)
        let unknown = toneCases.filter { !states.contains($0["state"] as? String ?? "") }.compactMap { $0["id"] as? String }
        #expect(unknown.isEmpty, "tone cases with an unknown state: \(unknown)")
    }
}
