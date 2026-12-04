import Foundation
import Testing
@testable import Actualist

/// Replays the sync timestamp contract: what Actual's `Timestamp` class and its sync server's
/// timestamp check do, against `SyncTimestamp`, `HybridLogicalClock` and `MerkleHash`.
/// Sources, cases and limits: `scripts/sync-timestamp-parity/README.md`.
struct SyncTimestampOracleReplayTests {
    typealias IDs = SyncTimestampOracleCaseIDs
    typealias Replay = SyncTimestampOracleReplay

    // MARK: Registered differences. Each set is the cases one difference accounts for; a listed case
    // always runs its known-issue block, so a difference that stops occurring fails until its marker
    // and registry entry go.

    /// Actual reads a node of any characters up to 16; Actualist only letters and digits, at least one.
    private static let nodeTextCases: Set<String> = [
        "parse-node-empty", "parse-node-underscore", "parse-node-space", "parse-node-leading-space",
        "parse-node-dot", "parse-node-colon", "parse-node-accented", "parse-node-emoji", "parse-node-newline",
        "parse-node-sixteen-punctuation", "clock-recv-text-node-with-underscore",
        "server-lenient-node-underscore", "server-lenient-node-empty",
    ]
    /// Actual reads the counter with `parseInt(text, 16)`; Actualist needs exactly four hex digits.
    private static let counterTextCases: Set<String> = [
        "parse-counter-one-digit", "parse-counter-two-digits", "parse-counter-three-digits",
        "parse-counter-five-digits-in-range", "parse-counter-trailing-junk", "parse-counter-hex-prefix",
        "parse-counter-plus-sign", "parse-counter-leading-space", "parse-counter-trailing-space",
        "clock-recv-text-short-counter", "server-lenient-short-counter",
    ]
    /// Actual reads the wall time with `Date.parse`; Actualist needs the 24-character form.
    private static let wallTextCases: Set<String> = [
        "parse-wall-no-millis", "parse-wall-two-digit-millis", "parse-wall-one-digit-millis",
        "parse-wall-four-digit-millis", "parse-wall-no-zone-letter", "parse-wall-lowercase-zone-letter",
        "parse-wall-lowercase-t", "parse-wall-space-separator", "parse-wall-date-only",
        "parse-wall-offset-compact", "parse-wall-offset-colon", "parse-wall-no-seconds",
        "parse-year-extended-positive", "clock-recv-text-date-only-wall-time", "server-lenient-date-only",
        "server-lenient-no-millis",
    ]
    /// Actual rolls a date that does not exist forward; Actualist refuses it.
    private static let rolloverCases: Set<String> = [
        "parse-april-31", "parse-february-30", "parse-february-29-common-year",
        "parse-february-29-century-common-year", "parse-hour-24-midnight",
    ]
    private static let nodeCaseCases: Set<String> = ["clock-node-uppercase"]
    private static let nodePaddingCases: Set<String> = [
        "clock-node-short", "clock-node-one-character", "clock-node-empty",
    ]
    private static let receiveOverflowCases: Set<String> = [
        "clock-recv-counter-ffff-in-the-future", "clock-recv-counter-ffff-at-wall-clock",
        "clock-recv-batch-counter-ffff-latest", "clock-recv-overflow-leaves-clock-unchanged",
    ]
    private static let receiveCounterCases: Set<String> = [
        "clock-recv-then-send-future-message", "clock-recv-then-send-older-message",
        "clock-recv-then-send-equal-millis-higher-counter", "clock-recv-then-send-equal-millis-lower-counter",
        "clock-recv-then-send-message-older-than-clock", "clock-recv-then-send-local-clock-ahead",
        "clock-recv-then-send-twice",
    ]

    @Test
    func manifestPartitionsEveryContractCase() throws {
        let manifest = try OracleManifest(
            domain: Replay.domain, manifestName: Replay.manifestName, fileName: Replay.fileName
        )
        let replayed = IDs.parse + IDs.order + IDs.since + IDs.clientIDs + IDs.clocks + IDs.servers
        let problems = manifest.partitionProblems(fixtureIDs: try Replay.contractIDs(), replayed: replayed)
        #expect(problems.isEmpty, Comment(rawValue: problems.joined(separator: "\n")))
    }

