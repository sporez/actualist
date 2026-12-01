import Foundation
import Testing
@testable import Actualist

/// Replays the split Distribute contract: each case's splits go through
/// `TransactionSplitEditorState.autoDistribute`, the split editor's Fill Remaining, and the
/// resulting amounts are compared with what Actual's TransactionTable saved when its Distribute
/// button was pressed. Sources and cases: `scripts/split-distribute-parity/README.md`.
@MainActor
struct SplitDistributeOracleReplayTests {
    nonisolated private static let namedCaseIDs = [
        "empty-one-of-two",
        "empty-two-even",
        "empty-three-odd-cents-deposit",
        "empty-three-odd-cents-payment",
        "empty-between-entered",
        "empty-remainder-opposite-sign",
        "empty-more-splits-than-cents-payment",
        "empty-more-splits-than-cents-deposit",
        "empty-deposit-with-entered",
        "empty-six",
        "empty-with-cancelling-entered",
        "proportional-two-even",
        "proportional-unequal",
        "proportional-rounding-deposit",
        "proportional-rounding-payment",
        "proportional-shrink",
        "proportional-mixed-sign",
        "proportional-mixed-sign-rounding",
        "proportional-single-split",
        "proportional-float-below-integer",
        "proportional-float-below-integer-payment",
        "proportional-seven-one-cent",
        "proportional-large",
        "proportional-one-cent-off",
        "cancelling-two",
        "cancelling-three",
    ]
    /// `SEEDED_CASE_COUNT` in `cases.mjs`.
    nonisolated private static let seededCaseCount = 200
    /// Read by the `@Test(arguments:)` macro outside the suite's main-actor isolation.
    nonisolated private static let caseIDs = namedCaseIDs
        + (0..<seededCaseCount).map { String(format: "seeded-%03d", $0) }
    /// Splits that cancel out with none empty: Actual's proportional branch divides by their zero
    /// total and its rounding loop never ends, so the click never returns.
    nonisolated private static let nonTerminatingCaseIDs: Set<String> = ["cancelling-two", "cancelling-three"]

    private static let fileName = "split-distribute-contract.json"

    @Test(arguments: caseIDs)
    func replaysDistributeCase(caseID: String) throws {
        let entry = try Self.entry(caseID)
        let parent = try #require(OracleJSON.int(entry["parent"]))
        let children = try #require((entry["children"] as? [Any])?.compactMap(OracleJSON.int))

        var state = TransactionSplitEditorState()
        state.replaceChildren(children.enumerated().map { index, amount in
            TransactionSplitEditorRow(
                id: "split-\(index)",
                transactionID: nil,
                amountMinorUnits: amount,
                categoryID: nil,
                categoryName: nil,
                payeeID: nil,
                payeeName: nil,
                notes: nil,
                isTransfer: false
            )
        })
        try state.autoDistribute(parentSignedAmount: parent)
        let actual = state.splitRows.map(\.amountMinorUnits)

        let outcome = try OracleJSON.string(entry, "outcome")
        guard outcome == "distributed" else {
            #expect(outcome == "nonTerminating", "\(caseID): unknown outcome \(outcome)")
            withKnownIssue("OP-130: Distribute on splits that cancel out never returns in Actual") {
                #expect(outcome == "distributed", "\(caseID): Actual never returns, Actualist \(actual)")
            }
            return
        }
        let expected = try #require((entry["amounts"] as? [Any])?.compactMap(OracleJSON.int))
        #expect(actual == expected, "\(caseID): parent \(parent), splits \(children); Actual \(expected), Actualist \(actual)")
    }

    /// Every fixture case is replayed, and the cases where Actual never returns are the
    /// registered ones.
    @Test func partitionsEveryFixtureCase() throws {
        let cases = try Self.cases()
        #expect(cases.compactMap { $0["id"] as? String } == Self.caseIDs)
        let stalled = Set(cases.filter { $0["outcome"] as? String == "nonTerminating" }.compactMap { $0["id"] as? String })
        #expect(stalled == Self.nonTerminatingCaseIDs)
    }

    private static func cases() throws -> [[String: Any]] {
        let url = try ParityOraclePin.fixtureURL("SplitDistribute").appending(path: fileName)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw OracleReplayError.missingFixture(url.path)
        }
        let contract = try OracleJSON.object(OracleJSONFileCache.jsonObject(at: url), fileName)
        return try OracleJSON.objects(contract["cases"], "cases")
    }

    private static func entry(_ caseID: String) throws -> [String: Any] {
        guard let entry = try cases().first(where: { $0["id"] as? String == caseID }) else {
            throw OracleReplayError.unknownCase(caseID)
        }
        return entry
    }
}
