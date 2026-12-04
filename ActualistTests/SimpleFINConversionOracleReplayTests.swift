import Foundation
import Testing
@testable import Actualist

/// `SimpleFINServerConversion` against Actual's own server output: for every `simplefin-server`
/// scenario whose request reached the bridge, the bridge request, the `data` the converter builds
/// from the raw bridge answer, and what `SimpleFINDownloadDecoder` reads from it must be the pinned
/// server's. Sources: `scripts/simplefin-server-parity/README.md`.
struct SimpleFINConversionOracleReplayTests {
    private static let today = Date(timeIntervalSince1970: 1_792_065_600)

    nonisolated static let transactionScenarios = SimpleFINServerOracleReplayTests.transactionScenarios
    nonisolated static let transactionErrorScenarios = SimpleFINServerOracleReplayTests.transactionErrorScenarios
        .filter { !notConverted.contains($0) }
    nonisolated static let accountScenarios = SimpleFINServerOracleReplayTests.accountScenarios
        .filter { !notConverted.contains($0) }

    /// What the converter does not see: the server's own stored credentials and claim, which the
    /// device handles itself, and a connection that failed before the bridge answered.
    nonisolated static let notConverted: Set<String> = [
        "access-key-missing", "access-key-malformed", "access-key-forbidden",
        "bridge-unreachable", "accounts-bridge-unreachable",
        "accounts-claim-forbidden", "accounts-no-token", "accounts-claim-unreachable",
        "accounts-claim-not-a-url", "accounts-claim-returns-garbage",
    ]

    @Test func everyScenarioIsConvertedOrNeverReachesTheBridge() throws {
        let fixture = try SimpleFINServerFixture.load()
        let converted = Self.transactionScenarios + Self.transactionErrorScenarios + Self.accountScenarios
        let status = SimpleFINServerOracleReplayTests.statusScenarios
        let limit = SimpleFINServerOracleReplayTests.redirectLimitScenarios
        #expect(Set(converted).union(status).union(limit).union(Self.notConverted) == Set(fixture.ids))
        for id in Self.notConverted {
            let scenario = try fixture.scenario(id)
            let reached = scenario.bridgeCalls.contains { $0["method"] as? String == "GET" }
            #expect(!reached || scenario.bridgeAccounts?["throws"] != nil, "\(id) has a bridge answer to convert")
        }
    }

    @Test(arguments: transactionScenarios + transactionErrorScenarios)
    func convertsTheBridgeAnswerAsActualsServer(scenarioID: String) throws {
        let fixture = try SimpleFINServerFixture.load()
        let scenario = try fixture.scenario(scenarioID)
        let accounts = zip(scenario.accountIDs, scenario.startDates).map {
            SimpleFINServerConversion.RequestedAccount(id: $0, startDate: $1)
        }
        let converted: BankSyncRawValue
        switch SimpleFINServerConversion.transactionsRequest(accounts, now: Self.today) {
        case .askBridge(let query):
            #expect(Self.pairs(query) == Self.recordedQuery(scenario))
            converted = SimpleFINServerConversion.transactionsData(try Self.bridgeAnswer(scenario), accounts: accounts)
        case .answer(let data):
            #expect(Self.recordedQuery(scenario).isEmpty, "Actual asked the bridge")
            converted = data
        }
        try Self.expectSameData(converted, scenario: scenario)

        // What the shared decoder reads from it is what it reads from the server's answer.
        let decoded = try SimpleFINDownloadDecoder.decodeTransactionsResponse(from: Self.wrapped(converted))
        let recorded = try SimpleFINDownloadDecoder.decodeTransactionsResponse(from: Data(scenario.bodyText.utf8))
        #expect(decoded.downloads == recorded.downloads)
        #expect(decoded.errorCode == recorded.errorCode)
        if recorded.errorCode != "INTERNAL_ERROR" {
            #expect(decoded.errorType == recorded.errorType)
        }
    }

    @Test(arguments: accountScenarios)
    func convertsTheAccountListAsActualsServer(scenarioID: String) throws {
        let fixture = try SimpleFINServerFixture.load()
        let scenario = try fixture.scenario(scenarioID)
        #expect(Self.pairs(SimpleFINServerConversion.accountsQuery) == Self.recordedQuery(scenario))
        let converted = SimpleFINServerConversion.accountsData(try Self.bridgeAnswer(scenario))
        try Self.expectSameData(converted, scenario: scenario)

        let decoded = Result { try SimpleFINDownloadDecoder.decodeAccounts(from: Self.wrapped(converted)) }
        let recorded = Result { try SimpleFINDownloadDecoder.decodeAccounts(from: Data(scenario.bodyText.utf8)) }
        switch (decoded, recorded) {
        case (.success(let decoded), .success(let recorded)):
            #expect(decoded == recorded)
        case (.failure(let decoded), .failure(let recorded)):
            #expect(String(describing: decoded) == String(describing: recorded))
        default:
            Issue.record("decoded \(decoded), recorded \(recorded)")
        }
    }

    // MARK: - Helpers

    private static func pairs(_ query: [URLQueryItem]) -> [[String]] {
        query.map { [$0.name, $0.value ?? ""] }
    }

    private static func recordedQuery(_ scenario: SimpleFINServerFixture.Scenario) -> [[String]] {
        scenario.bridgeCalls.first { $0["method"] as? String == "GET" }?["query"] as? [[String]] ?? []
    }

    /// The bridge's last answer: a redirect scenario lists the redirect first.
    private static func bridgeAnswer(_ scenario: SimpleFINServerFixture.Scenario) throws -> SimpleFINServerConversion.BridgeAnswer {
        let listed = scenario.bridge["accounts"]
        let answer = try OracleJSON.object((listed as? [Any])?.last ?? listed, "\(scenario.id) bridge.accounts")
        let body: Data
        if let text = answer["text"] as? String {
            body = Data(text.utf8)
        } else {
            body = try JSONSerialization.data(withJSONObject: try #require(answer["body"]), options: .fragmentsAllowed)
        }
        return SimpleFINServerConversion.BridgeAnswer(statusCode: OracleJSON.int(answer["status"]) ?? 0, body: body)
    }

    private static func wrapped(_ data: BankSyncRawValue) throws -> Data {
        try JSONEncoder().encode(["status": BankSyncRawValue.string("ok"), "data": data])
    }

    /// Value for value, keys in any order, booleans distinct from numbers. Actual's exception text
    /// in `INTERNAL_ERROR` is engine text, so its `error_type` is not compared.
    private static func expectSameData(_ converted: BankSyncRawValue, scenario: SimpleFINServerFixture.Scenario) throws {
        var expected = try #require(scenario.data)
        var actual = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(converted)) as? [String: Any]
        )
        if expected["error_code"] as? String == "INTERNAL_ERROR" {
            expected["error_type"] = nil
            actual["error_type"] = nil
        }
        let canonical = { (object: [String: Any]) throws -> String in
            String(decoding: try JSONSerialization.data(withJSONObject: object, options: .sortedKeys), as: UTF8.self)
        }
        #expect(try canonical(actual) == canonical(expected), Comment(rawValue: scenario.id))
    }
}
