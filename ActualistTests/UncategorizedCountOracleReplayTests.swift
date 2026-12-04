import Foundation
import Testing
@testable import Actualist

/// Replays the UncategorizedCount oracle contract through the production uncategorized reads. The
/// compared and excluded fields are documented in `UncategorizedCountOracleReplaySupport.swift` and
/// `scripts/uncategorized-count-parity/README.md`.
@MainActor
struct UncategorizedCountOracleReplayTests {
    /// Read by the `@Test(arguments:)` macro outside the suite's main-actor isolation.
    nonisolated private static let replayedCaseIDs = [
        "uncategorized-plain", "uncategorized-with-payee", "categorized", "category-deleted-with-transfer",
        "category-deleted-no-transfer", "category-empty-text", "offbudget-account", "transfer-to-onbudget",
        "transfer-to-offbudget", "transfer-to-closed-account", "transfer-to-deleted-account",
        "transfer-via-merged-payee", "offbudget-to-onbudget-transfer", "closed-account", "deleted-transaction",
        "future-dated", "starting-balance", "reconciled", "zero-amount", "split-parent",
        "split-child-uncategorized", "split-child-categorized", "split-child-deleted", "split-parent-deleted",
        "split-child-of-deleted-parent", "offbudget-split-child", "offbudget-split-parent", "total-count",
    ]

    @Test(arguments: replayedCaseIDs)
    func replaysUncategorizedCase(caseID: String) async throws {
        let cases = try OracleFixtureCases(
            domain: UncategorizedCountOracleReplay.domain,
            fileName: UncategorizedCountOracleReplay.fileName,
            outputKey: "counted"
        )
        let entry = try cases.entry(caseID)
        let world = try OracleWorldStore.world(
            domain: UncategorizedCountOracleReplay.domain,
            fileName: UncategorizedCountOracleReplay.fileName
        )
        var comparison = OracleComparison()
        comparison.compare(
            expected: try UncategorizedCountOracleReplay.expected(entry),
            actual: try await UncategorizedCountOracleReplay.replay(entry: entry, world: world)
        )
        var pool = OracleMismatchPool(caseID: caseID, mismatches: comparison.mismatches)
        let deletedTransfer = pool.take(Self.deletedTransferAccountCases, [#"^counted$"#, #"^listedMobile"#, #"^value$"#])
        #expect(pool.remaining.isEmpty, Comment(rawValue: OracleComparison.report(caseID, pool.remaining)))
        if let deletedTransfer {
            withKnownIssue("OP-252: a transfer to a deleted account is not counted as uncategorized, where Actual counts it") {
                #expect(deletedTransfer.isEmpty, Comment(rawValue: OracleComparison.report(caseID, deletedTransfer)))
            }
        }
    }

    /// The whole-world case carries the same difference: one fewer row in the count and the list.
    private static let deletedTransferAccountCases: Set<String> = ["transfer-to-deleted-account", "total-count"]

    @Test
    func manifestPartitionsEveryContractCase() throws {
        let cases = try OracleFixtureCases(
            domain: UncategorizedCountOracleReplay.domain,
            fileName: UncategorizedCountOracleReplay.fileName,
            outputKey: "counted"
        )
        let manifest = try OracleManifest(
            domain: UncategorizedCountOracleReplay.domain,
            manifestName: "uncategorized-count-manifest.json",
            fileName: UncategorizedCountOracleReplay.fileName
        )
        let problems = manifest.partitionProblems(fixtureIDs: cases.ids, replayed: Self.replayedCaseIDs)
        #expect(problems.isEmpty, Comment(rawValue: problems.joined(separator: "\n")))
    }
}