    @Test
    func zeroAndMaximumConstantsMatchActual() throws {
        let constants = try Replay.constants()
        #expect(SyncTimestamp.zeroString == (constants["zero"] as? String))
        let maximum = try #require(constants["max"] as? String)
        #expect(SyncTimestamp.parse(maximum).map(MerkleHash.canonical) == maximum)
    }

    @Test(arguments: IDs.parse)
    func replaysParseCase(caseID: String) throws {
        let record = try Replay.record("parse", id: caseID)
        var comparison = OracleComparison()
        comparison.compare(
            expected: try Replay.expectedParse(record),
            actual: Replay.actualParse(try OracleJSON.string(record, "input"))
        )
        var remaining = comparison.mismatches
        func take(_ cases: Set<String>) -> [ReplayMismatch]? {
            guard cases.contains(caseID) else { return nil }
            defer { remaining = [] }
            return remaining
        }
        let nodeText = take(Self.nodeTextCases)
        let counterText = take(Self.counterTextCases)
        let wallText = take(Self.wallTextCases)
        let rollover = take(Self.rolloverCases)

        #expect(remaining.isEmpty, Comment(rawValue: OracleComparison.report(caseID, remaining)))
        if let nodeText {
            withKnownIssue("OP-228: a node with characters other than letters and digits parses, where Actualist refuses it") {
                #expect(nodeText.isEmpty, Comment(rawValue: OracleComparison.report(caseID, nodeText)))
            }
        }
        if let counterText {
            withKnownIssue("OP-229: a counter that is not four hex digits parses, where Actualist refuses it") {
                #expect(counterText.isEmpty, Comment(rawValue: OracleComparison.report(caseID, counterText)))
            }
        }
        if let wallText {
            withKnownIssue("OP-230: a wall time not spelled yyyy-MM-ddTHH:mm:ss.SSSZ parses, where Actualist refuses it") {
                #expect(wallText.isEmpty, Comment(rawValue: OracleComparison.report(caseID, wallText)))
            }
        }
        if let rollover {
            withKnownIssue("OP-231: a calendar date that does not exist parses and rolls forward, where Actualist refuses it") {
                #expect(rollover.isEmpty, Comment(rawValue: OracleComparison.report(caseID, rollover)))
            }
        }
    }

    @Test(arguments: IDs.order)
    func replaysOrderCase(caseID: String) throws {
        let record = try Replay.record("order", id: caseID)
        let actual = Replay.actualOrder(
            left: try OracleJSON.string(record, "left"), right: try OracleJSON.string(record, "right")
        )
        #expect(actual == (record["result"] as? String), "\(caseID)")
    }

    @Test(arguments: IDs.since)
    func replaysSinceCase(caseID: String) throws {
        let record = try Replay.record("since", id: caseID)
        #expect(try Replay.actualSince(record) == (record["result"] as? String), "\(caseID)")
    }

    @Test(arguments: IDs.clientIDs)
    func replaysClientIDCase(caseID: String) throws {
        let record = try Replay.record("clientIDs", id: caseID)
        let uuid = try #require(UUID(uuidString: try OracleJSON.string(record, "uuid")))
        #expect(HybridLogicalClock.makeClientID(uuid: uuid) == (record["result"] as? String), "\(caseID)")
    }

