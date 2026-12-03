import Foundation
import GRDB
import Synchronization
@testable import Actualist

/// Answers the first sync request with the envelopes it carried, as a server that stored them does,
/// and every later request with an empty response. The first request is kept for the replay to read.
private final class CapturingSyncTransport: ActualSyncTransport {
    private let requests = Mutex<[Data]>([])

    func sync(data: Data, token: String) async throws -> Data {
        let isFirst = requests.withLock { requests -> Bool in
            requests.append(data)
            return requests.count == 1
        }
        var response = ActualSync_SyncResponse()
        if isFirst {
            response.messages = try ActualSync_SyncRequest(serializedBytes: data).messages
        }
        return try response.serializedData()
    }

    var firstRequest: Data? {
        requests.withLock { $0.first }
    }
}

/// The sync producers of `EncryptionOracleReplay`: the request a push builds and what a pull keeps.
@MainActor
enum EncryptionSyncReplay {
    private static let token = "synthetic-token"

    // MARK: Expected

    /// Actual's `encode`: the request, or `ok: 0` when it refuses to encrypt.
    static func requestExpected(_ entry: [String: Any], _ actual: [String: Any]) throws -> OracleValue {
        guard actual["ok"] as? Bool == true else {
            return .object(["ok": EncryptionOracleReplay.flag(false)])
        }
        let request = try OracleJSON.object(actual["request"], "request")
        let envelopes = try OracleJSON.objects(request["envelopes"], "envelopes")
        let plaintexts = actual["plaintexts"] as? [String] ?? []
        var expected: [OracleValue] = []
        for (index, envelope) in envelopes.enumerated() {
            let encrypted = envelope["isEncrypted"] as? Bool == true
            var shape: [String: OracleValue] = [
                "timestamp": .string(try OracleJSON.string(envelope, "timestamp")),
                "isEncrypted": EncryptionOracleReplay.flag(encrypted),
                "plaintext": .string(plaintexts[index]),
            ]
            if encrypted, let content = Data(base64Encoded: try OracleJSON.string(envelope, "content")) {
                let sealed = try ActualSync_EncryptedData(serializedBytes: content)
                shape["ivBytes"] = EncryptionOracleReplay.number(sealed.iv.count)
                shape["tagBytes"] = EncryptionOracleReplay.number(sealed.authTag.count)
                shape["dataBytes"] = EncryptionOracleReplay.number(sealed.data.count)
            }
            expected.append(.object(shape))
        }
        return .object([
            "ok": EncryptionOracleReplay.flag(true),
            "groupID": .string(try OracleJSON.string(request, "groupId")),
            "fileID": .string(try OracleJSON.string(request, "fileId")),
            "keyID": .string(try OracleJSON.string(request, "keyId")),
            "since": .string(try OracleJSON.string(request, "since")),
            "envelopes": .array(expected),
        ])
    }

    /// Actual's `decode`: the messages, or `ok: 0`.
    static func pullExpected(_ actual: [String: Any]) throws -> OracleValue {
        guard actual["ok"] as? Bool == true else {
            return .object(["ok": EncryptionOracleReplay.flag(false)])
        }
        let messages = try OracleJSON.objects(actual["messages"], "messages")
        return .object([
            "ok": EncryptionOracleReplay.flag(true),
            "messages": .array(try messages.map { try messageValue($0) }),
        ])
    }

    private static func messageValue(_ message: [String: Any]) throws -> OracleValue {
        .object([
            "timestamp": .string(try OracleJSON.string(message, "timestamp")),
            "dataset": .string(try OracleJSON.string(message, "dataset")),
            "row": .string(try OracleJSON.string(message, "row")),
            "column": .string(try OracleJSON.string(message, "column")),
            "value": .string(try OracleJSON.string(message, "value")),
        ])
    }

    // MARK: Replay

    /// Whatever a budget with a key ID but no key in hand does. Actualist has no state in which a key is
    /// loaded but its ID is not selected, or the reverse, so a case that has only one of the two
    /// replays with the context left out when the ID is missing.
    private static func configuration(
        keyID: String?, key: (id: String, base64: String)?
    ) -> LocalFirstSyncConfiguration {
        let context = (keyID != nil ? key : nil).flatMap { key in
            Data(base64Encoded: key.base64).map { ActualBudgetEncryptionContext(keyID: key.id, keyData: $0) }
        }
        return LocalFirstSyncConfiguration(
            fileID: "file-1", groupID: "group-1", nodeID: "node1", encryptionKeyID: keyID, encryptionContext: context
        )
    }

    private static func database(in directory: URL) async throws -> BudgetDatabase {
        try await OracleReplayDatabase.starter(at: directory.appending(path: "db.sqlite"), localNodeID: "node1")
    }

