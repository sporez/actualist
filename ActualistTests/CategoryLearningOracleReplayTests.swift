import Foundation
import Testing
@testable import Actualist

/// Replays the category learning contract (Actual's `updateCategoryRules` and `getProbableCategory`)
/// through the production paths that learn a payee's category rule.
@MainActor
struct CategoryLearningOracleReplayTests {
    private static let domain = "CategoryLearning"
    private static let fileName = "category-learning-contract.json"
    private static let manifestName = "category-learning-manifest.json"

    /// Read by the `@Test(arguments:)` macro outside the suite's main-actor isolation.
    nonisolated private static let replayedCaseIDs = [
        "add-third-match-learns",
        "add-second-match-below-threshold",
        "add-learns-winner-not-added-category",
        "add-no-category-reaches-three",
        "add-three-of-latest-five",
        "add-third-match-outside-latest-five",
        "update-row-outside-latest-five",
        "update-fifth-newest-row-learns",
        "newest-row-uncategorized",
        "older-row-uncategorized",
        "window-includes-180-days-before",
        "window-excludes-181-days-before",
        "window-includes-180-days-after-today",
        "window-excludes-181-days-after-today",
        "many-rows-two-payees-window-from-oldest",
        "many-rows-payee-without-and-below-threshold",
        "update-category-learns",
        "categorize-single-row-learns",
        "update-notes-only",
        "update-category-cleared",
        "update-payee-only",
        "update-payee-and-category-learns-new-payee",
        "delete-row",
        "add-without-category",
        "add-without-payee",
        "payee-learning-off",
        "global-learning-off",
        "global-learning-on-stored",
        "history-closed-account",
        "changed-row-closed-account",
        "history-off-budget-account",
        "add-off-budget-account",
        "history-deleted-rows",
        "history-starting-balance-row",
        "history-split-children",
        "history-split-child-of-deleted-parent",
        "history-deleted-account",
        "history-deleted-category",
        "payee-deleted",
        "history-merged-payee",
        "changed-row-merged-payee",
        "history-merged-category-completes-three",
        "history-merged-category-wins",
        "same-date-changed-row-sorts-sixth",
        "same-date-changed-row-sorts-first",
        "rule-updated-to-new-category",
        "rule-already-has-category",
        "rule-user-made-or-join-updated",
        "rule-is-not-payee",
        "rule-pre-stage",
        "rule-post-stage",
        "rule-category-then-notes-actions",
        "rule-notes-then-category-actions",
        "rule-two-conditions",
        "rule-sets-notes-only",
        "rule-for-another-payee",
        "rules-several-all-updated",
        "rule-one-of-already-sets-winner",
        "rule-one-of-other-category",
        "rule-one-of-without-payee",
        "rule-one-of-pre-stage",
        "rule-is-wins-over-one-of",
        "rule-deleted",
        "rule-on-merged-payee",
        "rule-sets-merged-category",
        "add-cross-budget-transfer",
        "categorize-cross-budget-transfer",
        "add-split-with-categories",
        "categorize-split-child",
        "reconciliation-adjustment",
        "schedule-post",
        "schedule-post-automatic",
    ]

    @Test
    func manifestPartitionsEveryContractCase() throws {
        let cases = try OracleFixtureCases(domain: Self.domain, fileName: Self.fileName, outputKey: "expected")
        let manifest = try OracleManifest(domain: Self.domain, manifestName: Self.manifestName, fileName: Self.fileName)
        let problems = manifest.partitionProblems(fixtureIDs: cases.ids, replayed: Self.replayedCaseIDs)
        #expect(problems.isEmpty, Comment(rawValue: problems.joined(separator: "\n")))
    }

