import Foundation
@testable import Actualist

/// Replays the sync timestamp contract (`scripts/sync-timestamp-parity/README.md`): Actual's
/// `Timestamp` class and its sync server's timestamp check, run against `SyncTimestamp`,
/// `HybridLogicalClock` and `MerkleHash`. Every function here is pure; no database is involved.
enum SyncTimestampOracleReplay {
    static let domain = "SyncTimestamp"
    static let fileName = "sync-timestamp-contract.json"
    static let manifestName = "sync-timestamp-manifest.json"

    // MARK: Fixture

    static func contract() throws -> [String: Any] {
        let url = try ParityOraclePin.fixtureURL(domain).appending(path: fileName)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw OracleReplayError.missingFixture(url.path)
        }
        return try OracleJSON.object(OracleJSONFileCache.jsonObject(at: url), fileName)
    }

    static func record(_ family: String, id: String) throws -> [String: Any] {
        let records = try OracleJSON.objects(contract()[family], family)
        guard let record = records.first(where: { $0["id"] as? String == id }) else {
            throw OracleReplayError.unknownCase(id)
        }
        return record
    }

    static func constants() throws -> [String: Any] {
        try OracleJSON.object(contract()["constants"], "constants")
    }

    /// Every case id the contract records.
    static func contractIDs() throws -> Set<String> {
        var ids = Set<String>()
        for family in ["parse", "nonString", "order", "since", "clientIDs", "clocks", "servers"] {
            for record in try OracleJSON.objects(contract()[family], family) {
                ids.insert(try OracleJSON.string(record, "id"))
            }
        }
        return ids
    }

    static func date(milliseconds: Int64) -> Date {
        Date(timeIntervalSince1970: Double(milliseconds) / 1_000)
    }

    // MARK: Parse

    /// What `Timestamp.parse` returned: its fields and canonical text, or nothing.
    static func expectedParse(_ record: [String: Any]) throws -> OracleValue {
        guard let parsed = record["parsed"] as? [String: Any] else {
            return .object(["accepted": .string("no")])
        }
        return .object([
            "accepted": .string("yes"),
            "millis": .number(Double(OracleJSON.int(parsed["millis"]) ?? -1)),
            "counter": .number(Double(OracleJSON.int(parsed["counter"]) ?? -1)),
            "node": .string(try OracleJSON.string(parsed, "node")),
            "text": .string(try OracleJSON.string(parsed, "text")),
            "hash": .number(Double(OracleJSON.int(parsed["hash"]) ?? -1)),
        ])
    }

    static func actualParse(_ input: String) -> OracleValue {
        guard let parsed = SyncTimestamp.parse(input) else {
            return .object(["accepted": .string("no")])
        }
        return .object([
            "accepted": .string("yes"),
            "millis": .number(Double(parsed.milliseconds)),
            "counter": .number(Double(parsed.counter)),
            "node": .string(parsed.node),
            "text": .string(MerkleHash.canonical(parsed)),
            // The merkle inserts `timestamp.hash() | 0`; JS reads that murmur value as unsigned.
            "hash": .number(Double(UInt32(bitPattern: MerkleHash.hash(of: parsed)))),
        ])
    }

    // MARK: Order

    static func actualOrder(left: String, right: String) -> String? {
        guard let left = SyncTimestamp.parse(left), let right = SyncTimestamp.parse(right) else { return nil }
        let leftText = MerkleHash.canonical(left)
        let rightText = MerkleHash.canonical(right)
        return leftText < rightText ? "less" : leftText > rightText ? "greater" : "equal"
    }

    // MARK: Since

    static func actualSince(_ record: [String: Any]) throws -> String {
        let now = date(milliseconds: Int64(OracleJSON.int(record["now"]) ?? 0))
        switch try OracleJSON.string(record, "stored") {
        case "far-future":
            return SyncTimestamp.clampedSince(storedMaximum: "9999-12-31T23:59:59.999Z-FFFF-FFFFFFFFFFFFFFFF", now: now)
        case "none":
            return SyncTimestamp.clampedSince(storedMaximum: nil, now: now)
        case let other:
            throw OracleReplayError.malformedFixture("unknown stored kind \(other)")
        }
    }

    // MARK: Clocks

    /// The comparable result of one clock operation. A send is its timestamp or the refusal; a
    /// receive is `ok` or the refusal, because Actualist has no counterpart for what `recv` returns.
    static func expectedClockToken(_ op: [String: Any], _ result: [String: Any]) throws -> OracleValue {
        if op["op"] as? String == "send", OracleJSON.int(op["repeat"]) ?? 1 > 1 {
            return .object([
                "ok": .number(Double(OracleJSON.int(result["ok"]) ?? -1)),
                "first": result["first"].flatMap { $0 as? String }.map(OracleValue.string) ?? .null,
                "last": result["last"].flatMap { $0 as? String }.map(OracleValue.string) ?? .null,
                "error": result["error"].flatMap { $0 as? String }.map(OracleValue.string) ?? .null,
            ])
        }
        if let error = result["error"] as? String {
            return .string(error)
        }
        return op["op"] as? String == "send" ? .string(try OracleJSON.string(result, "ts")) : .string("ok")
    }

    private static func sendError(_ error: Error) -> String {
        switch error {
        case LocalFirstError.storedChangeDatedInFuture: "drift"
        case LocalFirstError.hybridLogicalClockOverflow: "overflow"
        default: "other:\(error)"
        }
    }

    private static func receiveToken(_ texts: [String], now: Date, clock: inout HybridLogicalClock) -> OracleValue {
        do {
            try SyncTimestamp.validateRemoteBatch(texts, now: now, receivingFrom: clock.lastTimestamp)
        } catch LocalFirstError.invalidSyncTimestamp {
            return .string("invalid")
        } catch LocalFirstError.clockDrift {
            return .string("drift")
        } catch LocalFirstError.hybridLogicalClockOverflow {
            return .string("overflow")
        } catch {
            return .string("other:\(error)")
        }
        for text in texts {
            clock.observe(text)
        }
        return .string("ok")
    }

    static func actualClockTokens(_ record: [String: Any]) throws -> OracleValue {
        let node = try OracleJSON.string(record, "node")
        var clock = (record["initial"] as? String).map { HybridLogicalClock(nodeID: node, lastTimestamp: $0) }
            ?? HybridLogicalClock(nodeID: node)
        var tokens: [OracleValue] = []
        for op in try OracleJSON.objects(record["ops"], "ops") {
            let now = date(milliseconds: Int64(OracleJSON.int(op["now"]) ?? 0))
            switch try OracleJSON.string(op, "op") {
            case "send":
                tokens.append(sendToken(repeat: OracleJSON.int(op["repeat"]) ?? 1, now: now, clock: &clock))
            case "recv":
                tokens.append(receiveToken([try OracleJSON.string(op, "ts")], now: now, clock: &clock))
            case "recvText":
                tokens.append(receiveToken([try OracleJSON.string(op, "text")], now: now, clock: &clock))
            case "recvBatch":
                tokens.append(receiveToken(op["texts"] as? [String] ?? [], now: now, clock: &clock))
            case let other:
                throw OracleReplayError.malformedFixture("unknown clock op \(other)")
            }
        }
        return .array(tokens)
    }

    private static func sendToken(repeat count: Int, now: Date, clock: inout HybridLogicalClock) -> OracleValue {
        var ok = 0
        var first: String?
        var last: String?
        var error: String?
        for _ in 0..<count {
            do {
                let text = try clock.next(now: now)
                ok += 1
                first = first ?? text
                last = text
            } catch let caught {
                error = sendError(caught)
                break
            }
        }
        if count == 1 {
            return error.map(OracleValue.string) ?? .string(last ?? "")
        }
        return .object([
            "ok": .number(Double(ok)),
            "first": first.map(OracleValue.string) ?? .null,
            "last": last.map(OracleValue.string) ?? .null,
            "error": error.map(OracleValue.string) ?? .null,
        ])
    }

    // MARK: Server

    static func expectedServerTokens(_ record: [String: Any]) throws -> OracleValue {
        .array(try OracleJSON.objects(record["results"], "results").map { result in
            .string(result["error"] as? String ?? "ok")
        })
    }

    /// Actualist's verdict on each posted batch: the check it runs on a remote batch before applying it.
    static func actualServerTokens(_ record: [String: Any]) throws -> OracleValue {
        .array(try OracleJSON.objects(record["steps"], "steps").map { step in
            let now = date(milliseconds: Int64(OracleJSON.int(step["now"]) ?? 0))
            do {
                try SyncTimestamp.validateRemoteBatch(step["timestamps"] as? [String] ?? [], now: now)
                return .string("ok")
            } catch LocalFirstError.invalidSyncTimestamp {
                return .string("invalid-timestamp")
            } catch LocalFirstError.clockDrift {
                return .string("clock-drift")
            } catch {
                return .string("other:\(error)")
            }
        })
    }
}
