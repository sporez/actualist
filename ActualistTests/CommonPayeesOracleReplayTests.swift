import Foundation
import Testing
@testable import Actualist

/// Replays the CommonPayees oracle contract through the production payee picker order. The compared
/// fields are documented in `CommonPayeesOracleReplaySupport.swift` and
/// `scripts/common-payees-parity/README.md`.
@MainActor
struct CommonPayeesOracleReplayTests {
    /// Read by the `@Test(arguments:)` macro outside the suite's main-actor isolation.
    nonisolated private static let replayedCaseIDs = [
        "single-payee", "no-transactions", "frequency-order", "tie-by-name", "tie-id-against-name",
        "tie-case-only", "window-boundary", "window-count-only-recent", "limit-ten", "limit-tie-at-edge",
        "transfer-payee", "empty-name", "deleted-payee", "deleted-transactions", "merged-payee",
        "split-transaction", "offbudget-and-closed", "future-dated", "no-payee-transactions",
    ]

    private static func cases() throws -> OracleFixtureCases {
        try OracleFixtureCases(
            domain: CommonPayeesOracleReplay.domain, fileName: CommonPayeesOracleReplay.fileName, outputKey: "common"
        )
    }

    @Test(arguments: replayedCaseIDs)
    func replaysCommonPayeesCase(caseID: String) async throws {
        let entry = try Self.cases().entry(caseID)
        var comparison = OracleComparison()
        comparison.compare(
            expected: try CommonPayeesOracleReplay.expected(entry),
            actual: try await CommonPayeesOracleReplay.replay(entry: entry)
        )
        var pool = OracleMismatchPool(caseID: caseID, mismatches: comparison.mismatches)
        let tieOrder = pool.take(Self.tieOrderCases, [#"^order\[\d+\]$"#])
        let transferRank = pool.take(Self.transferRankCases, [#"^order\[\d+\]$"#])
        #expect(pool.remaining.isEmpty, Comment(rawValue: OracleComparison.report(caseID, pool.remaining)))
        if let tieOrder {
            withKnownIssue("OP-253: payees with equal recent use are ordered by id, where Actual orders them by name") {
                #expect(tieOrder.isEmpty, Comment(rawValue: OracleComparison.report(caseID, tieOrder)))
            }
        }
        if let transferRank {
            withKnownIssue("OP-254: a transfer payee is listed after every other payee, where Actual ranks it by its recent use") {
                #expect(transferRank.isEmpty, Comment(rawValue: OracleComparison.report(caseID, transferRank)))
            }
        }
    }

    private static let tieOrderCases: Set<String> = ["tie-by-name", "tie-id-against-name", "limit-tie-at-edge"]
    private static let transferRankCases: Set<String> = ["transfer-payee"]

    @Test
    func manifestPartitionsEveryContractCase() throws {
        let manifest = try OracleManifest(
            domain: CommonPayeesOracleReplay.domain,
            manifestName: "common-payees-manifest.json",
            fileName: CommonPayeesOracleReplay.fileName
        )
        let problems = manifest.partitionProblems(fixtureIDs: try Self.cases().ids, replayed: Self.replayedCaseIDs)
        #expect(problems.isEmpty, Comment(rawValue: problems.joined(separator: "\n")))
    }
}