    @Test(arguments: replayedCaseIDs)
    func replaysLearningCase(caseID: String) async throws {
        let cases = try OracleFixtureCases(domain: Self.domain, fileName: Self.fileName, outputKey: "expected")
        let entry = try cases.entry(caseID)
        var comparison = OracleComparison()
        comparison.compare(
            expected: try CategoryLearningOracleReplay.expected(entry),
            actual: try await CategoryLearningOracleReplay.replay(entry)
        )

        // Each registered difference takes its own mismatches; whatever is left must match. A listed
        // case always runs its known-issue block, so a difference that stops occurring fails until
        // its marker and registry entry go.
        var remaining = comparison.mismatches
        func take(_ cases: Set<String>, _ belongs: (ReplayMismatch) -> Bool = { _ in true }) -> [ReplayMismatch]? {
            guard cases.contains(caseID) else { return nil }
            let known = remaining.filter(belongs)
            remaining.removeAll(where: belongs)
            return known
        }
        let ruleType = take(Self.learnedRuleCases) { $0.path.hasSuffix("].type") && $0.actual == "missing" }
        let existingRules = take(Self.existingRuleCases)
        let categoryFollowing = take(Self.categoryFollowingCases)
        let liveReferences = take(Self.liveReferenceCases)
        let newestUncategorized = take(Self.newestUncategorizedCases)
        let sameDayOrder = take(Self.sameDayOrderCases)
        let transferOrSplitAdd = take(Self.transferOrSplitAddCases)
        let splitChild = take(Self.splitChildCases)
        let reconciliation = take(Self.reconciliationCases)
        let schedulePost = take(Self.schedulePostCases)

        #expect(remaining.isEmpty, Comment(rawValue: OracleComparison.report(caseID, remaining)))
        if let ruleType {
            withKnownIssue("OP-155: a learned category rule is stored without the type of its condition and action") {
                #expect(ruleType.isEmpty, Comment(rawValue: OracleComparison.report(caseID, ruleType)))
            }
        }
        if let existingRules {
            withKnownIssue("OP-156: Actualist recognizes a different set of existing payee category rules than Actual") {
                #expect(existingRules.isEmpty, Comment(rawValue: OracleComparison.report(caseID, existingRules)))
            }
        }
        if let categoryFollowing {
            withKnownIssue("OP-157: learning does not follow a deleted or merged category") {
                #expect(categoryFollowing.isEmpty, Comment(rawValue: OracleComparison.report(caseID, categoryFollowing)))
            }
        }
        if let liveReferences {
            withKnownIssue("OP-158: learning counts rows of a deleted account or payee and children of a deleted parent") {
                #expect(liveReferences.isEmpty, Comment(rawValue: OracleComparison.report(caseID, liveReferences)))
            }
        }
        if let newestUncategorized {
            withKnownIssue("OP-159: an uncategorized newest row stops Actual learning, Actualist skips it") {
                #expect(newestUncategorized.isEmpty, Comment(rawValue: OracleComparison.report(caseID, newestUncategorized)))
            }
        }
        if let sameDayOrder {
            withKnownIssue("OP-160: rows on one date are ordered by scan order, where Actual orders them by sort order") {
                #expect(sameDayOrder.isEmpty, Comment(rawValue: OracleComparison.report(caseID, sameDayOrder)))
            }
        }
        if let transferOrSplitAdd {
            withKnownIssue("OP-161: a new transfer or split transaction teaches no rule, where Actual learns from it") {
                #expect(transferOrSplitAdd.isEmpty, Comment(rawValue: OracleComparison.report(caseID, transferOrSplitAdd)))
            }
        }
        if let splitChild {
            withKnownIssue("OP-162: categorizing a split child teaches no rule, where Actual learns from it") {
                #expect(splitChild.isEmpty, Comment(rawValue: OracleComparison.report(caseID, splitChild)))
            }
        }
        if let reconciliation {
            withKnownIssue("OP-163: a categorized reconciliation adjustment teaches a rule, where Actual learns nothing") {
                #expect(reconciliation.isEmpty, Comment(rawValue: OracleComparison.report(caseID, reconciliation)))
            }
        }
        if let schedulePost {
            withKnownIssue("OP-164: posting a schedule by hand teaches a rule, where Actual learns nothing") {
                #expect(schedulePost.isEmpty, Comment(rawValue: OracleComparison.report(caseID, schedulePost)))
            }
        }
    }

    // The cases each registered difference affects (config/parity/known-divergences.json).
    private static let learnedRuleCases: Set<String> = [
        "add-learns-winner-not-added-category",
        "add-third-match-learns",
        "add-three-of-latest-five",
        "categorize-cross-budget-transfer",
        "categorize-single-row-learns",
        "changed-row-merged-payee",
        "global-learning-on-stored",
        "history-merged-payee",
        "history-off-budget-account",
        "history-split-children",
        "history-starting-balance-row",
        "many-rows-payee-without-and-below-threshold",
        "many-rows-two-payees-window-from-oldest",
        "older-row-uncategorized",
        "rule-deleted",
        "rule-for-another-payee",
        "rule-notes-then-category-actions",
        "rule-one-of-other-category",
        "rule-one-of-pre-stage",
        "rule-one-of-without-payee",
        "rule-sets-notes-only",
        "rule-two-conditions",
        "update-category-learns",
        "update-fifth-newest-row-learns",
        "update-payee-and-category-learns-new-payee",
        "window-includes-180-days-after-today",
        "window-includes-180-days-before",
        "history-merged-category-wins",
    ]
    private static let existingRuleCases: Set<String> = [
        "rule-pre-stage", "rule-post-stage", "rule-category-then-notes-actions", "rule-is-not-payee",
        "rule-one-of-already-sets-winner",
    ]
    private static let categoryFollowingCases: Set<String> = [
        "history-deleted-category", "history-merged-category-completes-three", "history-merged-category-wins",
        "rule-sets-merged-category",
    ]
    private static let liveReferenceCases: Set<String> = [
        "history-deleted-account", "payee-deleted", "history-split-child-of-deleted-parent",
    ]
    private static let newestUncategorizedCases: Set<String> = ["newest-row-uncategorized"]
    private static let sameDayOrderCases: Set<String> = ["same-date-changed-row-sorts-first"]
    private static let transferOrSplitAddCases: Set<String> = ["add-cross-budget-transfer", "add-split-with-categories"]
    private static let splitChildCases: Set<String> = ["categorize-split-child"]
    private static let reconciliationCases: Set<String> = ["reconciliation-adjustment"]
    private static let schedulePostCases: Set<String> = ["schedule-post"]
}
