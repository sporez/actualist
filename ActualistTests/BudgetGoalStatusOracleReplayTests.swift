import Foundation
import Testing
@testable import Actualist

/// Replays the budget goal status contract. The sequence cases run through the production Apply
/// Templates and budget writes and are compared on the stored goals, budgets, displayed values and
/// states after every step. The tone cases compare `BudgetGoalFundingStatus` with Actual's
/// balance-cell coloring.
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

    nonisolated private static let toneValueNames = [
        "negative-no-goal", "zero-no-goal", "positive-no-goal", "negative-with-goal", "template-met",
        "template-short-positive", "template-over", "zero-balance-met", "zero-balance-short", "goal-zero",
        "goal-negative", "carry-in-covers-but-budget-short", "long-goal-short", "long-goal-met", "long-goal-over",
        "long-goal-overspent", "long-goal-zero-is-template", "long-goal-zero-short", "sub-unit-short",
        "half-unit-budget", "minus-forty-cents", "minus-half-unit", "plus-forty-cents", "minus-half-unit-with-goal",
        "hundreds-of-minor-units", "thousands-equal-after-rounding", "large-short", "income-met",
        "income-nothing-received", "income-long-goal-short",
    ]
    nonisolated private static let toneSettings = [
        "flag-on", "flag-on-hide-fraction", "flag-off", "flag-off-hide-fraction", "dot-comma-hide-fraction",
        "flag-on-yen",
    ]
    /// Every value under every setting, then each value on a tracking row, as `cases.mjs` orders them.
    nonisolated private static let toneCaseIDs =
        toneValueNames.flatMap { name in toneSettings.map { "tone-\(name)-\($0)" } }
        + toneValueNames.map { "tone-\($0)-tracking" }

    /// Actualist ignores Actual's goal templates flag (D2 in the plan), so a flag-off case is held to
    /// its flag-on twin. Where the flag changes Actual's color, the flag-off color is the registered
    /// intended difference.
    @Test(arguments: toneCaseIDs)
    func replaysToneCase(caseID: String) throws {
        let cases = try BudgetGoalStatusOracleReplay.toneCases()
        let entry = try #require(cases.first { $0["id"] as? String == caseID })
        let actual = BudgetGoalStatusOracleReplay.state(ofToneCase: entry)
        let oracle = try OracleJSON.string(entry, "state")
        guard entry["flag"] as? Bool == false else {
            #expect(actual == oracle, "\(caseID): Actual \(oracle), Actualist \(actual)")
            return
        }
        let twinID = caseID.replacingOccurrences(of: "-flag-off", with: "-flag-on")
        let twin = try #require(cases.first { $0["id"] as? String == twinID })
        let twinState = try OracleJSON.string(twin, "state")
        #expect(actual == twinState, "\(caseID): Actual with the flag on \(twinState), Actualist \(actual)")
        if twinState != oracle {
            withKnownIssue("OP-129: a stored goal colors the row with Actual's goal templates flag off") {
                #expect(actual == oracle, "\(caseID): Actual \(oracle), Actualist \(actual)")
            }
        }
    }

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
        #expect(toneCases.compactMap { $0["id"] as? String } == Self.toneCaseIDs)
        let unknown = toneCases.filter { !states.contains($0["state"] as? String ?? "") }.compactMap { $0["id"] as? String }
        #expect(unknown.isEmpty, "tone cases with an unknown state: \(unknown)")
    }
}
