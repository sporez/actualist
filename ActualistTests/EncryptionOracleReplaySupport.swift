import CryptoKit
import Foundation
@testable import Actualist

/// Replays the encryption contract (Actual's budget key derivation, AES-GCM blobs, sync message
/// envelopes, key test and key make) through Actualist's production types. Sources, cases and the
/// limits of each producer: `scripts/encryption-parity/README.md`.
@MainActor
enum EncryptionOracleReplay {
    static let domain = "Encryption"
    static let fileName = "encryption-contract.json"
    static let manifestName = "encryption-manifest.json"

    /// One producer's answer, keyed under its raw value in the compared object.
    enum Producer: String {
        case deriveKey, decrypt, fileDecrypt, seal, request, pull, keyTest, registration
    }

    static func cases() throws -> OracleFixtureCases {
        try OracleFixtureCases(domain: domain, fileName: fileName, outputKey: "kind")
    }

    // MARK: Expected

    /// What Actual's code recorded, in the shape each producer is compared in.
    static func expected(_ entry: [String: Any]) throws -> OracleValue {
        let actual = try OracleJSON.object(entry["actual"], "actual")
        switch try OracleJSON.string(entry, "kind") {
        case "key":
            let electron = try OracleJSON.object(actual["electron"], "electron")
            return .object([Producer.deriveKey.rawValue: .string(try OracleJSON.string(electron, "base64"))])
        case "blob":
            return try blobExpected(entry, actual)
        case "decrypt":
            let node = try OracleJSON.object(actual["node"], "node")
            return .object([
                Producer.decrypt.rawValue: outcome(node),
                Producer.fileDecrypt.rawValue: outcome(node),
            ])
        case "syncEncode":
            return .object([Producer.request.rawValue: try EncryptionSyncReplay.requestExpected(entry, actual)])
        case "syncDecode":
            return .object([Producer.pull.rawValue: try EncryptionSyncReplay.pullExpected(actual)])
        case "keyTest":
            return .object([Producer.keyTest.rawValue: keyTestOutcome(actual)])
        case "keyMake":
            return .object([
                Producer.keyTest.rawValue: keyTestOutcome([
                    "unlocked": true, "keyId": actual["keyId"] ?? "", "keyBase64": actual["keyBase64"] ?? "",
                ]),
                Producer.registration.rawValue: try registrationExpected(actual),
            ])
        default:
            throw OracleReplayError.malformedFixture("unknown case kind in \(try OracleJSON.string(entry, "id"))")
        }
    }

    static func flag(_ value: Bool) -> OracleValue {
        .number(value ? 1 : 0)
    }

    static func number(_ value: Int) -> OracleValue {
        .number(Double(value))
    }

    /// An Actual decrypt result (`ok`, `length`, `sha256`) as compared.
    private static func outcome(_ recorded: [String: Any]) -> OracleValue {
        guard recorded["ok"] as? Bool == true,
              let length = OracleJSON.int(recorded["length"]),
              let digest = recorded["sha256"] as? String else {
            return .object(["ok": flag(false)])
        }
        return .object(["ok": flag(true), "length": number(length), "sha256": .string(digest)])
    }

    static func outcome(of data: Data?) -> OracleValue {
        guard let data else { return .object(["ok": flag(false)]) }
        return .object([
            "ok": flag(true), "length": number(data.count), "sha256": .string(SHA256.hash(data: data).hexString),
        ])
    }

    private static func keyTestOutcome(_ recorded: [String: Any]) -> OracleValue {
        guard recorded["unlocked"] as? Bool == true else {
            return .object(["unlocked": flag(false)])
        }
        return .object([
            "unlocked": flag(true),
            "keyId": .string(recorded["keyId"] as? String ?? ""),
            "keyBase64": .string(recorded["keyBase64"] as? String ?? ""),
        ])
    }

