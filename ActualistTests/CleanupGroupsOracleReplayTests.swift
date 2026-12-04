import Foundation
import Testing
@testable import Actualist

/// Replays the CleanupGroups oracle contract's orphan cases through the production template apply. The
/// resolve cases are oracle-only: Actualist never creates cleanup groups. The compared fields are
/// documented in `CleanupGroupsOracleReplaySupport.swift` and `scripts/cleanup-groups-parity/README.md`.
@MainActor
struct CleanupGroupsOracleReplayTests {
    /// Read by the `@Test(arguments:)` macro outside the suite's main-actor isolation.
    nonisolated private static let replayedCaseIDs = [
        "none-defined", "referenced-by-live", "referenced-by-two", "shared-reference", "one-category-two-groups",
        "referenced-by-deleted-category", "deleted-and-live-reference", "tombstoned-group-referenced",
        "unknown-group-referenced", "entry-without-group", "empty-group-id", "null-group-id", "empty-array",
        "invalid-json", "empty-text", "invalid-json-with-other-reference", "invalid-json-on-deleted-category",
        "json-object-not-list",
    ]

    private static func cases() throws -> OracleFixtureCases {
        try OracleFixtureCases(domain: CleanupGroupsOracleReplay.domain, fileName: CleanupGroupsOracleReplay.fileName, outputKey: "after")
    }

    @Test(arguments: replayedCaseIDs)
    func replaysCleanupGroupsCase(caseID: String) async throws {
        let entry = try Self.cases().entry(caseID)
        var comparison = OracleComparison()
        comparison.compare(
            expected: try CleanupGroupsOracleReplay.expected(entry),
            actual: try await CleanupGroupsOracleReplay.replay(entry: entry)
        )
        var pool = OracleMismatchPool(caseID: caseID, mismatches: comparison.mismatches)
        let unreadable = pool.take(Self.unreadableDefinitionCases, [#"^failed$"#])
        #expect(pool.remaining.isEmpty, Comment(rawValue: OracleComparison.report(caseID, pool.remaining)))
        if let unreadable {
            withKnownIssue("OP-265: an unreadable cleanup definition keeps every group without an error, where Actual's step fails") {
                #expect(unreadable.isEmpty, Comment(rawValue: OracleComparison.report(caseID, unreadable)))
            }
        }
    }

    private static let unreadableDefinitionCases: Set<String> = ["invalid-json", "empty-text", "invalid-json-with-other-reference"]

    @Test
    func manifestPartitionsEveryContractCase() throws {
        let manifest = try OracleManifest(
            domain: CleanupGroupsOracleReplay.domain,
            manifestName: "cleanup-groups-manifest.json",
            fileName: CleanupGroupsOracleReplay.fileName
        )
        let problems = manifest.partitionProblems(fixtureIDs: try Self.cases().ids, replayed: Self.replayedCaseIDs)
        #expect(problems.isEmpty, Comment(rawValue: problems.joined(separator: "\n")))
    }
}
