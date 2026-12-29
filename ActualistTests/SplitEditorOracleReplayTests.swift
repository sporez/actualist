import Foundation
import Testing
@testable import Actualist

/// Replays the split editor contract (Actual's mobile transaction page and register batch delete)
/// through `TransactionEditorViewModel` and the real store.
@MainActor
struct SplitEditorOracleReplayTests {
    /// Read by the `@Test(arguments:)` macro outside the suite's main-actor isolation.
    nonisolated private static let replayedCaseIDs = [
        "convert-categorized", "convert-without-category-or-payee", "convert-partial-remaining",
        "convert-over-allocated", "convert-save-unbalanced", "convert-inflow", "convert-cleared", "convert-reconciled",
        "convert-starting-balance", "convert-off-budget", "convert-transfer-on-budget",
        "convert-transfer-cross-budget", "new-split-categorized", "new-split-without-category-or-payee",
        "add-third-after-convert", "add-third-new-transaction", "add-to-stored-split",
        "add-to-single-child-split", "add-after-deleting-middle-child", "add-to-reordered-split",
        "add-after-child-without-payee", "add-after-transfer-child", "add-to-reconciled-split",
        "delete-zero-child-of-three", "delete-child-of-three-unbalanced", "delete-child-of-three-then-rebalance",
        "delete-zero-child-of-two", "delete-child-of-two-unbalanced", "delete-child-of-two-then-rebalance",
        "delete-child-after-convert", "delete-both-children-after-convert", "delete-only-child",
        "delete-only-child-unbalanced", "delete-all-three-children", "delete-child-new-transaction",
        "delete-transfer-child-of-three", "delete-transfer-child-of-two", "delete-child-of-reconciled-split",
        "delete-transaction-split", "delete-transaction-split-with-transfer-child",
        "delete-transaction-reconciled-split", "delete-transaction-unbalanced-split",
        "parent-payee-change-fills-empty", "parent-payee-change-inherited", "parent-payee-to-transfer",
        "new-split-parent-transfer", "convert-then-parent-transfer",
        "new-split-parent-payee", "convert-then-parent-payee",
        "parent-account-change", "parent-account-to-off-budget", "off-budget-split-edit-notes",
        "parent-notes-edit", "parent-cleared-then-add", "child-transfer-on-new-split",
        "child-transfer-on-stored-child", "child-transfer-same-day-destination",
        "child-transfer-removed", "child-cross-budget-transfer",
        "child-notes-set-and-cleared", "child-category-cleared",
        "notes-edit-without-category", "category-named-uncategorized-chosen",
        "desktop-delete-child-of-three", "desktop-delete-child-of-two", "desktop-delete-only-child",
        "desktop-delete-transfer-child", "desktop-delete-child-of-reconciled-split", "desktop-delete-parent",
    ]

    @Test
    func manifestPartitionsEveryContractCase() throws {
        let cases = try SplitEditorOracleReplay.cases()
        let manifest = try OracleManifest(
            domain: SplitEditorOracleReplay.domain,
            manifestName: SplitEditorOracleReplay.manifestName,
            fileName: SplitEditorOracleReplay.fileName
        )
        let problems = manifest.partitionProblems(fixtureIDs: cases.ids, replayed: Self.replayedCaseIDs)
        #expect(problems.isEmpty, Comment(rawValue: problems.joined(separator: "\n")))
    }

    @Test(arguments: replayedCaseIDs)
    func replaysSplitEditorCase(caseID: String) async throws {
        let cases = try SplitEditorOracleReplay.cases()
        let entry = try cases.entry(caseID)
        var comparison = OracleComparison()
        comparison.compare(
            expected: try SplitEditorOracleReplay.expected(entry),
            actual: try await SplitEditorOracleReplay.replay(entry, world: cases.syntheticData)
        )

        // Each registered difference takes its own mismatches; whatever is left must match. A listed
        // case always runs its known-issue block, so a difference that stops occurring fails until
        // its marker and registry entry go.
        var remaining = comparison.mismatches
        func take(_ cases: Set<String>, _ patterns: [String]) -> [ReplayMismatch]? {
            guard cases.contains(caseID) else { return nil }
            let divergence = OracleKnownDivergence(op: caseID, patterns: patterns)
            let known = remaining.filter { divergence.covers($0.path) }
            remaining.removeAll { divergence.covers($0.path) }
            return known
        }
        let unsavedAdd = take(Self.unsavedAddCases, [#"^rows\.(txn|new-1)$"#, #"^saved$"#])

        #expect(remaining.isEmpty, Comment(rawValue: OracleComparison.report(caseID, remaining)))
        if let unsavedAdd {
            withKnownIssue("OP-185: adding a transaction after deleting one of its splits saves it, where Actual's mobile page saves nothing") {
                #expect(unsavedAdd.isEmpty, Comment(rawValue: OracleComparison.report(caseID, unsavedAdd)))
            }
        }
    }

    // The cases each registered difference affects (config/parity/known-divergences.json).
    private static let unsavedAddCases: Set<String> = ["delete-child-new-transaction"]
}
