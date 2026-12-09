import Foundation
import Testing
@testable import Actualist

/// Replays the BudgetAmountText oracle contract through the production month header. The compared fields
/// are documented in `BudgetAmountTextOracleReplaySupport.swift` and
/// `scripts/budget-amount-text-parity/README.md`.
@MainActor
struct BudgetAmountTextOracleReplayTests {
    /// Read by the `@Test(arguments:)` macro outside the suite's main-actor isolation.
    nonisolated private static let replayedCaseIDs = [
        "envelope-positive", "envelope-zero", "envelope-negative", "envelope-one-cent", "envelope-minus-one-cent",
        "envelope-large", "envelope-large-negative", "envelope-past-month", "envelope-hide-fraction-positive",
        "envelope-hide-fraction-rounds-up", "envelope-hide-fraction-small-negative",
        "envelope-hide-fraction-small-positive", "envelope-hide-fraction-half",
        "envelope-hide-fraction-negative-half", "envelope-dot-comma",
        "envelope-space-comma", "envelope-apostrophe-dot", "envelope-indian-grouping",
        "envelope-yen", "envelope-yen-rounds-to-zero",
        "tracking-projected-positive", "tracking-projected-negative", "tracking-projected-zero",
        "tracking-future-projected", "tracking-saved-positive", "tracking-overspent", "tracking-saved-zero",
        "tracking-saved-one-cent", "tracking-overspent-one-cent", "tracking-overspent-hide-fraction-small",
        "tracking-saved-hide-fraction-small", "tracking-projected-hide-fraction",
    ]

    private static func cases() throws -> OracleFixtureCases {
        try OracleFixtureCases(
            domain: BudgetAmountTextOracleReplay.domain, fileName: BudgetAmountTextOracleReplay.fileName, outputKey: "label"
        )
    }

    @Test(arguments: replayedCaseIDs)
    func replaysBudgetAmountTextCase(caseID: String) throws {
        let entry = try Self.cases().entry(caseID)
        var comparison = OracleComparison()
        comparison.compare(
            expected: try BudgetAmountTextOracleReplay.expected(entry),
            actual: try BudgetAmountTextOracleReplay.replay(entry: entry)
        )
        var pool = OracleMismatchPool(caseID: caseID, mismatches: comparison.mismatches)
        let overbudgeted = pool.take(Self.overbudgetedCases, [#"^label$"#])
        #expect(pool.remaining.isEmpty, Comment(rawValue: OracleComparison.report(caseID, pool.remaining)))
        if let overbudgeted {
            withKnownIssue("OP-261: a negative To Budget keeps the label To Budget, where Actual's header says Overbudgeted") {
                #expect(overbudgeted.isEmpty, Comment(rawValue: OracleComparison.report(caseID, overbudgeted)))
            }
        }
    }

    private static let overbudgetedCases: Set<String> = [
        "envelope-negative", "envelope-minus-one-cent", "envelope-large-negative", "envelope-hide-fraction-small-negative",
        "envelope-hide-fraction-negative-half", "envelope-yen-rounds-to-zero",
    ]

    @Test
    func manifestPartitionsEveryContractCase() throws {
        let manifest = try OracleManifest(
            domain: BudgetAmountTextOracleReplay.domain,
            manifestName: "budget-amount-text-manifest.json",
            fileName: BudgetAmountTextOracleReplay.fileName
        )
        let problems = manifest.partitionProblems(fixtureIDs: try Self.cases().ids, replayed: Self.replayedCaseIDs)
        #expect(problems.isEmpty, Comment(rawValue: problems.joined(separator: "\n")))
    }
}
