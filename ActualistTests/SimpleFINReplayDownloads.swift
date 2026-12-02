import Foundation
@testable import Actualist

/// Where a Bank Sync oracle replay's SimpleFIN download comes from. Every SimpleFIN case can be
/// decoded as Actual's sync server answers it; a case that names a simplefin-server scenario can
/// also be read by the direct client from that scenario's raw bridge answer. Also decides what a
/// replay compares when loot-core failed the account instead of importing.
@MainActor
enum SimpleFINReplayDownloads {
    /// Where a SimpleFIN case's download comes from: the sync server's answer through the server
    /// client, or, for a case that names a simplefin-server scenario, that scenario's raw bridge
    /// answer through the direct client.
    enum Source: Sendable {
        case server
        case direct
    }

    /// The case's download as Actual's sync server answers `/simplefin/transactions`, decoded by
    /// the production server client: a recorded server answer re-keyed to `accountID`, or the case's
    /// rows wrapped the way the server wraps them (the oracle answers loot-core with the same).
    static func server(_ call: [String: Any], accountID: String) throws -> SimpleFINAccountDownload {
        var data: [String: Any]
        if let answer = call["serverAnswer"] as? [String: Any] {
            data = ["errors": [:] as [String: Any]]
            if let entry = answer["entry"], !(entry is NSNull) { data[accountID] = entry }
            if let errors = answer["errors"], !(errors is NSNull) { data["errors"] = [accountID: errors] }
        } else {
            data = [
                accountID: [
                    "transactions": ["all": try OracleJSON.objects(call["transactions"], "call.transactions"), "booked": [], "pending": []],
                    "balances": [],
                    "startingBalance": OracleJSON.int((call["options"] as? [String: Any])?["startingBalance"]) ?? 0,
                ] as [String: Any],
                "errors": [:] as [String: Any],
            ]
        }
        let wrapped = try JSONSerialization.data(withJSONObject: ["status": "ok", "data": data])
        let response = try ActualServerSimpleFINClient.decodeTransactionsResponse(from: wrapped)
        guard let download = response.downloads[accountID] else {
            // loot-core reads an account the server sent nothing for as ACCOUNT_MISSING.
            return SimpleFINAccountDownload(transactions: [], startingBalance: nil, errorType: "ACCOUNT_MISSING", errorCode: "ACCOUNT_MISSING")
        }
        return download
    }

    /// The direct path for a case that names a simplefin-server scenario: that scenario's raw bridge
    /// answer served to the production `SimpleFINBridgeClient`, asked for the case's bridge account
    /// from the start date the server was asked for.
    static func direct(_ call: [String: Any]) async throws -> SimpleFINAccountDownload {
        let options = try OracleJSON.object(call["options"], "options")
        let answer = try OracleJSON.object(call["serverAnswer"], "serverAnswer")
        let bridgeAccountID = try OracleJSON.string(options, "bridgeAccountId")
        let scenario = try SimpleFINServerFixture.load().scenario(try OracleJSON.string(options, "scenario"))
        guard let bridgeAnswer = scenario.bridgeJSONText else {
            throw OracleReplayError.malformedFixture("\(scenario.id) has no JSON bridge answer")
        }
        let endpoint = StubHTTPEndpoint(statusCode: 200, body: bridgeAnswer)
        let today = BankSyncOracleReplay.today
        let client = SimpleFINBridgeClient(
            baseURL: URL(string: "https://bridge.example.com/simplefin")!,
            username: "synthetic-user",
            password: "synthetic-pass",
            session: endpoint.makeSession(),
            now: { today }
        )
        let response = try await client.transactions(accountIDs: [bridgeAccountID], startDates: [try OracleJSON.string(answer, "startDate")])
        guard let download = response.downloads[bridgeAccountID] else {
            throw OracleReplayError.malformedFixture("the direct client returned no download for \(bridgeAccountID)")
        }
        return download
    }

    /// The account error loot-core's simpleFinBatchSync returned for the case, when it failed the
    /// account instead of importing (a server error entry, or an exception while importing).
    static func accountError(_ entry: [String: Any]) -> String? {
        let result = (entry["result"] as? [[String: Any]])?.first?["res"] as? [String: Any]
        return result?["error_code"] as? String
    }

    /// An account loot-core failed: nothing may be imported. Where the error came from the server's
    /// answer (needs attention, missing), the download must carry the same code. An exception inside
    /// loot-core's import has no Actualist code; there Actualist must refuse the plan, which a
    /// per-row problem does.
    static func accountErrorComparison(
        _ accountError: String,
        call: [String: Any],
        download: SimpleFINAccountDownload,
        problemCount: Int
    ) -> BankSyncOracleReplay.Comparison {
        let answer = call["serverAnswer"] as? [String: Any]
        let fromServer = (answer?["errors"] as? [Any])?.isEmpty == false || answer?["entry"] is NSNull
        let refuses = download.hasError || problemCount > 0
        var expected: [String: OracleValue] = ["imports": .string("nothing")]
        var actual: [String: OracleValue] = ["imports": .string(refuses ? "nothing" : "rows")]
        if fromServer {
            expected["error_code"] = .string(accountError)
            actual["error_code"] = download.errorCode.map(OracleValue.string) ?? .null
        }
        return BankSyncOracleReplay.Comparison(expected: .object(expected), actual: .object(actual), candidateMismatches: [])
    }
}