    @Test(arguments: IDs.clocks)
    func replaysClockCase(caseID: String) throws {
        let record = try Replay.record("clocks", id: caseID)
        let ops = try OracleJSON.objects(record["ops"], "ops")
        let results = try OracleJSON.objects(record["results"], "results")
        let expected = OracleValue.array(try zip(ops, results).map { try Replay.expectedClockToken($0, $1) })
        var comparison = OracleComparison()
        comparison.compare(expected: expected, actual: try Replay.actualClockTokens(record))
        var remaining = comparison.mismatches
        func take(_ cases: Set<String>) -> [ReplayMismatch]? {
            guard cases.contains(caseID) else { return nil }
            defer { remaining = [] }
            return remaining
        }
        let nodeText = take(Self.nodeTextCases)
        let counterText = take(Self.counterTextCases)
        let wallText = take(Self.wallTextCases)
        let nodeCase = take(Self.nodeCaseCases)
        let nodePadding = take(Self.nodePaddingCases)
        let receiveOverflow = take(Self.receiveOverflowCases)
        let receiveCounter = take(Self.receiveCounterCases)

        #expect(remaining.isEmpty, Comment(rawValue: OracleComparison.report(caseID, remaining)))
        if let nodeText {
            withKnownIssue("OP-228: a node with characters other than letters and digits parses, where Actualist refuses it") {
                #expect(nodeText.isEmpty, Comment(rawValue: OracleComparison.report(caseID, nodeText)))
            }
        }
        if let counterText {
            withKnownIssue("OP-229: a counter that is not four hex digits parses, where Actualist refuses it") {
                #expect(counterText.isEmpty, Comment(rawValue: OracleComparison.report(caseID, counterText)))
            }
        }
        if let wallText {
            withKnownIssue("OP-230: a wall time not spelled yyyy-MM-ddTHH:mm:ss.SSSZ parses, where Actualist refuses it") {
                #expect(wallText.isEmpty, Comment(rawValue: OracleComparison.report(caseID, wallText)))
            }
        }
        if let nodeCase {
            withKnownIssue("OP-232: the clock lower-cases its node, where Actual keeps the node's case") {
                #expect(nodeCase.isEmpty, Comment(rawValue: OracleComparison.report(caseID, nodeCase)))
            }
        }
        if let nodePadding {
            withKnownIssue("OP-233: a node shorter than 16 characters is written as it is, where Actual pads it with zeros") {
                #expect(nodePadding.isEmpty, Comment(rawValue: OracleComparison.report(caseID, nodePadding)))
            }
        }
        if let receiveOverflow {
            withKnownIssue("OP-234: a remote message whose counter would pass FFFF is accepted, where Actual refuses it") {
                #expect(receiveOverflow.isEmpty, Comment(rawValue: OracleComparison.report(caseID, receiveOverflow)))
            }
        }
        if let receiveCounter {
            withKnownIssue("OP-235: the write after a receive is one counter lower, where Actual's receive already advanced the clock") {
                #expect(receiveCounter.isEmpty, Comment(rawValue: OracleComparison.report(caseID, receiveCounter)))
            }
        }
    }

    @Test(arguments: IDs.servers)
    func replaysServerCase(caseID: String) throws {
        let record = try Replay.record("servers", id: caseID)
        var comparison = OracleComparison()
        comparison.compare(expected: try Replay.expectedServerTokens(record), actual: try Replay.actualServerTokens(record))
        var remaining = comparison.mismatches
        func take(_ cases: Set<String>) -> [ReplayMismatch]? {
            guard cases.contains(caseID) else { return nil }
            defer { remaining = [] }
            return remaining
        }
        let nodeText = take(Self.nodeTextCases)
        let counterText = take(Self.counterTextCases)
        let wallText = take(Self.wallTextCases)

        #expect(remaining.isEmpty, Comment(rawValue: OracleComparison.report(caseID, remaining)))
        if let nodeText {
            withKnownIssue("OP-228: a node with characters other than letters and digits parses, where Actualist refuses it") {
                #expect(nodeText.isEmpty, Comment(rawValue: OracleComparison.report(caseID, nodeText)))
            }
        }
        if let counterText {
            withKnownIssue("OP-229: a counter that is not four hex digits parses, where Actualist refuses it") {
                #expect(counterText.isEmpty, Comment(rawValue: OracleComparison.report(caseID, counterText)))
            }
        }
        if let wallText {
            withKnownIssue("OP-230: a wall time not spelled yyyy-MM-ddTHH:mm:ss.SSSZ parses, where Actualist refuses it") {
                #expect(wallText.isEmpty, Comment(rawValue: OracleComparison.report(caseID, wallText)))
            }
        }
    }
}