    private static func scratchDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: "encryption-sync-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// The first request `SyncClient.pushAndPull` sends for the case's messages, read back: its fields,
    /// and for each envelope the sizes of what it holds and the message bytes it opens to.
    static func request(_ entry: [String: Any]) async throws -> OracleValue {
        let input = try OracleJSON.object(entry["input"], "input")
        let permit = await OracleReplayGate.shared.acquire()
        defer { permit.release() }
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let usesKey = input["usesKey"] as? Bool == true
        var key: (id: String, base64: String)?
        if let spec = input["key"] as? [String: Any] {
            let keyData = try ActualBudgetCrypto.deriveKey(
                password: try OracleJSON.string(spec, "password"), salt: try OracleJSON.string(spec, "salt")
            )
            key = (try OracleJSON.string(spec, "id"), keyData.base64EncodedString())
        }
        let configuration = configuration(keyID: input["keyID"] as? String, key: usesKey ? key : nil)
        let messages = try OracleJSON.objects(input["messages"], "messages").map { message in
            ActualSyncDecodedMessage(
                timestamp: try OracleJSON.string(message, "timestamp"), dataset: try OracleJSON.string(message, "dataset"),
                row: try OracleJSON.string(message, "row"), column: try OracleJSON.string(message, "column"),
                serializedValue: try OracleJSON.string(message, "value")
            )
        }

        let database = try await database(in: directory)
        let transport = CapturingSyncTransport()
        let client = SyncClient()
        await client.configure(configuration)
        // The echo makes the upload confirm; what happens after the request is not under test.
        _ = try? await client.pushAndPull(
            database: database, client: transport, token: token, messages: messages,
            since: try OracleJSON.string(input, "since"), sessionIsCurrent: { true }
        )
        guard let sent = transport.firstRequest else {
            return .object(["ok": EncryptionOracleReplay.flag(false)])
        }
        return try describe(try ActualSync_SyncRequest(serializedBytes: sent), configuration: configuration)
    }

    private static func describe(
        _ request: ActualSync_SyncRequest, configuration: LocalFirstSyncConfiguration
    ) throws -> OracleValue {
        var envelopes: [OracleValue] = []
        for envelope in request.messages {
            var shape: [String: OracleValue] = [
                "timestamp": .string(envelope.timestamp),
                "isEncrypted": EncryptionOracleReplay.flag(envelope.isEncrypted),
            ]
            if envelope.isEncrypted {
                let sealed = try ActualSync_EncryptedData(serializedBytes: envelope.content)
                shape["ivBytes"] = EncryptionOracleReplay.number(sealed.iv.count)
                shape["tagBytes"] = EncryptionOracleReplay.number(sealed.authTag.count)
                shape["dataBytes"] = EncryptionOracleReplay.number(sealed.data.count)
                let keyData = configuration.encryptionContext?.keyData ?? Data()
                let opened = try? ActualBudgetCrypto.decrypt(
                    ActualEncryptedData(data: sealed.data, iv: sealed.iv, authTag: sealed.authTag), keyData: keyData
                )
                shape["plaintext"] = .string(opened?.base64EncodedString() ?? "<not opened>")
            } else {
                shape["plaintext"] = .string(envelope.content.base64EncodedString())
            }
            envelopes.append(.object(shape))
        }
        return .object([
            "ok": EncryptionOracleReplay.flag(true),
            "groupID": .string(request.groupID),
            "fileID": .string(request.fileID),
            "keyID": .string(request.keyID),
            "since": .string(request.since),
            "envelopes": .array(envelopes),
        ])
    }

    /// `SyncClient.pullAndApply` of the case's response: the messages it stored, or `ok: 0` when it
    /// throws. The merkle is left empty, which skips the re-pull loop (it is not what is under test).
    static func pull(_ entry: [String: Any]) async throws -> OracleValue {
        let input = try OracleJSON.object(entry["input"], "input")
        let permit = await OracleReplayGate.shared.acquire()
        defer { permit.release() }
        let directory = try scratchDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        var response = ActualSync_SyncResponse()
        for envelope in try OracleJSON.objects(input["envelopes"], "envelopes") {
            var message = ActualSync_MessageEnvelope()
            message.timestamp = try OracleJSON.string(envelope, "timestamp")
            message.isEncrypted = envelope["isEncrypted"] as? Bool == true
            message.content = Data(base64Encoded: try OracleJSON.string(envelope, "content")) ?? Data()
            response.messages.append(message)
        }
        var loaded: (id: String, base64: String)?
        if let spec = input["loadedKey"] as? [String: Any] {
            loaded = (try OracleJSON.string(spec, "id"), try OracleJSON.string(spec, "base64"))
        }
        let configuration = configuration(keyID: input["prefsKeyID"] as? String, key: loaded)

        let database = try await database(in: directory)
        let client = SyncClient()
        await client.configure(configuration)
        do {
            _ = try await client.pullAndApply(
                database: database, client: FixedResponseSyncTransport(responseData: try response.serializedData()),
                token: token, sessionIsCurrent: { true }
            )
        } catch {
            return .object(["ok": EncryptionOracleReplay.flag(false)])
        }
        let rows = try await storedMessages(at: directory.appending(path: "db.sqlite"))
        return .object(["ok": EncryptionOracleReplay.flag(true), "messages": .array(rows)])
    }

    @concurrent
    private static func storedMessages(at url: URL) async throws -> [OracleValue] {
        try await DatabaseQueue(path: url.path).read { database in
            try Row.fetchAll(
                database,
                sql: """
                SELECT timestamp, dataset, "row", "column", CAST(value AS TEXT) AS value
                FROM messages_crdt ORDER BY timestamp
                """
            ).map { row in
                OracleValue.object([
                    "timestamp": .string(row["timestamp"] ?? ""),
                    "dataset": .string(row["dataset"] ?? ""),
                    "row": .string(row["row"] ?? ""),
                    "column": .string(row["column"] ?? ""),
                    "value": .string(row["value"] ?? ""),
                ])
            }
        }
    }
}