    private static func blobExpected(_ entry: [String: Any], _ actual: [String: Any]) throws -> OracleValue {
        let sealed = try OracleJSON.object(entry["sealed"], "sealed")
        let meta = try OracleJSON.object(sealed["meta"], "meta")
        let roundTrip = try OracleJSON.object(actual["roundTrip"], "roundTrip")
        let plaintext = try OracleJSON.object(actual["plaintext"], "plaintext")
        let openedBlob = outcome(roundTrip)
        return .object([
            Producer.deriveKey.rawValue: .string(try OracleJSON.string(sealed, "keyBase64")),
            Producer.decrypt.rawValue: openedBlob,
            Producer.fileDecrypt.rawValue: openedBlob,
            Producer.seal.rawValue: .object([
                "ivBytes": number(Data(base64Encoded: try OracleJSON.string(meta, "iv"))?.count ?? -1),
                "tagBytes": number(Data(base64Encoded: try OracleJSON.string(meta, "authTag"))?.count ?? -1),
                "dataBytes": number(Data(base64Encoded: try OracleJSON.string(sealed, "value"))?.count ?? -1),
                "algorithm": .string(try OracleJSON.string(meta, "algorithm")),
                "roundTrip": outcome(plaintext),
            ]),
        ])
    }

    // MARK: Replay

    /// What Actualist's code produces for the same case.
    static func replay(_ entry: [String: Any]) async throws -> OracleValue {
        switch try OracleJSON.string(entry, "kind") {
        case "key":
            let input = try OracleJSON.object(entry["input"], "input")
            return .object([Producer.deriveKey.rawValue: try derivedKey(input)])
        case "blob":
            return try await blobReplay(entry)
        case "decrypt":
            let input = try OracleJSON.object(entry["input"], "input")
            return .object([
                Producer.decrypt.rawValue: open(input),
                Producer.fileDecrypt.rawValue: try await openAsDownloadedFile(input),
            ])
        case "syncEncode":
            return .object([Producer.request.rawValue: try await EncryptionSyncReplay.request(entry)])
        case "syncDecode":
            return .object([Producer.pull.rawValue: try await EncryptionSyncReplay.pull(entry)])
        case "keyTest":
            let input = try OracleJSON.object(entry["input"], "input")
            let record = try OracleJSON.object(input["serverRecord"], "serverRecord")
            return .object([Producer.keyTest.rawValue: keyTest(
                record: record, password: try OracleJSON.string(input, "password")
            )])
        case "keyMake":
            return try keyMakeReplay(entry)
        default:
            throw OracleReplayError.malformedFixture("unknown case kind in \(try OracleJSON.string(entry, "id"))")
        }
    }

    private static func derivedKey(_ input: [String: Any]) throws -> OracleValue {
        let key = try ActualBudgetCrypto.deriveKey(
            password: try OracleJSON.string(input, "password"), salt: try OracleJSON.string(input, "salt")
        )
        return .string(key.base64EncodedString())
    }

