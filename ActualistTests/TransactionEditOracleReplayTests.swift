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
        "batch-set-cleared",
        "batch-set-uncleared",
        "batch-delete",
        "batch-delete-both-transfer-legs",
        "batch-delete-reconciled",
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

        // Each registered difference takes its own mismatches; whatever is left must match. A listed
        // case always runs its known-issue block, so a difference that stops occurring fails until
        // its marker and registry entry go.
        var remaining = comparison.mismatches
        func take(_ cases: Set<String>, _ belongs: (ReplayMismatch) -> Bool) -> [ReplayMismatch]? {
            guard cases.contains(caseID) else { return nil }
            let known = remaining.filter(belongs)
            remaining.removeAll(where: belongs)
            return known
        }
        let batchLearning = take(Self.batchLearningCases) { $0.path.hasPrefix("writes.rules.rule-new.") }
        let deletedPairLink = take(Self.deletedPairLinkCases) { $0.path.hasSuffix(".txn-x-pair.transferred_id") }
        let uncategorize = take(Self.batchUncategorizeCases) {
            $0.path.hasSuffix(".category") && $0.expected == "\"\"" && $0.actual == "null"
        }
        let editedLeg = take(Self.editedLegCases) { Self.editedLegPaths.contains($0.path) }
        let ruleType = take(Self.learnedRuleCases) {
            $0.path.hasPrefix("writes.rules.rule-new.") && $0.path.hasSuffix("[0].type") && $0.actual == "missing"
        }

        #expect(remaining.isEmpty, Comment(rawValue: OracleComparison.report(caseID, remaining)))
        if let batchLearning {
            withKnownIssue("OP-150: categorizing several rows learns a payee rule, where Actual's batch edit learns none") {
                #expect(batchLearning.isEmpty, Comment(rawValue: OracleComparison.report(caseID, batchLearning)))
            }
        }
        if let deletedPairLink {
            withKnownIssue("OP-151: deleting both legs of a transfer in one batch leaves the second leg's transfer link, where Actual clears both") {
                #expect(deletedPairLink.isEmpty, Comment(rawValue: OracleComparison.report(caseID, deletedPairLink)))
            }
        }
        if let uncategorize {
            withKnownIssue("OP-152: a batch Uncategorized stores a null category, where Actual's batch edit stores an empty string") {
                #expect(uncategorize.isEmpty, Comment(rawValue: OracleComparison.report(caseID, uncategorize)))
            }
        }
        if let editedLeg {
            withKnownIssue("OP-153: the leg an edit creates has no sort_order or reconciled cell and writes default flags Actual does not") {
                #expect(editedLeg.isEmpty, Comment(rawValue: OracleComparison.report(caseID, editedLeg)))
            }
        }
        if let ruleType {
            withKnownIssue("OP-154: a learned category rule is stored without the type of its condition and action") {
                #expect(ruleType.isEmpty, Comment(rawValue: OracleComparison.report(caseID, ruleType)))
            }
        }
    }

    // The cases each registered difference affects (config/parity/known-divergences.json).
    private static let batchLearningCases: Set<String> = [
        "batch-categorize-same-payee", "batch-categorize-uncategorized-same-payee",
    ]
    private static let deletedPairLinkCases: Set<String> = ["batch-delete-both-transfer-legs"]
    private static let batchUncategorizeCases: Set<String> = ["batch-uncategorize"]
    private static let editedLegCases: Set<String> = [
        "transfer-from-normal", "transfer-from-normal-no-notes", "transfer-from-normal-off-budget",
        "transfer-from-off-budget-row",
    ]
    private static let editedLegPaths: Set<String> = Set(
        ["isChild", "isParent", "reconciled", "sort_order", "tombstone"].map { "writes.transactions.txn-paired.\($0)" }
    )
    private static let learnedRuleCases: Set<String> = ["update-category-learns-rule"]
}
