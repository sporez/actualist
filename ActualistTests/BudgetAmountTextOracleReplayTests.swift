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
        "envelope-hide-fraction-small-positive", "envelope-hide-fraction-half", "envelope-dot-comma",
        "envelope-space-comma", "envelope-apostrophe-dot", "envelope-indian-grouping",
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
        let numberFormat = pool.take(Self.numberFormatCases, [#"^amountText$"#])
        let negativeZero = pool.take(Self.negativeZeroCases, [#"^amountText$"#])
        let projected = pool.take(Self.projectedLabelCases, [#"^label$"#])
        #expect(pool.remaining.isEmpty, Comment(rawValue: OracleComparison.report(caseID, pool.remaining)))
        if let overbudgeted {
            withKnownIssue("OP-261: a negative To Budget keeps the label To Budget, where Actual's header says Overbudgeted") {
                #expect(overbudgeted.isEmpty, Comment(rawValue: OracleComparison.report(caseID, overbudgeted)))
            }
        }
        if let numberFormat {
            withKnownIssue("OP-262: amounts follow the device's number format, where Actual uses the budget's number format setting") {
                #expect(numberFormat.isEmpty, Comment(rawValue: OracleComparison.report(caseID, numberFormat)))
            }
        }
        if let negativeZero {
            withKnownIssue("OP-263: a small negative amount with Hide decimal places shows -0, where Actual shows 0") {
                #expect(negativeZero.isEmpty, Comment(rawValue: OracleComparison.report(caseID, negativeZero)))
            }
        }
        if let projected {
            withKnownIssue("OP-264: the tracking headline reads Projected Savings, where Actual's reads Projected savings") {
                #expect(projected.isEmpty, Comment(rawValue: OracleComparison.report(caseID, projected)))
            }
        }
    }

    private static let overbudgetedCases: Set<String> = [
        "envelope-negative", "envelope-minus-one-cent", "envelope-large-negative", "envelope-hide-fraction-small-negative",
    ]
    private static let numberFormatCases: Set<String> = [
        "envelope-dot-comma", "envelope-space-comma", "envelope-apostrophe-dot", "envelope-indian-grouping",
    ]
    private static let negativeZeroCases: Set<String> = ["envelope-hide-fraction-small-negative", "tracking-overspent-hide-fraction-small"]
    private static let projectedLabelCases: Set<String> = [
        "tracking-projected-positive", "tracking-projected-negative", "tracking-projected-zero",
        "tracking-future-projected", "tracking-projected-hide-fraction",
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
