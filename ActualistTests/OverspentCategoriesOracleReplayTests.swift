import Foundation
import Testing
@testable import Actualist

/// Replays the overspent categories contract (Actual's `useOverspentCategories`) through every
/// Actualist producer of an overspent list or count.
@MainActor
struct OverspentCategoriesOracleReplayTests {
    /// Read by the `@Test(arguments:)` macro outside the suite's main-actor isolation.
    nonisolated private static let replayedCaseIDs = [
        "balance-negative-envelope", "balance-negative-tracking", "balance-zero-envelope", "balance-zero-tracking",
        "balance-positive-envelope", "balance-positive-tracking", "balance-one-cent-over-envelope",
        "balance-one-cent-over-tracking", "balance-one-cent-left-envelope", "balance-one-cent-left-tracking",
        "balance-large-envelope", "balance-large-tracking", "no-activity-envelope", "no-activity-tracking",
        "negative-budgeted-amount-envelope", "negative-budgeted-amount-tracking", "carryover-on-negative-envelope",
        "carryover-on-negative-tracking", "carryover-off-negative-envelope", "carryover-off-negative-tracking",
        "carryover-on-positive-envelope", "carryover-on-positive-tracking", "carryover-on-zero-envelope",
        "carryover-on-zero-tracking", "carryover-mixed-envelope", "carryover-mixed-tracking",
        "carryover-previous-month-only-envelope", "carryover-previous-month-only-tracking",
        "carryover-this-month-only-envelope", "carryover-this-month-only-tracking", "hidden-category-envelope",
        "hidden-category-tracking", "hidden-group-envelope", "hidden-group-tracking",
        "hidden-category-in-hidden-group-envelope", "hidden-category-in-hidden-group-tracking",
        "hidden-and-visible-mix-envelope", "hidden-and-visible-mix-tracking", "hidden-with-carryover-envelope",
        "hidden-with-carryover-tracking", "income-spending-envelope", "income-spending-tracking",
        "income-hidden-group-envelope", "income-hidden-group-tracking", "income-negative-budgeted-envelope",
        "income-negative-budgeted-tracking", "income-received-under-budget-envelope",
        "income-received-under-budget-tracking", "several-with-total-envelope", "several-with-total-tracking",
        "several-all-fine-envelope", "several-all-fine-tracking", "empty-budget-envelope", "empty-budget-tracking",
        "deleted-category-envelope", "deleted-category-tracking", "deleted-group-envelope", "deleted-group-tracking",
        "month-changes-envelope", "month-changes-tracking", "overspending-not-carried-envelope",
        "overspending-not-carried-tracking", "carry-in-still-negative-envelope", "carry-in-still-negative-tracking",
        "month-without-sheet-envelope", "month-without-sheet-tracking", "group-order-envelope",
        "group-order-tracking",    ]

    @Test
    func manifestPartitionsEveryContractCase() throws {
        let cases = try OverspentCategoriesOracleReplay.cases()
        let manifest = try OracleManifest(
            domain: OverspentCategoriesOracleReplay.domain,
            manifestName: OverspentCategoriesOracleReplay.manifestName,
            fileName: OverspentCategoriesOracleReplay.fileName
        )
        let problems = manifest.partitionProblems(fixtureIDs: cases.ids, replayed: Self.replayedCaseIDs)
        #expect(problems.isEmpty, Comment(rawValue: problems.joined(separator: "\n")))
    }

    @Test(arguments: replayedCaseIDs)
    func replaysOverspentCase(caseID: String) async throws {
        let entry = try OverspentCategoriesOracleReplay.cases().entry(caseID)
        var comparison = OracleComparison()
        comparison.compare(
            expected: try OverspentCategoriesOracleReplay.expected(entry),
            actual: try await OverspentCategoriesOracleReplay.replay(entry)
        )

        // Each registered difference takes its own mismatches; whatever is left must match. A listed
        // case always runs its known-issue block, so a difference that stops occurring fails until
        // its marker and registry entry go.
        var remaining = comparison.mismatches
        func take(_ producer: OverspentCategoriesOracleReplay.Producer) -> [ReplayMismatch]? {
            guard Self.carryoverCases.contains(caseID) else { return nil }
            let belongs: (ReplayMismatch) -> Bool = { $0.path.contains(".\(producer.rawValue).") }
            let known = remaining.filter(belongs)
            remaining.removeAll(where: belongs)
            return known
        }
        let storeAlert = take(.storeAlert)
        let widget = take(.widget)
        let shortcuts = take(.shortcuts)

        #expect(remaining.isEmpty, Comment(rawValue: OracleComparison.report(caseID, remaining)))
        if let storeAlert {
            withKnownIssue("OP-165: the store's overspending alert counts overspent categories that have rollover on") {
                #expect(storeAlert.isEmpty, Comment(rawValue: OracleComparison.report(caseID, storeAlert)))
            }
        }
        if let widget {
            withKnownIssue("OP-166: the Needs Attention widget lists overspent categories that have rollover on") {
                #expect(widget.isEmpty, Comment(rawValue: OracleComparison.report(caseID, widget)))
            }
        }
        if let shortcuts {
            withKnownIssue("OP-167: Get Overspent Categories returns overspent categories that have rollover on") {
                #expect(shortcuts.isEmpty, Comment(rawValue: OracleComparison.report(caseID, shortcuts)))
            }
        }
    }

    // The cases each registered difference affects (config/parity/known-divergences.json): an
    // overspent category whose carryover flag is on, where Actual's hook leaves it out.
    private static let carryoverCases: Set<String> = [
        "carry-in-still-negative-envelope", "carry-in-still-negative-tracking",
        "carryover-mixed-envelope", "carryover-mixed-tracking",
        "carryover-on-negative-envelope", "carryover-on-negative-tracking",
        "carryover-this-month-only-envelope", "carryover-this-month-only-tracking",
        "hidden-with-carryover-envelope",
        "month-changes-envelope", "month-changes-tracking",
        "overspending-not-carried-envelope", "overspending-not-carried-tracking",
    ]
}
