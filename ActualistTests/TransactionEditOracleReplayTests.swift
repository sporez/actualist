import Foundation
import Testing
@testable import Actualist

/// Replays the Transactions edit contract (single updates, transfer transitions, deletes and batch
/// actions) through the production store paths. Split families belong to the splits domain.
@MainActor
struct TransactionEditOracleReplayTests {
    private static let domain = "Transactions"
    private static let fileName = "transactions-edit-contract.json"
    private static let manifestName = "transactions-manifest.json"

    /// Read by the `@Test(arguments:)` macro outside the suite's main-actor isolation.
    nonisolated private static let replayedCaseIDs = [
        "update-amount",
        "update-date",
        "update-payee-other",
        "update-payee-none",
        "update-payee-new",
        "update-category-other",
        "update-category-none",
        "update-notes-text",
        "update-notes-empty",
        "update-cleared-on",
        "update-cleared-off",
        "update-account-on-budget",
        "update-account-off-budget",
        "update-account-to-on-budget",
        "update-reconciled-amount",
        "update-reconciled-notes",
        "update-imported-row-without-payee",
        "update-category-learns-rule",
        "transfer-from-normal",
        "transfer-from-normal-scheduled",
        "transfer-from-normal-destination-rule",
        "transfer-from-normal-no-notes",
        "transfer-from-normal-off-budget",
        "transfer-from-off-budget-row",
        "transfer-to-normal-payee",
        "transfer-to-no-payee",
        "transfer-retarget-off-budget",
        "transfer-retarget-on-budget",
        "transfer-amount",
        "transfer-date",
        "transfer-notes",
        "transfer-notes-empty",
        "transfer-cleared",
        "transfer-cross-category",
        "transfer-cross-amount",
        "transfer-other-leg-amount",
        "transfer-other-leg-notes",
        "transfer-off-budget-leg-amount",
        "transfer-move-account-off-budget",
        "transfer-move-account-on-budget",
        "transfer-reconciled-pair-amount",
        "delete-normal",
        "delete-transfer-leg",
        "delete-transfer-other-leg",
        "delete-reconciled",
        "delete-transfer-reconciled-pair",
        "batch-categorize",
        "batch-categorize-uncategorized",
        "batch-categorize-reconciled",
        "batch-uncategorize",
        "batch-categorize-same-payee",
        "batch-categorize-uncategorized-same-payee",
        "batch-categorize-one-row-payee-history",
        "batch-set-cleared",
        "batch-set-uncleared",
        "batch-delete",
        "batch-delete-both-transfer-legs",
        "batch-delete-reconciled",
        "batch-make-transfer",
        "batch-make-transfer-to-off-budget",
        "batch-make-transfer-from-off-budget",
        "batch-make-transfer-both-off-budget",
        "batch-make-transfer-named-not-linked-reconciled",
        "batch-make-transfer-deleted-references",
        "batch-make-transfer-merged-category",
    ]

    @Test
    func manifestPartitionsEveryContractCase() throws {
        let cases = try OracleFixtureCases(domain: Self.domain, fileName: Self.fileName, outputKey: "expected")
        let manifest = try OracleManifest(domain: Self.domain, manifestName: Self.manifestName, fileName: Self.fileName)
        let problems = manifest.partitionProblems(fixtureIDs: cases.ids, replayed: Self.replayedCaseIDs)
        #expect(problems.isEmpty, Comment(rawValue: problems.joined(separator: "\n")))
    }

    @Test(arguments: replayedCaseIDs)
    func replaysEditCase(caseID: String) async throws {
        let cases = try OracleFixtureCases(domain: Self.domain, fileName: Self.fileName, outputKey: "expected")
        let entry = try cases.entry(caseID)
        var comparison = OracleComparison()
        comparison.compare(
            expected: try TransactionEditOracleReplay.expected(entry),
            actual: try await TransactionEditOracleReplay.replay(entry)
        )

        #expect(comparison.mismatches.isEmpty, Comment(rawValue: OracleComparison.report(caseID, comparison.mismatches)))
    }
}
