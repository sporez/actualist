import Foundation
import Testing
@testable import Actualist

/// Replays the encryption contract: Actual's budget key derivation, AES-GCM blobs and the changed
/// blobs it opens or refuses, the sync request and response envelopes, the key test and key make.
@MainActor
struct EncryptionOracleReplayTests {
    /// Read by the `@Test(arguments:)` macro outside the suite's main-actor isolation.
    nonisolated private static let replayedCaseIDs = [
        "key-ascii", "key-base64-salt-44", "key-password-one-char", "key-password-spaces",
        "key-password-padded", "key-password-newline", "key-password-tab", "key-password-numeric",
        "key-password-latin", "key-password-cjk", "key-password-emoji", "key-password-nfc", "key-password-nfd",
        "key-password-quote-backslash", "key-password-nul", "key-password-127", "key-password-128",
        "key-password-129", "key-password-1000", "key-salt-one-char", "key-salt-spaces", "key-salt-unicode",
        "key-salt-numeric", "key-salt-200", "key-password-equals-salt", "blob-empty", "blob-one-byte",
        "blob-short-ascii", "blob-block-16", "blob-block-17", "blob-block-32", "blob-utf8-text",
        "blob-every-byte", "blob-zeros-64", "blob-sync-message", "blob-ramp-1000", "blob-ramp-4096",
        "blob-ramp-131072", "blob-urlsafe-iv", "blob-key-id-uuid", "blob-key-id-long",
        "blob-key-unicode-password", "blob-key-other", "decrypt-untouched", "decrypt-untouched-empty",
        "decrypt-ciphertext-first-bit", "decrypt-ciphertext-last-bit", "decrypt-ciphertext-flip-large",
        "decrypt-tag-first-bit", "decrypt-tag-last-bit", "decrypt-tag-flip-empty-plaintext",
        "decrypt-iv-first-bit", "decrypt-iv-last-bit", "decrypt-ciphertext-truncated-1",
        "decrypt-ciphertext-extended-1", "decrypt-ciphertext-emptied", "decrypt-ciphertext-added-to-empty",
        "decrypt-ciphertext-of-another-blob", "decrypt-tag-of-another-blob", "decrypt-tag-empty",
        "decrypt-tag-all-zero", "decrypt-tag-truncated-15", "decrypt-tag-truncated-12",
        "decrypt-tag-truncated-8", "decrypt-tag-extended-17", "decrypt-tag-sealed-12-bytes",
        "decrypt-iv-empty", "decrypt-iv-8-bytes", "decrypt-iv-11-bytes", "decrypt-iv-13-bytes",
        "decrypt-iv-sealed-16-bytes", "decrypt-iv-sealed-8-bytes", "decrypt-wrong-key",
        "decrypt-wrong-key-bit", "decrypt-key-16-bytes", "decrypt-key-31-bytes", "decrypt-algorithm-uppercase",
        "decrypt-algorithm-cbc", "decrypt-algorithm-128-gcm", "decrypt-algorithm-unknown",
        "decrypt-algorithm-missing", "decrypt-algorithm-null", "decrypt-iv-missing", "decrypt-iv-null",
        "decrypt-iv-number", "decrypt-iv-empty-text", "decrypt-iv-not-base64", "decrypt-iv-urlsafe",
        "decrypt-tag-missing", "decrypt-tag-null", "decrypt-tag-unpadded", "decrypt-tag-trailing-newline",
        "decrypt-tag-spaces", "decrypt-meta-extra-fields", "sync-encode-single", "sync-encode-three",
        "sync-encode-no-messages", "sync-encode-unicode", "sync-encode-empty-value", "sync-encode-large-value",
        "sync-encode-numeric-value", "sync-encode-plaintext", "sync-encode-key-loaded-not-selected",
        "sync-encode-key-named-not-loaded", "sync-decode-one-encrypted", "sync-decode-three-encrypted",
        "sync-decode-empty-response", "sync-decode-unicode", "sync-decode-plaintext-no-key",
        "sync-decode-plaintext-in-encrypted-budget", "sync-decode-mixed", "sync-decode-wrong-key",
        "sync-decode-key-not-loaded", "sync-decode-no-key-id", "sync-decode-tampered-data",
        "sync-decode-tampered-tag", "sync-decode-tampered-iv", "sync-decode-one-bad-among-good",
        "sync-decode-content-garbage", "sync-decode-content-empty", "sync-decode-iv-16-bytes",
        "sync-decode-iv-empty", "sync-decode-tag-truncated-8", "sync-decode-decrypts-to-garbage",
        "sync-decode-plaintext-invalid-utf8", "sync-decode-plaintext-garbage", "key-test-good-password",
        "key-test-good-password-unicode", "key-test-wrong-password", "key-test-password-case",
        "key-test-password-trailing-space", "key-test-password-nfd", "key-test-password-empty",
        "key-test-wrong-salt", "key-test-test-missing", "key-test-test-empty-text", "key-test-test-not-json",
        "key-test-test-json-null", "key-test-test-json-array", "key-test-test-json-empty-object",
        "key-test-test-value-missing", "key-test-test-value-not-base64", "key-test-test-value-tampered",
        "key-test-test-meta-missing", "key-test-test-meta-key-id-differs", "key-test-test-meta-key-id-missing",
        "key-test-test-meta-algorithm-uppercase", "key-test-test-meta-algorithm-other",
        "key-test-test-meta-algorithm-missing", "key-test-test-meta-iv-missing",
        "key-test-test-meta-tag-missing", "key-test-test-meta-tag-truncated", "key-test-test-meta-iv-16-bytes",
        "key-test-test-extra-fields", "key-test-record-id-differs", "key-make-make-base",
        "key-make-make-unicode"
    ]

