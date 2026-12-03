import Foundation
import Testing
@testable import Actualist

/// Replays the Rules oracle contract through the production `previewRules` path. Every run of every
/// replayed case compares the whole normalized transaction; see `scripts/rule-parity/README.md`
/// ("Swift replay") for the compared and excluded fields. The partition test accounts for every case.
@MainActor
struct RuleOracleReplayTests {
    private static let fileName = "rules-contract.json"
    private static let manifestName = "rules-manifest.json"

    /// Read by the `@Test(arguments:)` macro outside the suite's main-actor isolation.
    nonisolated private static let replayedCaseIDs = [
        "control-no-rules",
        "control-non-matching",
        "payee-is-resolved-payee-id",
        "imported-payee-raw-text",
        "imported-payee-empty-null-absent",
        "imported-payee-firstchar-index",
        "notes-set-null-and-empty",
        "notes-prepend-append-empty-and-existing",
        "transfer-payee-set-by-rule",
        "payee-set-then-later-payee-rules",
        "payee-isnot-single-condition",
        "index-excludes-or-rule-with-two-indexed-conditions",
        "payee-absent-vs-null-id-conditions",
        "offbudget-account-sets-category",
        "regex-special-characters-case-insensitive",
        "regex-uppercase-class-is-lowercased",
        "amount-isapprox-boundaries",
        "amount-isbetween-reversed-and-inclusive",
        "amount-zero-with-inflow-outflow-options",
        "date-recurring-schedule-style-value",
        "date-month-and-year-values",
        "schedule-rule-links-by-conditions",
        "schedule-attached-runs-its-rule-regardless-of-conditions",
        "schedule-rule-with-plain-conditions-active-and-completed",
        "link-schedule-action-then-later-rules",
        "same-field-last-rule-wins-within-stage",
        "same-field-stage-order",
        "same-score-id-tie-break",
        "rank-scores-by-operator",
        "notes-unicode-and-case",
        "hastags-edge-cases",
        "delete-transaction-then-later-rules",
        "category-group-condition-after-category-change",
        "transfer-and-parent-conditions-in-run-rules",
        "invalid-and-empty-rules-are-ignored",
        "set-account-and-date-and-amount",
        "split-fixed-and-remainder-interaction",
        "split-amount-formula-literal-and-balance-of",
        "payee-name-condition-on-transfer-payee",
        "payee-name-condition-on-named-payee",
        "gen-cond-payee-is-1",
        "gen-cond-payee-is-2",
        "gen-cond-payee-isnot-1",
        "gen-cond-payee-isnot-2",
        "gen-cond-payee-oneof-1",
        "gen-cond-payee-oneof-2",
        "gen-cond-payee-notoneof-1",
        "gen-cond-payee-notoneof-2",
        "gen-cond-payee-contains-id-1",
        "gen-cond-payee-contains-id-2",
        "gen-cond-payee-matches-id-1",
        "gen-cond-payee-matches-id-2",
        "gen-cond-payee-name-is-1",
        "gen-cond-payee-name-is-2",
        "gen-cond-payee-name-contains-1",
        "gen-cond-payee-name-contains-2",
        "gen-cond-imported-is-1",
        "gen-cond-imported-is-2",
        "gen-cond-imported-isnot-1",
        "gen-cond-imported-isnot-2",
        "gen-cond-imported-oneof-1",
        "gen-cond-imported-oneof-2",
        "gen-cond-imported-notoneof-1",
        "gen-cond-imported-notoneof-2",
        "gen-cond-imported-contains-1",
        "gen-cond-imported-contains-2",
        "gen-cond-imported-doesnotcontain-1",
        "gen-cond-imported-doesnotcontain-2",
        "gen-cond-imported-matches-1",
        "gen-cond-imported-matches-2",
        "gen-cond-imported-matches-invalid-1",
        "gen-cond-imported-matches-invalid-2",
        "gen-cond-notes-is-1",
        "gen-cond-notes-is-2",
        "gen-cond-notes-isnot-1",
        "gen-cond-notes-isnot-2",
        "gen-cond-notes-contains-1",
        "gen-cond-notes-contains-2",
        "gen-cond-notes-doesnotcontain-1",
        "gen-cond-notes-doesnotcontain-2",
        "gen-cond-notes-matches-1",
        "gen-cond-notes-matches-2",
        "gen-cond-notes-hastags-1",
        "gen-cond-notes-hastags-2",
        "gen-cond-notes-hasanytag-1",
        "gen-cond-notes-hasanytag-2",
        "gen-cond-amount-is-1",
        "gen-cond-amount-is-2",
        "gen-cond-amount-isapprox-1",
        "gen-cond-amount-isapprox-2",
        "gen-cond-amount-isbetween-1",
        "gen-cond-amount-isbetween-2",
        "gen-cond-amount-isbetween-reversed-1",
        "gen-cond-amount-isbetween-reversed-2",
        "gen-cond-amount-gt-1",
        "gen-cond-amount-gt-2",
        "gen-cond-amount-gte-1",
        "gen-cond-amount-gte-2",
        "gen-cond-amount-lt-1",
        "gen-cond-amount-lt-2",
        "gen-cond-amount-lte-1",
        "gen-cond-amount-lte-2",
        "gen-cond-amount-inflow-gt-1",
        "gen-cond-amount-inflow-gt-2",
        "gen-cond-amount-outflow-gt-1",
        "gen-cond-amount-outflow-gt-2",
        "gen-cond-amount-outflow-isbetween-1",
        "gen-cond-amount-outflow-isbetween-2",
        "gen-cond-amount-outflow-isapprox-1",
        "gen-cond-amount-outflow-isapprox-2",
        "gen-cond-amount-inflow-is-zero-1",
        "gen-cond-amount-inflow-is-zero-2",
        "gen-cond-date-is-1",
        "gen-cond-date-is-2",
        "gen-cond-date-is-month-1",
        "gen-cond-date-is-month-2",
        "gen-cond-date-is-year-1",
        "gen-cond-date-is-year-2",
        "gen-cond-date-isapprox-1",
        "gen-cond-date-isapprox-2",
        "gen-cond-date-gt-1",
        "gen-cond-date-gt-2",
        "gen-cond-date-gte-1",
        "gen-cond-date-gte-2",
        "gen-cond-date-lt-1",
        "gen-cond-date-lt-2",
        "gen-cond-date-lte-1",
        "gen-cond-date-lte-2",
        "gen-cond-date-is-recur-1",
        "gen-cond-date-is-recur-2",
        "gen-cond-date-isapprox-recur-1",
        "gen-cond-date-isapprox-recur-2",
        "gen-cond-date-is-recur-biweekly-1",
        "gen-cond-date-is-recur-biweekly-2",
        "gen-cond-date-is-recur-skip-weekend-1",
        "gen-cond-date-is-recur-skip-weekend-2",
        "gen-cond-date-is-recur-ended-1",
        "gen-cond-date-is-recur-ended-2",
        "gen-cond-account-is-1",
        "gen-cond-account-is-2",
        "gen-cond-account-isnot-1",
        "gen-cond-account-isnot-2",
        "gen-cond-account-oneof-1",
        "gen-cond-account-oneof-2",
        "gen-cond-account-notoneof-1",
        "gen-cond-account-notoneof-2",
        "gen-cond-account-onbudget-1",
        "gen-cond-account-onbudget-2",
        "gen-cond-account-offbudget-1",
        "gen-cond-account-offbudget-2",
        "gen-cond-category-is-1",
        "gen-cond-category-is-2",
        "gen-cond-category-is-null-1",
        "gen-cond-category-is-null-2",
        "gen-cond-category-isnot-1",
        "gen-cond-category-isnot-2",
        "gen-cond-category-oneof-1",
        "gen-cond-category-oneof-2",
        "gen-cond-category-group-is-1",
        "gen-cond-category-group-is-2",
        "gen-cond-cleared-is-true-1",
        "gen-cond-cleared-is-true-2",
        "gen-cond-cleared-is-false-1",
        "gen-cond-cleared-is-false-2",
        "gen-cond-reconciled-is-true-1",
        "gen-cond-reconciled-is-true-2",
        "gen-action-set-category",
        "gen-action-clear-category",
        "gen-action-set-payee",
        "gen-action-set-payee-transfer",
        "gen-action-set-notes",
        "gen-action-clear-notes-null",
        "gen-action-clear-notes-empty",
        "gen-action-set-cleared",
        "gen-action-set-account",
        "gen-action-set-account-offbudget",
        "gen-action-set-date",
        "gen-action-set-amount",
        "gen-action-prepend-notes",
        "gen-action-append-notes",
        "gen-action-link-schedule",
        "gen-action-delete-transaction",
        "gen-action-multi-field",
        "gen-rank-01",
        "gen-rank-02",
        "gen-rank-03",
        "gen-rank-04",
        "gen-rank-05",
        "gen-rank-06",
        "gen-rank-07",
        "gen-rank-08",
        "gen-rank-09",
        "gen-rank-10",
        "gen-rank-11",
        "gen-rank-12",
        "gen-rank-13",
        "gen-rank-14",
        "gen-rank-15",
        "gen-rank-16",
        "gen-rank-17",
        "gen-rank-18",
        "gen-rank-19",
        "gen-rank-20",
        "gen-rank-21",
        "gen-rank-22",
        "gen-rank-23",
        "gen-rank-24",
        "gen-rank-25",
        "gen-rank-26",
        "gen-rank-27",
        "gen-rank-28",
        "gen-rank-29",
        "gen-rank-30",
        "gen-rank-31",
        "gen-rank-32",
        "gen-rank-33",
        "gen-rank-34",
        "gen-rank-35",
        "gen-rank-36",
        "gen-rank-37",
        "gen-rank-38",
        "gen-rank-39",
        "gen-rank-40",
        "gen-join-01-and",
        "gen-join-02-or",
        "gen-join-03-and",
        "gen-join-04-or",
        "gen-join-05-and",
        "gen-join-06-or",
        "gen-join-07-and",
        "gen-join-08-or",
        "gen-join-09-and",
        "gen-join-10-or",
        "gen-join-11-and",
        "gen-join-12-or",
        "gen-join-13-and",
        "gen-join-14-or",
        "gen-join-15-and",
        "gen-join-16-or",
        "gen-join-17-and",
        "gen-join-18-or",
        "gen-join-19-and",
        "gen-join-20-or",
        "gen-join-21-and",
        "gen-join-22-or",
        "gen-join-23-and",
        "gen-join-24-or",
    ]

