import Foundation
import Testing
@testable import Actualist

/// Replays the CSV export contract: the file Actual's account export writes for each case against the
/// file the Export CSV sheet writes for the same rows. See `CSVExportOracleReplay`.
@MainActor
struct CSVExportOracleReplayTests {
    /// Read by the `@Test(arguments:)` macro outside the suite's main-actor isolation.
    nonisolated private static let replayedCaseIDs = [
        "plain-single", "plain-same-day-sort-order", "plain-dates-descending", "amounts-signs-and-places",
        "amounts-large", "amounts-near-js-limit", "amounts-null", "cleared-states", "notes-null-and-empty",
        "notes-quoting", "notes-formula-triggers", "notes-unicode", "notes-long", "payee-plain",
        "payee-formula-triggers", "payee-quoting-and-unicode", "payee-deleted-and-missing", "payee-merged",
        "payee-imported-only", "category-plain", "category-formula-triggers", "category-quoting-and-unicode",
        "category-deleted-with-transfer", "category-deleted-without-transfer", "category-in-deleted-group",
        "category-hidden", "split-two-children", "split-three-children", "split-null-notes", "split-formula-notes",
        "split-unbalanced", "split-transfer-child", "split-reconciled-and-cleared", "split-single-child",
        "split-two-families", "split-children-order-by-sort-order", "split-children-tied-sort-order",
        "split-child-between-other-rows", "split-child-before-parent", "split-parent-stored-category",
        "split-parent-no-children", "split-deleted-child", "split-orphan-child-of-deleted-parent",
        "split-child-without-parent-id", "split-child-other-date", "transfer-between-accounts",
        "transfer-from-other-account", "transfer-to-off-budget", "transfer-to-deleted-account",
        "transfer-leg-with-category", "account-off-budget", "account-closed", "account-formula-name",
        "account-unicode-name", "account-quoting-name", "account-other-rows-excluded", "account-empty",
        "account-only-deleted-rows", "account-deleted-rows-excluded", "dates-edge-days",
        "order-starting-balance-flag", "order-null-and-fractional-sort-order", "order-id-ties", "order-seeded-00",
        "order-seeded-01", "order-seeded-02", "order-seeded-03", "order-seeded-04", "order-seeded-05",
        "order-seeded-06", "order-seeded-07", "order-seeded-08", "order-seeded-09", "schedule-linked",
        "currency-zero-decimal", "preferences-format-ignored", "realistic-month",
    ]

    @Test
    func manifestPartitionsEveryContractCase() throws {
        let cases = try CSVExportOracleReplay.cases()
        let manifest = try OracleManifest(
            domain: CSVExportOracleReplay.domain,
            manifestName: CSVExportOracleReplay.manifestName,
            fileName: CSVExportOracleReplay.fileName
        )
        let problems = manifest.partitionProblems(fixtureIDs: cases.ids, replayed: Self.replayedCaseIDs)
        #expect(problems.isEmpty, Comment(rawValue: problems.joined(separator: "\n")))
    }

    /// The replay reads Actualist's file with `CSVExportOracleText`. Held to Actual's own csv-parse on
    /// Actual's files, it must read every recorded file into the same cells.
    @Test
    func textParserReadsEveryRecordedFileLikeActualsReader() throws {
        let cases = try CSVExportOracleReplay.cases()
        for caseID in cases.ids.sorted() {
            let entry = try cases.entry(caseID)
            let records = try OracleJSON.objects(try OracleJSON.object(entry["expected"], "expected")["records"], "records")
            var comparison = OracleComparison()
            comparison.compare(
                expected: .array(try records.map { try OracleValue(json: $0) }),
                actual: try CSVExportOracleReplay.parserRows(entry)
            )
            #expect(comparison.mismatches.isEmpty, Comment(rawValue: OracleComparison.report(caseID, comparison.mismatches)))
        }
    }

    @Test(arguments: replayedCaseIDs)
    func replaysCSVExportCase(caseID: String) async throws {
        let cases = try CSVExportOracleReplay.cases()
        let entry = try cases.entry(caseID)
        let replayed = try await CSVExportOracleReplay.replay(entry, world: cases.syntheticData)
        var comparison = OracleComparison()
        comparison.compare(expected: try CSVExportOracleReplay.expected(entry), actual: replayed)
        var pool = OracleMismatchPool(caseID: caseID, mismatches: comparison.mismatches)
        let precision = pool.take(["amounts-near-js-limit"], [#"^rows\[\d+\]\.Amount$"#])
        #expect(pool.remaining.isEmpty, Comment(rawValue: OracleComparison.report(caseID, pool.remaining)))
        if let precision {
            withKnownIssue("OP-198: an amount near 90 trillion keeps every cent, where Actual rounds it through a JavaScript number") {
                #expect(precision.isEmpty, Comment(rawValue: OracleComparison.report(caseID, precision)))
            }
        }
    }
}