    /// The plaintext a case names: hex or UTF-8 text, or the byte ramp the runner generates.
    static func plaintext(_ spec: [String: Any]) throws -> Data {
        if let hex = spec["hex"] as? String {
            return Data(stride(from: 0, to: hex.count, by: 2).map { offset in
                let start = hex.index(hex.startIndex, offsetBy: offset)
                return UInt8(hex[start ..< hex.index(start, offsetBy: 2)], radix: 16) ?? 0
            })
        }
        if let text = spec["utf8"] as? String { return Data(text.utf8) }
        if let length = OracleJSON.int(spec["ramp"]) {
            return Data((0 ..< length).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
        }
        throw OracleReplayError.malformedFixture("unknown plaintext spec")
    }

    private static func blobReplay(_ entry: [String: Any]) async throws -> OracleValue {
        let input = try OracleJSON.object(entry["input"], "input")
        let key = try OracleJSON.object(input["key"], "key")
        let sealed = try OracleJSON.object(entry["sealed"], "sealed")
        let blob: [String: Any] = [
            "keyBase64": sealed["keyBase64"] ?? "", "value": sealed["value"] ?? "", "meta": sealed["meta"] ?? [:],
        ]

        let keyData = try ActualBudgetCrypto.deriveKey(
            password: try OracleJSON.string(key, "password"), salt: try OracleJSON.string(key, "salt")
        )
        let context = ActualBudgetEncryptionContext(keyID: try OracleJSON.string(key, "id"), keyData: keyData)
        let plain = try plaintext(try OracleJSON.object(input["plaintext"], "plaintext"))
        let encrypted = try ActualBudgetCrypto.encrypt(plain, context: context)
        let reopened = try? ActualBudgetCrypto.decrypt(encrypted, keyData: keyData)
        return .object([
            Producer.deriveKey.rawValue: .string(keyData.base64EncodedString()),
            Producer.decrypt.rawValue: open(blob),
            Producer.fileDecrypt.rawValue: try await openAsDownloadedFile(blob),
            Producer.seal.rawValue: .object([
                "ivBytes": number(encrypted.iv.count),
                "tagBytes": number(encrypted.authTag.count),
                "dataBytes": number(encrypted.data.count),
                "algorithm": .string(ActualBudgetCrypto.algorithm),
                "roundTrip": outcome(of: reopened),
            ]),
        ])
    }

    // MARK: Opening a recorded blob

    /// The key, ciphertext and meta of a recorded blob, read the way Actualist reads them: the meta
    /// as the JSON the server sends, the ciphertext and key as base64.
    private static func recordedBlob(_ input: [String: Any]) throws -> (
        meta: ActualEncryptedMetadata, value: Data, keyData: Data
    ) {
        guard let value = Data(base64Encoded: try OracleJSON.string(input, "value")),
              let keyData = Data(base64Encoded: try OracleJSON.string(input, "keyBase64")) else {
            throw OracleReplayError.malformedFixture("a blob is not base64")
        }
        let metaJSON = try JSONSerialization.data(withJSONObject: try OracleJSON.object(input["meta"], "meta"))
        return (try JSONDecoder.actual.decode(ActualEncryptedMetadata.self, from: metaJSON), value, keyData)
    }

    /// `ActualBudgetCrypto.decrypt` on a recorded blob, the call the sync client and the key test make.
    private static func open(_ input: [String: Any]) -> OracleValue {
        guard let blob = try? recordedBlob(input),
              let encrypted = try? blob.meta.encryptedData(blob.value),
              let opened = try? ActualBudgetCrypto.decrypt(encrypted, keyData: blob.keyData) else {
            return outcome(of: nil)
        }
        return outcome(of: opened)
    }

    /// `BudgetFileManager.decryptStagedDownload` on a recorded blob written to a staging file, the
    /// call a downloaded budget goes through.
    private static func openAsDownloadedFile(_ input: [String: Any]) async throws -> OracleValue {
        let blob = try? recordedBlob(input)
        guard let blob else { return outcome(of: nil) }
        let root = FileManager.default.temporaryDirectory.appending(path: "encryption-replay-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let files = BudgetFileManager(applicationSupportURL: root)
        let staging = try files.prepareDownloadStaging(fileID: "file-1")
        try blob.value.write(to: staging)
        do {
            try await files.decryptStagedDownload(at: staging, encryptMeta: blob.meta, keyData: blob.keyData)
        } catch {
            return outcome(of: nil)
        }
        return outcome(of: try Data(contentsOf: staging))
    }

    // MARK: Key test and key make

    /// `ActualBudgetCrypto.validateUserKeyResponse`, the check every unlock of an encrypted budget makes.
    private static func keyTest(record: [String: Any], password: String) -> OracleValue {
        guard let id = record["id"] as? String, let salt = record["salt"] as? String else {
            return keyTestOutcome(["unlocked": false])
        }
        let response = ActualUserKeyResponse(id: id, salt: salt, test: record["test"] as? String)
        guard let context = try? ActualBudgetCrypto.validateUserKeyResponse(response, password: password) else {
            return keyTestOutcome(["unlocked": false])
        }
        return keyTestOutcome([
            "unlocked": true, "keyId": context.keyID, "keyBase64": context.keyData.base64EncodedString(),
        ])
    }

    private static func registrationExpected(_ actual: [String: Any]) throws -> OracleValue {
        let shape = try OracleJSON.object(actual["testShape"], "testShape")
        let upload = try OracleJSON.object(actual["upload"], "upload")
        func sortedKeys(_ value: Any?) -> OracleValue {
            .array(((value as? [String]) ?? []).sorted().map { .string($0) })
        }
        return .object([
            "saltBytes": number(OracleJSON.int(actual["saltBytes"]) ?? -1),
            "testKeys": sortedKeys(shape["keys"]),
            "testMetaKeys": sortedKeys(shape["metaKeys"]),
            "testAlgorithm": .string(shape["algorithm"] as? String ?? ""),
            "testKeyIDMatches": flag(shape["keyIdMatches"] as? Bool == true),
            "testIVBytes": number(OracleJSON.int(shape["ivBytes"]) ?? -1),
            "testTagBytes": number(OracleJSON.int(shape["authTagBytes"]) ?? -1),
            "testValueIsBase64": flag(shape["valueIsBase64"] as? Bool == true),
            "headerKeys": sortedKeys(upload["headerKeys"]),
            "headerAlgorithm": .string(upload["algorithm"] as? String ?? ""),
            "uploadIVBytes": number(OracleJSON.int(upload["ivBytes"]) ?? -1),
            "uploadTagBytes": number(OracleJSON.int(upload["authTagBytes"]) ?? -1),
            "sealedBytes": number(OracleJSON.int(upload["sealedBytes"]) ?? -1),
        ])
    }

    /// Actualist's registration of an encrypted budget (`ActualBudgetRegistrationKeySet.make`), for
    /// the password and the 4096 byte archive the upload shape names.
    private static func keyMakeReplay(_ entry: [String: Any]) throws -> OracleValue {
        let input = try OracleJSON.object(entry["input"], "input")
        let actual = try OracleJSON.object(entry["actual"], "actual")
        let password = try OracleJSON.string(input, "password")
        let archive = try plaintext(["ramp": 4096])
        let keys = try ActualBudgetRegistrationKeySet.make(password: password, archiveBytes: archive, keyID: "id1")

        // Actual's key-make output, opened with the password the way an unlock does.
        let opensActuals = keyTest(
            record: ["id": actual["keyId"] ?? "", "salt": actual["salt"] ?? "", "test": actual["test"] ?? ""],
            password: password
        )

        // Actualist's own output, read back: the test message and the sealed archive.
        let testObject = (try? JSONSerialization.jsonObject(with: Data(keys.testContent.utf8))) as? [String: Any] ?? [:]
        let testMeta = testObject["meta"] as? [String: Any] ?? [:]
        let header = (try? JSONSerialization.jsonObject(with: JSONEncoder.actual.encode(keys.encryptMeta)))
            as? [String: Any] ?? [:]
        func bytes(_ text: Any?) -> Int {
            (text as? String).flatMap { Data(base64Encoded: $0)?.count } ?? -1
        }
        let value = testObject["value"] as? String ?? ""
        return .object([
            Producer.keyTest.rawValue: opensActuals,
            Producer.registration.rawValue: .object([
                "saltBytes": number(Data(base64Encoded: keys.salt)?.count ?? -1),
                "testKeys": .array(testObject.keys.sorted().map { .string($0) }),
                "testMetaKeys": .array(testMeta.keys.sorted().map { .string($0) }),
                "testAlgorithm": .string(testMeta["algorithm"] as? String ?? ""),
                "testKeyIDMatches": flag(testMeta["keyId"] as? String == keys.keyID),
                "testIVBytes": number(bytes(testMeta["iv"])),
                "testTagBytes": number(bytes(testMeta["authTag"])),
                "testValueIsBase64": flag(Data(base64Encoded: value)?.base64EncodedString() == value),
                "headerKeys": .array(header.keys.sorted().map { .string($0) }),
                "headerAlgorithm": .string(header["algorithm"] as? String ?? ""),
                "uploadIVBytes": number(bytes(header["iv"])),
                "uploadTagBytes": number(bytes(header["authTag"])),
                "sealedBytes": number(keys.encryptedArchiveBytes.count),
            ]),
        ])
    }
}
