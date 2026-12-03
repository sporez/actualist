import Foundation
import Testing
@testable import Actualist

/// Replays the running balance contract: Actual's mobile account page (the balance each row gets and
/// whether balances are shown), `parseTransactionTableColumns`, and what the desktop table's hook and
/// mobile web's account menu read from and write to the running balance preferences.
@MainActor
struct RunningBalancesOracleReplayTests {
    /// Read by the `@Test(arguments:)` macro outside the suite's main-actor isolation.
    nonisolated private static let replayedCaseIDs = [
        "balance-simple-list", "balance-single-row", "balance-empty-list", "balance-starting-balance-zero",
        "balance-starting-balance-unrelated", "balance-starting-balance-negative",
        "balance-balance-cell-missing", "balance-ties-one-date", "balance-ties-then-older",
        "balance-oldest-first-input", "balance-sorted-by-amount", "balance-split-parent",
        "balance-split-parent-first-and-last", "balance-split-children-disagree", "balance-split-consecutive",
        "balance-transfers", "balance-uncleared-and-pending", "balance-reconciled-rows",
        "balance-future-dated", "balance-negative-zero-positive", "balance-all-zero-amounts",
        "balance-large-amounts", "balance-one-cent-rows", "balance-starting-balance-row",
        "balance-starting-balance-row-and-split", "balance-preference-false", "balance-preference-unset",
        "balance-preference-other-text", "balance-preference-capitalised", "balance-preference-empty",
        "balance-search-active", "balance-search-active-with-split", "balance-pages-120-rows",
        "balance-pages-first-page-only", "balance-pages-exactly-one-page", "balance-seeded-000",
        "balance-seeded-001", "balance-seeded-002", "balance-seeded-003", "balance-seeded-004",
        "balance-seeded-005", "balance-seeded-006", "balance-seeded-007", "balance-seeded-008",
        "balance-seeded-009", "balance-seeded-010", "balance-seeded-011", "balance-seeded-012",
        "balance-seeded-013", "balance-seeded-014", "balance-seeded-015", "balance-seeded-016",
        "balance-seeded-017", "balance-seeded-018", "balance-seeded-019", "balance-seeded-020",
        "balance-seeded-021", "balance-seeded-022", "balance-seeded-023", "parse-undefined",
        "parse-empty-string", "parse-default-layout", "parse-balance-shown", "parse-balance-hidden",
        "parse-balance-missing", "parse-balance-and-cleared-missing", "parse-only-balance", "parse-only-date",
        "parse-empty-array", "parse-empty-object", "parse-null-text", "parse-garbage-text",
        "parse-truncated-json", "parse-trailing-text", "parse-leading-space", "parse-string-json",
        "parse-number-json", "parse-array-of-numbers", "parse-array-with-null", "parse-array-of-arrays",
        "parse-entry-without-id", "parse-id-not-a-string", "parse-unknown-id", "parse-id-wrong-case",
        "parse-id-padded", "parse-hidden-missing", "parse-hidden-text-true", "parse-hidden-one",
        "parse-hidden-null", "parse-hidden-true-on-date", "parse-payment-and-deposit-hidden",
        "parse-payment-hidden-only", "parse-payment-hidden-deposit-missing",
        "parse-deposit-hidden-payment-missing", "parse-amounts-hidden-reordered", "parse-duplicate-first-wins",
        "parse-duplicate-hidden-first", "parse-duplicate-key-in-entry", "parse-duplicate-hidden-key",
        "parse-proto-key", "parse-extra-fields", "parse-reordered", "parse-reversed-defaults",
        "parse-missing-inserted-by-default-position", "parse-missing-all-before-last",
        "parse-missing-all-after-first", "parse-group-shown", "parse-everything-hidden",
        "parse-everything-shown", "parse-unicode-escape-id", "parse-bom-prefix", "parse-nan-literal",
        "parse-single-quotes", "parse-trailing-comma", "parse-deeply-nested", "parse-large-number-hidden",
        "parse-long-list", "preference-nothing-stored", "preference-legacy-true", "preference-legacy-false",
        "preference-legacy-other-text", "preference-legacy-capitalised", "preference-legacy-empty",
        "preference-view-shown", "preference-view-hidden", "preference-view-shown-legacy-false",
        "preference-view-hidden-legacy-true", "preference-view-shown-legacy-true",
        "preference-view-hidden-legacy-false", "preference-global-shown", "preference-global-hidden",
        "preference-global-shown-legacy-false", "preference-global-hidden-legacy-true",
        "preference-view-hidden-global-shown", "preference-view-shown-global-hidden",
        "preference-view-empty-global-shown", "preference-view-empty-global-hidden-legacy-true",
        "preference-both-empty-legacy-true", "preference-view-garbage-legacy-true",
        "preference-view-empty-array-legacy-true", "preference-global-garbage-legacy-true",
        "preference-view-without-balance-legacy-true", "preference-view-only-balance-shown",
        "preference-view-balance-hidden-by-string", "preference-view-and-global-and-legacy"
    ]

    @Test
    func manifestPartitionsEveryContractCase() throws {
        let cases = try RunningBalancesOracleReplay.cases()
        let manifest = try OracleManifest(
            domain: RunningBalancesOracleReplay.domain,
            manifestName: RunningBalancesOracleReplay.manifestName,
            fileName: RunningBalancesOracleReplay.fileName
        )
        let problems = manifest.partitionProblems(fixtureIDs: cases.ids, replayed: Self.replayedCaseIDs)
        #expect(problems.isEmpty, Comment(rawValue: problems.joined(separator: "\n")))
    }

