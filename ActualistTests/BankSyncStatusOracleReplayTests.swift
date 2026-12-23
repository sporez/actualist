import Foundation
import Testing
@testable import Actualist

/// Compares the recorded status and last sync after each reviewed or background
/// download, and the failure reason shown for an already stored status.
@MainActor
struct BankSyncStatusOracleReplayTests {
    typealias IDs = BankSyncStatusOracleCaseIDs
    typealias Replay = BankSyncStatusOracleReplay

    private static let simpleFINRequestFailureCases: Set<String> = [
        "map-sfin-throw-http-401", "map-sfin-throw-http-500", "map-sfin-throw-offline",
        "map-sfin-throw-parse-json", "map-sfin-throw-rejected"
    ]
    private static let enableBankingTimeoutCases: Set<String> = [
        "map-eb-throw-timeout", "life-eb-failure-then-ok"
    ]
    private static let relinkCases: Set<String> = [
        "life-sfin-relink-after-failed", "life-sfin-relink-after-reauth-required",
        "life-sfin-relink-after-attention-required"
    ]

    // Oracle gap: the local save order must preserve the initial ledger even when the credit now matches.
    @Test(arguments: ["simpleFin", "enableBanking"], [false, true])
    func firstSyncAfterTransfer(provider: String, investment: Bool) async throws {
        for order in ["batch-source-first", "batch-destination-first"] {
            var entry = try Replay.fixture().entry(order)
            var accounts = try OracleJSON.objects(entry["accounts"], "accounts")
            let downloads = try OracleJSON.objects(entry["steps"], "steps")
            let response = try OracleJSON.object(downloads[0]["response"], "response")
            var answers: [String: Any] = [:]
            for index in accounts.indices {
                let id = try OracleJSON.string(accounts[index], "id")
                accounts[index]["source"] = provider
                if id == "acct-sfin-b" {
                    accounts[index]["first"] = true
                    accounts[index]["investment"] = investment
                }
                let remote = try OracleJSON.string(accounts[index], "remoteID")
                answers[id] = ["response": try #require(response[remote])]
            }
            entry["accounts"] = accounts
            if provider == "enableBanking" { entry["steps"] = [["op": "sync", "answers": answers]] }
            for path in [Replay.Path.review, .background] {
                let actual = try await Replay.actual(entry, path: path)
                guard case .object(let result) = actual, case .array(let steps) = result["steps"],
                      case .object(let step) = steps.first else {
                    Issue.record("Missing first sync ledger")
                    continue
                }
                let baseline = try Replay.fixture().entry("batch-source-first")
                let expected = try OracleJSON.objects(baseline["results"], "results")
                let ledger = try OracleValue(json: #require(expected[0]["ledger"]))
                #expect(step["ledger"] == ledger, "\(order) \(path)")
            }
        }
    }

    @Test
    func manifestPartitionsEveryContractCase() throws {
        let manifest = try OracleManifest(domain: Replay.domain, manifestName: Replay.manifestName, fileName: Replay.fileName)
        let problems = manifest.partitionProblems(fixtureIDs: try Replay.fixture().ids, replayed: IDs.sync + IDs.display)
        #expect(problems.isEmpty, Comment(rawValue: problems.joined(separator: "\n")))
    }

    @Test(arguments: IDs.sync)
    func syncsTheReviewedRun(caseID: String) async throws {
        try await compare(caseID, path: .review)
    }

    @Test(arguments: IDs.sync)
    func syncsTheBackgroundRun(caseID: String) async throws {
        try await compare(caseID, path: .background)
    }

    @Test(arguments: IDs.display)
    func readsTheStoredStatus(caseID: String) throws {
        try compareDisplay(caseID)
    }

    private func compare(_ caseID: String, path: Replay.Path) async throws {
        let entry = try Replay.fixture().entry(caseID)
        var comparison = OracleComparison()
        let actual = try await Replay.actual(entry, path: path)
        comparison.compare(expected: try Replay.expected(entry), actual: actual)
        if caseID == "batch-destination-first" {
            withKnownIssue("OP-273: a transfer credit is matched even when its account was requested first") {
                #expect(comparison.mismatches.isEmpty)
            }
            // Both orders must produce the same fully linked ledger, including on repeat.
            comparison = OracleComparison()
            comparison.compare(expected: try Replay.expected(Replay.fixture().entry("batch-source-first")), actual: actual)
        }
        let detail = Comment(rawValue: OracleComparison.report(caseID, comparison.mismatches))

        if Self.simpleFINRequestFailureCases.contains(caseID) {
            withKnownIssue("OP-243: a SimpleFIN request failure only reads as a timeout if it timed out") {
                #expect(comparison.mismatches.isEmpty, detail)
            }
        } else if Self.enableBankingTimeoutCases.contains(caseID) {
            withKnownIssue("OP-244: an Enable Banking timeout stays timed-out instead of a generic failure") {
                #expect(comparison.mismatches.isEmpty, detail)
            }
        } else if caseID == "map-eb-throw-http-401" {
            withKnownIssue("OP-245: an Actual sign-in failure preserves the Enable Banking account status") {
                #expect(comparison.mismatches.isEmpty, detail)
            }
        } else if Self.relinkCases.contains(caseID) {
            withKnownIssue("OP-248: relinking keeps the status and last sync until an explicit download") {
                #expect(comparison.mismatches.isEmpty, detail)
            }
        } else if caseID == "life-sfin-empty-error-code-without-rows" {
            withKnownIssue("OP-267: an empty SimpleFIN error does not substitute for an account download") {
                #expect(comparison.mismatches.isEmpty, detail)
            }
        } else {
            #expect(comparison.mismatches.isEmpty, detail)
        }
    }

    private func compareDisplay(_ caseID: String) throws {
        let entry = try Replay.fixture().entry(caseID)
        var comparison = OracleComparison()
        comparison.compare(expected: try Replay.expectedDisplay(entry), actual: try Replay.actualDisplay(entry))
        let detail = Comment(rawValue: OracleComparison.report(caseID, comparison.mismatches))

        if caseID == "display-failed-unlinked" {
            withKnownIssue("OP-251: an unlinked account does not show a stale failure") {
                #expect(comparison.mismatches.isEmpty, detail)
            }
        } else {
            #expect(comparison.mismatches.isEmpty, detail)
        }
    }
}