    @Test
    func manifestPartitionsEveryContractCase() throws {
        let cases = try OracleFixtureCases(domain: "Rules", fileName: Self.fileName, outputKey: "runs")
        let manifest = try OracleManifest(domain: "Rules", manifestName: Self.manifestName, fileName: Self.fileName)
        let problems = manifest.partitionProblems(fixtureIDs: cases.ids, replayed: Self.replayedCaseIDs)
        #expect(problems.isEmpty, Comment(rawValue: problems.joined(separator: "\n")))
    }

    @Test
    func fixtureMatchesThePinnedOracle() throws {
        let pin = try ParityOraclePin.load()
        let url = try ParityOraclePin.fixtureURL("Rules").appending(path: Self.manifestName)
        let manifest = try OracleJSON.object(OracleJSONFileCache.jsonObject(at: url), Self.manifestName)
        let actual = try OracleJSON.object(manifest["actual"], "actual")
        #expect(actual["tag"] as? String == pin.tag)
        #expect(actual["commit"] as? String == pin.commit)
        #expect(manifest["timeZone"] as? String == RuleOracleReplay.timeZone.identifier)
    }

    @Test(arguments: replayedCaseIDs)
    func replaysRuleCase(caseID: String) async throws {
        let cases = try OracleFixtureCases(domain: "Rules", fileName: Self.fileName, outputKey: "runs")
        let result = try await RuleOracleReplay.replay(try cases.entry(caseID))
        #expect(!result.runs.isEmpty, "\(caseID) replayed no runs")

        // A mismatch outside the registered paths fails the case. `replaysPayeeNameAsProductionFillsIt`
        // holds the payee_name divergence.
        let split = KnownDivergenceSplit(
            result.runs.flatMap(\.mismatches),
            knownPaths: Self.completedSchedulePaths[caseID] ?? []
        )
        #expect(split.strict.isEmpty, Comment(rawValue: OracleComparison.report(caseID, split.strict)))
        if Self.completedSchedulePaths[caseID] != nil {
            withKnownIssue("OP-179: a completed schedule's rule still links a new transaction") {
                #expect(split.known.isEmpty, Comment(rawValue: OracleComparison.report(caseID, split.known)))
            }
        }
    }