    @Test(arguments: replayedCaseIDs)
    func replaysRunningBalanceCase(caseID: String) async throws {
        let entry = try RunningBalancesOracleReplay.cases().entry(caseID)
        var comparison = OracleComparison()
        comparison.compare(
            expected: try RunningBalancesOracleReplay.expected(entry),
            actual: try await RunningBalancesOracleReplay.replay(entry)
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
        let mobileReading = take(Self.mobileReadingCases) { $0.path == "isShownMobile" }
        let legacyWrite = take(Self.desktopLegacyWriteCases) {
            Self.isDesktopWrite($0, of: "show-balances-") && $0.expected == "missing"
        }
        let noLayout = take(Self.noSavedLayoutCases) {
            Self.isDesktopWrite($0, of: "transaction-table-columns-") && $0.actual == "missing"
        }
        let extraLayout = take(Self.mobileLayoutWriteCases) {
            ($0.path.hasPrefix("mobileToggleWrites.transaction-table-columns-")
                || $0.path.hasPrefix("storeMobileToggle.transaction-table-columns-")) && $0.expected == "missing"
        }

        #expect(remaining.isEmpty, Comment(rawValue: OracleComparison.report(caseID, remaining)))
        if let mobileReading {
            withKnownIssue("OP-170: the running balance setting follows a saved column layout where mobile web reads show-balances") {
                #expect(mobileReading.isEmpty, Comment(rawValue: OracleComparison.report(caseID, mobileReading)))
            }
        }
        if let legacyWrite {
            withKnownIssue("OP-171: the running balance toggle also writes show-balances, which desktop's column save does not") {
                #expect(legacyWrite.isEmpty, Comment(rawValue: OracleComparison.report(caseID, legacyWrite)))
            }
        }
        if let noLayout {
            withKnownIssue("OP-172: with no saved layout the running balance toggle saves no column layout, unlike desktop") {
                #expect(noLayout.isEmpty, Comment(rawValue: OracleComparison.report(caseID, noLayout)))
            }
        }
        if let extraLayout {
            withKnownIssue("OP-173: with a saved layout the running balance toggle also saves the account's layout, unlike mobile web") {
                #expect(extraLayout.isEmpty, Comment(rawValue: OracleComparison.report(caseID, extraLayout)))
            }
        }
    }

    private static func isDesktopWrite(_ mismatch: ReplayMismatch, of preference: String) -> Bool {
        mismatch.path.hasPrefix("desktopToggleWrites.\(preference)")
            || mismatch.path.hasPrefix("storeDesktopToggle.\(preference)")
    }

    // The cases each registered difference affects (config/parity/known-divergences.json).
    private static let mobileReadingCases: Set<String> = [
        "preference-global-garbage-legacy-true", "preference-global-hidden-legacy-true",
        "preference-global-shown", "preference-global-shown-legacy-false",
        "preference-view-and-global-and-legacy", "preference-view-empty-array-legacy-true",
        "preference-view-empty-global-hidden-legacy-true", "preference-view-empty-global-shown",
        "preference-view-garbage-legacy-true", "preference-view-hidden-legacy-true",
        "preference-view-only-balance-shown", "preference-view-shown", "preference-view-shown-global-hidden",
        "preference-view-shown-legacy-false", "preference-view-without-balance-legacy-true",
    ]
    private static let desktopLegacyWriteCases: Set<String> = [
        "preference-both-empty-legacy-true", "preference-global-garbage-legacy-true",
        "preference-global-hidden", "preference-global-hidden-legacy-true", "preference-global-shown",
        "preference-global-shown-legacy-false", "preference-legacy-capitalised", "preference-legacy-empty",
        "preference-legacy-false", "preference-legacy-other-text", "preference-legacy-true",
        "preference-nothing-stored", "preference-view-and-global-and-legacy",
        "preference-view-balance-hidden-by-string", "preference-view-empty-array-legacy-true",
        "preference-view-empty-global-hidden-legacy-true", "preference-view-empty-global-shown",
        "preference-view-garbage-legacy-true", "preference-view-hidden", "preference-view-hidden-global-shown",
        "preference-view-hidden-legacy-false", "preference-view-hidden-legacy-true",
        "preference-view-only-balance-shown", "preference-view-shown", "preference-view-shown-global-hidden",
        "preference-view-shown-legacy-false", "preference-view-shown-legacy-true",
        "preference-view-without-balance-legacy-true",
    ]
    private static let noSavedLayoutCases: Set<String> = [
        "preference-both-empty-legacy-true", "preference-legacy-capitalised", "preference-legacy-empty",
        "preference-legacy-false", "preference-legacy-other-text", "preference-legacy-true",
        "preference-nothing-stored",
    ]
    private static let mobileLayoutWriteCases: Set<String> = [
        "preference-global-garbage-legacy-true", "preference-global-hidden",
        "preference-global-hidden-legacy-true", "preference-global-shown",
        "preference-global-shown-legacy-false", "preference-view-and-global-and-legacy",
        "preference-view-balance-hidden-by-string", "preference-view-empty-array-legacy-true",
        "preference-view-empty-global-hidden-legacy-true", "preference-view-empty-global-shown",
        "preference-view-garbage-legacy-true", "preference-view-hidden", "preference-view-hidden-global-shown",
        "preference-view-hidden-legacy-false", "preference-view-hidden-legacy-true",
        "preference-view-only-balance-shown", "preference-view-shown", "preference-view-shown-global-hidden",
        "preference-view-shown-legacy-false", "preference-view-shown-legacy-true",
        "preference-view-without-balance-legacy-true",
    ]
}
