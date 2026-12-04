import Foundation
import Testing
@testable import Actualist

/// Replays the BudgetNotes oracle contract through the production note commands and reads. The compared
/// fields are documented in `BudgetNotesOracleReplaySupport.swift` and
/// `scripts/budget-notes-parity/README.md`.
@MainActor
struct BudgetNotesOracleReplayTests {
    /// Read by the `@Test(arguments:)` macro outside the suite's main-actor isolation.
    nonisolated private static let replayedCaseIDs = [
        "write-category-new", "write-category-replace", "write-group-new", "write-account-new",
        "write-month-new", "write-clear-to-empty", "write-whitespace-only", "write-empty-without-row",
        "write-trailing-newline", "write-padded", "write-crlf", "write-unchanged", "write-template-edit",
        "write-template-only-clear", "write-template-line-removed", "write-goal-and-cleanup-kept",
        "write-template-typed", "write-deleted-category", "write-missing-category", "read-no-row",
        "read-empty-text", "read-whitespace", "read-newlines", "read-text", "read-template-only",
        "read-text-and-template",
    ]

    private static func cases() throws -> OracleFixtureCases {
        try OracleFixtureCases(domain: BudgetNotesOracleReplay.domain, fileName: BudgetNotesOracleReplay.fileName, outputKey: "notes")
    }

    @Test(arguments: replayedCaseIDs)
    func replaysBudgetNotesCase(caseID: String) async throws {
        let entry = try Self.cases().entry(caseID)
        var comparison = OracleComparison()
        comparison.compare(
            expected: try BudgetNotesOracleReplay.expected(entry),
            actual: try await BudgetNotesOracleReplay.replay(entry: entry)
        )
        var pool = OracleMismatchPool(caseID: caseID, mismatches: comparison.mismatches)
        let blank = pool.take(Self.blankNoteCases, [#"^notes"#, #"^writes"#])
        let moved = pool.take(Self.movedDirectiveCases, [#"^notes\[\d+\]\.note$"#, #"^writes\[\d+\]\.value$"#])
        let kept = pool.take(Self.keptDirectiveCases, [#"^notes"#, #"^writes"#])
        let deadTarget = pool.take(Self.deadTargetCases, [#"^notes"#, #"^writes"#, #"^outcome$"#])
        let whitespace = pool.take(Self.whitespaceReadCases, [#"^hasNotes$"#])
        let directiveOnly = pool.take(Self.directiveOnlyReadCases, [#"^hasNotes$"#])
        #expect(pool.remaining.isEmpty, Comment(rawValue: OracleComparison.report(caseID, pool.remaining)))
        if let blank {
            withKnownIssue("OP-255: a note cleared to blank is stored as NULL, where Actual stores the text typed") {
                #expect(blank.isEmpty, Comment(rawValue: OracleComparison.report(caseID, blank)))
            }
        }
        if let moved {
            withKnownIssue("OP-256: saving a note moves its template lines after the text, where Actual keeps the text as typed") {
                #expect(moved.isEmpty, Comment(rawValue: OracleComparison.report(caseID, moved)))
            }
        }
        if let kept {
            withKnownIssue("OP-257: a template line can't be removed in the note editor, where Actual's editor deletes it") {
                #expect(kept.isEmpty, Comment(rawValue: OracleComparison.report(caseID, kept)))
            }
        }
        if let deadTarget {
            withKnownIssue("OP-258: a note for a deleted or missing category is refused, where Actual saves it") {
                #expect(deadTarget.isEmpty, Comment(rawValue: OracleComparison.report(caseID, deadTarget)))
            }
        }
        if let whitespace {
            withKnownIssue("OP-259: a note of only spaces or blank lines counts as no note, where Actual shows it as a note") {
                #expect(whitespace.isEmpty, Comment(rawValue: OracleComparison.report(caseID, whitespace)))
            }
        }
        if let directiveOnly {
            withKnownIssue("OP-260: a note of only a template line counts as no note, where Actual shows it as a note") {
                #expect(directiveOnly.isEmpty, Comment(rawValue: OracleComparison.report(caseID, directiveOnly)))
            }
        }
    }

    private static let blankNoteCases: Set<String> = ["write-clear-to-empty", "write-whitespace-only", "write-empty-without-row"]
    private static let movedDirectiveCases: Set<String> = ["write-template-edit", "write-goal-and-cleanup-kept"]
    private static let keptDirectiveCases: Set<String> = ["write-template-line-removed", "write-template-only-clear"]
    private static let deadTargetCases: Set<String> = ["write-deleted-category", "write-missing-category"]
    private static let whitespaceReadCases: Set<String> = ["read-whitespace", "read-newlines"]
    private static let directiveOnlyReadCases: Set<String> = ["read-template-only"]

    @Test
    func manifestPartitionsEveryContractCase() throws {
        let manifest = try OracleManifest(
            domain: BudgetNotesOracleReplay.domain,
            manifestName: "budget-notes-manifest.json",
            fileName: BudgetNotesOracleReplay.fileName
        )
        let problems = manifest.partitionProblems(fixtureIDs: try Self.cases().ids, replayed: Self.replayedCaseIDs)
        #expect(problems.isEmpty, Comment(rawValue: problems.joined(separator: "\n")))
    }
}