    /// OP-179: the runs where Actual 26.12.0 leaves a completed schedule's rule out.
    nonisolated private static let completedSchedulePaths: [String: Set<String>] = [
        "schedule-rule-links-by-conditions": ["done-schedule-match.schedule"],
        "schedule-attached-runs-its-rule-regardless-of-conditions": ["attached-unknown.schedule"],
        "schedule-rule-with-plain-conditions-active-and-completed": ["completed.schedule"],
    ]

    /// The same payee_name cases, with each draft's payee name filled as production fills a
    /// transfer's other side and a scheduled post (`RulePreviewSQL.rulePayeeName`), not copied
    /// from the stored row.
    @Test(arguments: ["payee-name-condition-on-transfer-payee", "payee-name-condition-on-named-payee"])
    func replaysPayeeNameAsProductionFillsIt(caseID: String) async throws {
        let cases = try OracleFixtureCases(domain: "Rules", fileName: Self.fileName, outputKey: "runs")
        let result = try await RuleOracleReplay.replay(try cases.entry(caseID), payeeNames: .production)
        #expect(!result.runs.isEmpty, "\(caseID) replayed no runs")
        let mismatches = result.runs.flatMap(\.mismatches)
        let report = Comment(rawValue: OracleComparison.report(caseID, mismatches))
        if caseID == "payee-name-condition-on-transfer-payee" {
            withKnownIssue("OP-169: a rule reads a nameless transfer payee as its account's name") {
                #expect(mismatches.isEmpty, report)
            }
        } else {
            #expect(mismatches.isEmpty, report)
        }
    }
}