    @Test
    func manifestPartitionsEveryContractCase() throws {
        let cases = try EncryptionOracleReplay.cases()
        let manifest = try OracleManifest(
            domain: EncryptionOracleReplay.domain,
            manifestName: EncryptionOracleReplay.manifestName,
            fileName: EncryptionOracleReplay.fileName
        )
        let problems = manifest.partitionProblems(fixtureIDs: cases.ids, replayed: Self.replayedCaseIDs)
        #expect(problems.isEmpty, Comment(rawValue: problems.joined(separator: "\n")))
    }

    @Test(arguments: replayedCaseIDs)
    func replaysEncryptionCase(caseID: String) async throws {
        let entry = try EncryptionOracleReplay.cases().entry(caseID)
        var comparison = OracleComparison()
        comparison.compare(
            expected: try EncryptionOracleReplay.expected(entry),
            actual: try await EncryptionOracleReplay.replay(entry)
        )

        // Each registered difference takes every mismatch of the cases it affects (each affected case
        // differs in that one way); whatever is left must match. A listed case always runs its
        // known-issue block, so a difference that stops occurring fails until its marker and registry
        // entry go.
        var remaining = comparison.mismatches
        func take(_ cases: Set<String>) -> [ReplayMismatch]? {
            guard cases.contains(caseID) else { return nil }
            let known = remaining
            remaining.removeAll()
            return known
        }
        let ivLength = take(Self.ivLengthCases)
        let tagLength = take(Self.tagLengthCases)
        let base64Text = take(Self.base64TextCases)
        let algorithmCase = take(Self.algorithmCaseCases)
        let metaKeyID = take(Self.metaKeyIDCases)
        let plaintextWithoutKey = take(Self.plaintextWithoutKeyCases)

        #expect(remaining.isEmpty, Comment(rawValue: OracleComparison.report(caseID, remaining)))
        if let ivLength {
            withKnownIssue("OP-222: Actual opens a blob sealed with an IV that is not 12 bytes; Actualist refuses it") {
                #expect(ivLength.isEmpty, Comment(rawValue: OracleComparison.report(caseID, ivLength)))
            }
        }
        if let tagLength {
            withKnownIssue("OP-223: Actual opens a blob whose tag is shorter than 16 bytes; Actualist refuses it") {
                #expect(tagLength.isEmpty, Comment(rawValue: OracleComparison.report(caseID, tagLength)))
            }
        }
        if let base64Text {
            withKnownIssue("OP-224: Actual reads a URL-safe, unpadded or whitespace-padded IV or tag; Actualist refuses the text") {
                #expect(base64Text.isEmpty, Comment(rawValue: OracleComparison.report(caseID, base64Text)))
            }
        }
        if let algorithmCase {
            withKnownIssue("OP-225: Actual accepts the algorithm name AES-256-GCM in capitals; Actualist wants it in lower case") {
                #expect(algorithmCase.isEmpty, Comment(rawValue: OracleComparison.report(caseID, algorithmCase)))
            }
        }
        if let metaKeyID {
            withKnownIssue("OP-226: Actual's key test refuses a test message whose key ID is not the record's; Actualist never reads it") {
                #expect(metaKeyID.isEmpty, Comment(rawValue: OracleComparison.report(caseID, metaKeyID)))
            }
        }
        if let plaintextWithoutKey {
            withKnownIssue("OP-227: given a key ID but no key, Actual refuses to encode; the sync client sends plaintext envelopes") {
                #expect(plaintextWithoutKey.isEmpty, Comment(rawValue: OracleComparison.report(caseID, plaintextWithoutKey)))
            }
        }
    }

    // The cases each registered difference affects (config/parity/known-divergences.json).
    private static let ivLengthCases: Set<String> = [
        "decrypt-iv-sealed-16-bytes", "decrypt-iv-sealed-8-bytes", "key-test-test-meta-iv-16-bytes",
        "sync-decode-iv-16-bytes",
    ]
    private static let tagLengthCases: Set<String> = [
        "decrypt-tag-sealed-12-bytes", "decrypt-tag-truncated-12", "decrypt-tag-truncated-15",
        "decrypt-tag-truncated-8", "key-test-test-meta-tag-truncated", "sync-decode-tag-truncated-8",
    ]
    private static let base64TextCases: Set<String> = [
        "decrypt-iv-urlsafe", "decrypt-tag-spaces", "decrypt-tag-trailing-newline", "decrypt-tag-unpadded",
    ]
    private static let algorithmCaseCases: Set<String> = [
        "decrypt-algorithm-uppercase", "key-test-test-meta-algorithm-uppercase",
    ]
    private static let metaKeyIDCases: Set<String> = [
        "key-test-record-id-differs", "key-test-test-meta-key-id-differs",
    ]
    private static let plaintextWithoutKeyCases: Set<String> = ["sync-encode-key-named-not-loaded"]
}
