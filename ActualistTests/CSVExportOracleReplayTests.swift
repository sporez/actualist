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

    // Cases each registered difference takes. Read by the `@Test(arguments:)` macro's isolation, so nonisolated.
    nonisolated private static let emptyFileCases: Set<String> = [
        "account-empty", "account-only-deleted-rows", "split-child-without-parent-id",
    ]
    nonisolated private static let reorderedSplitCases: Set<String> = [
        "split-child-before-parent", "split-child-between-other-rows", "split-two-families", "order-seeded-00",
        "order-seeded-04", "order-seeded-06", "order-seeded-08",
    ]

    @Test(arguments: replayedCaseIDs)
    func replaysCSVExportCase(caseID: String) async throws {
        let cases = try CSVExportOracleReplay.cases()
        let entry = try cases.entry(caseID)
        let replayed = try await CSVExportOracleReplay.replay(entry, world: cases.syntheticData)
        var comparison = OracleComparison()
        comparison.compare(expected: try CSVExportOracleReplay.expected(entry), actual: replayed.value)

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
        let byteOrderMark = take(Set(Self.replayedCaseIDs), [#"^byteOrderMark$"#])
        let emptyFile = take(Self.emptyFileCases, [#"^header$"#, #"^recordSeparator$"#, #"^endsWithNewline$"#])
        let precision = take(["amounts-near-js-limit"], [#"^rows\[\d+\]\.Amount$"#])
        let deletedGroup = take(["category-in-deleted-group"], [#"^rows\[0\]\.Category_Group$"#])
        let reordered = take(Self.reorderedSplitCases, [#"^rows\[\d+\]\.\w+$"#, #"^quotedColumns\[\d+\](\[\d+\])?$"#])
        let orphan = take(["split-orphan-child-of-deleted-parent"], [#"^rows$"#, #"^quotedColumns$"#])
        let noChildren = take(["split-parent-no-children"], [#"^rows\[0\]\.Notes$"#])

        #expect(remaining.isEmpty, Comment(rawValue: OracleComparison.report(caseID, remaining)))
        if Self.reorderedSplitCases.contains(caseID) {
            // A reordering moves rows; it must not change, add or lose one, or a quoted cell.
            let expectedRows = try CSVExportOracleReplay.expectedUnorderedRows(entry)
            #expect(replayed.unorderedRows == expectedRows, "\(caseID): the rows differ beyond their order")
        }
        if let byteOrderMark {
            withKnownIssue("OP-196: the file starts with no byte order mark, where Actual's export starts with one") {
                #expect(byteOrderMark.isEmpty, Comment(rawValue: OracleComparison.report(caseID, byteOrderMark)))
            }
        }
        if let emptyFile {
            withKnownIssue("OP-197: an export with no rows holds the header line, where Actual's holds nothing but the byte order mark") {
                #expect(emptyFile.isEmpty, Comment(rawValue: OracleComparison.report(caseID, emptyFile)))
            }
        }
        if let precision {
            withKnownIssue("OP-198: an amount near 90 trillion keeps every cent, where Actual rounds it through a JavaScript number") {
                #expect(precision.isEmpty, Comment(rawValue: OracleComparison.report(caseID, precision)))
            }
        }
        if let deletedGroup {
            withKnownIssue("OP-199: a category in a deleted group still names that group, where Actual leaves the group empty") {
                #expect(deletedGroup.isEmpty, Comment(rawValue: OracleComparison.report(caseID, deletedGroup)))
            }
        }
        if let reordered {
            withKnownIssue("OP-200: a split's parent and children stay together, where Actual orders every row by its own sort order") {
                #expect(reordered.isEmpty, Comment(rawValue: OracleComparison.report(caseID, reordered)))
            }
        }
        if let orphan {
            withKnownIssue("OP-201: a child whose parent is deleted is not exported, where Actual exports it as split 1 of 1") {
                #expect(orphan.isEmpty, Comment(rawValue: OracleComparison.report(caseID, orphan)))
            }
        }
        if let noChildren {
            withKnownIssue("OP-202: a split parent with no children says SPLIT INTO 0, where Actual says SPLIT INTO undefined") {
                #expect(noChildren.isEmpty, Comment(rawValue: OracleComparison.report(caseID, noChildren)))
            }
        }
    }
}
