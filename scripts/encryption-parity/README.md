# Encryption parity harness

Oracle for budget encryption: the key derived from the budget password, the AES-GCM blobs Actual seals
and opens (a downloaded budget file, a sync message, the key test message), what happens to a changed
blob, the sync request and response envelopes, and what Actual's key-make and key-test handlers do.
Generated from Actual's own code at the pinned release (`config/parity/oracle-pin.json`, v26.12.0).

Domain: `encryption` in `config/parity/domains.json`. Fixture:
`ActualistTests/Fixtures/ActualCore26_12_0/Encryption/` (`encryption-contract.json`,
`encryption-manifest.json`).

```sh
ACTUALIST_PARITY_ORACLE_ROOT=<clean checkout of the pinned tag> node scripts/encryption-parity/generate.mjs [--check]
node scripts/encryption-parity/verify.mjs
```

The oracle checkout must be at the pinned commit with a clean tree and `yarn install` done. It is
checked before and after the run. The runner and a config wrapping loot-core's own (with `include`
widened to the runner) go into a git-ignored folder under `packages/loot-core/test-results/`
(`scripts/parity/lib/oracle-scratch.mjs`), removed afterwards. Synthetic passwords, salts and data only.

## Actual's rule

- Key (`server/encryption/encryption-internals.electron.ts`, `createKey`): PBKDF2-HMAC-SHA-512,
  10 000 iterations, 32 bytes, from the password and salt as UTF-8 text (no normalisation, no
  trimming). An empty password or salt is replaced by random bytes. The web build
  (`encryption-internals.ts`) derives with WebCrypto, which gives the same key and does not replace an
  empty value. `importKey` reads base64 and keeps it as the key's `base64`.
- Blob (`encrypt`, `decrypt`): AES-256-GCM, a random 12 byte IV, a 16 byte tag kept apart from the
  ciphertext, so the sealed value is exactly as long as the plaintext. The meta is
  `{ keyId, algorithm: "aes-256-gcm", iv, authTag }` with the IV and tag as base64.
  `decrypt(blob, meta)` takes the key named by `meta.keyId` (`missing-key` when it is not loaded) and
  hands the meta's algorithm, IV and tag to node's `createDecipheriv`, which is lenient about the IV
  length, the tag length (4 to 16 bytes), the algorithm's case and the base64 text.
- File (`cloud-storage.ts`): an upload seals the zip with the key in `encryptKeyId` and sends the meta
  as the `X-ACTUAL-ENCRYPT-META` header; a download decrypts with the file's `encryptMeta`.
- Sync (`sync/encoder.ts`): with `encryptKeyId` set, `encode` seals each protobuf `Message` and wraps the
  `EncryptedData { iv, authTag, data }` in a `MessageEnvelope` with `isEncrypted`; a missing key is an
  `encrypt-failure`. `decode` opens an encrypted envelope with the key of the preferences' `encryptKeyId`
  (`decrypt-failure`, missing key when none) and reads a plaintext envelope as it is, whether or not the
  budget has a key.
- Key make and key test (`encryption/app.ts`): key-make draws a 32 byte salt and a key ID, derives the
  key, seals a test message (`makeTestMessage`: a protobuf `Message` of random strings) and sends
  `{ value: base64, meta }` with the salt. Key test derives the key from the password and the server's
  salt, loads it under the server's key ID and decrypts the test message by the meta's key ID; any failure
  is `decrypt-failure`, no test message is `old-key-style`, and a test text that is not JSON throws.

## Files

- `cases.mjs`: the pure plan (`ops` that change a blob, key makers, messages).
- `runner.template`: a vitest file copied into `packages/loot-core`. It calls `createKey`, `loadKey`,
  `encrypt` and `decrypt` of `server/encryption/index.ts`, the web implementation's own
  `createKey`, `encrypt` and `decrypt`, `encode` and `decode` of `server/sync/encoder.ts`, and the real
  `key-make` and `key-test` handlers.
- `generate.mjs`: pins the Actual sources by sha256, runs the runner, checks the author's intended
  states, and writes the contract and manifest. `--check` regenerates into a temporary directory and
  diffs against the committed fixture.
- `verify.mjs`: the no-oracle check of pins, hashes, case identity, shape and intent.

## Seams and reproducibility

Every random byte Actual draws (IV, salt, test message, the empty-secret replacement) comes from
`randomBytes` of `node:crypto` (node implementation) or `crypto.getRandomValues` (web). The runner
replaces both with one stream, the SHA-256 of `<prefix>:<seed>:<counter>`, seeded per case: the node
implementation reads `crypto.randomBytes` off the module object at call time, so patching that function
reaches it; a `vi.mock` of `crypto` would not reach modules the setup file already loaded. The key
ID `uuid` is the setup file's own counter. The server's reply to `/user-get-key` is the case's record
(through upstream's own mock sync server), the preferences are the real module's, asyncStorage is the
setup file's automock (the stored key is read from the calls the handler makes), and `resetSync` is a
recorder. A regenerated fixture is byte-identical (`--check`). The manifest records the node version:
node's behaviour on a short tag is a runtime fact.

The only blobs not made by Actual's `encrypt` are the `reencrypt` ops (a 16 or 8 byte IV, a 12 byte
tag), which node:crypto's `createCipheriv` seals as an input; Actual's `decrypt` reads them.

## Cases

162: 28 key, 18 blob, 53 decrypt (a changed blob), 10 sync encode, 22 sync decode, 29 key test and
2 key make.

| Group | Pins |
| --- | --- |
| key | ASCII, base64 salt, padded, newline, digits, accents, CJK, emoji, composed and decomposed é, NUL, 127 to 129 byte passwords, long passwords and salts, odd salts. The node and web keys agree. An empty password or salt and a lone surrogate are oracle-only. |
| blob | Empty to 128 KiB plaintexts, every byte value, a protobuf message, UUID and long key IDs, a non-ASCII key. Actual opens its own; node and web seal identically and open each other's. |
| decrypt | A flipped bit in the ciphertext, tag or IV; shorter or longer ciphertext, tag and IV; another blob's ciphertext or tag; the wrong key and a one-bit-off key; a 16 and a 31 byte key; algorithm names; missing, null and number meta fields; URL-safe, unpadded and spaced base64; extra meta fields. |
| syncEncode | One, three and no messages, Unicode, an empty and a 20 000 character value, a plaintext budget, a key loaded but not selected, a key ID with no key. |
| syncDecode | Encrypted, plaintext and mixed messages, a wrong key, no key, no key ID, tampered data, tag and IV, one bad message among good, garbage and empty content, a 16 byte IV, a short tag, a payload that is not a message, invalid UTF-8 and non-protobuf plaintext. |
| keyTest | The right and wrong password, case, trailing space, decomposed accents, an empty password, a wrong salt, no, empty and malformed test text, missing and altered fields, a key ID, algorithm, IV and tag that differ, extra fields. |
| keyMake | The key ID, salt, test message and upload meta Actual's handler produces. |

## Swift replay

`EncryptionOracleReplayTests.replaysEncryptionCase`:

| Producer | Entry point | Compared with |
| --- | --- | --- |
| `deriveKey` | `ActualBudgetCrypto.deriveKey` | The key `createKey` derives |
| `decrypt` | `ActualEncryptedMetadata.encryptedData` and `ActualBudgetCrypto.decrypt` | Whether Actual's `decrypt` opens the blob, and the plaintext's length and SHA-256 |
| `fileDecrypt` | `BudgetFileManager.decryptStagedDownload` on a staging file | The same |
| `seal` | `ActualBudgetCrypto.encrypt`, then `decrypt` | The sizes of Actual's IV, tag and ciphertext, the algorithm name, and opening the result |
| `request` | `SyncClient.pushAndPull`, the first request a recording transport sees | Actual's `encode`: the request's group, file, key ID and `since`, each envelope's timestamp, flag, sizes, and the message bytes it opens to |
| `pull` | `SyncClient.pullAndApply`, then `messages_crdt` | Actual's `decode`: the messages, or a refusal |
| `keyTest` | `ActualBudgetCrypto.validateUserKeyResponse` | The key test handler: unlocked, and the key ID and key it stores |
| `registration` | `ActualBudgetRegistrationKeySet.make` | The shape of key-make's salt and test message, and of an upload's meta |

Where Actual and Actualist differ, each difference is attributed with `withKnownIssue("OP-nn: …")`
and listed in `config/parity/known-divergences.json`.

## Limits

- Actualist's IV comes from `SecRandomCopyBytes` and has no seam. What it seals is checked for shape and
  for opening with its own `decrypt`, and the test message and archive `ActualBudgetRegistrationKeySet`
  makes are checked for shape (key and algorithm names, sizes, base64 values); Actual's `decrypt` is
  never run on bytes Actualist wrote.
- Actualist has no import or export of a base64 key: it derives the key and keeps the bytes in the
  keychain. `importKey`/`exportKey` are recorded (the base64 comes back unchanged) and not replayed.
- The key ID that chooses the key before a decrypt (Actual's `missing-key`) is a store and keychain
  matter: `decrypt-meta-key-id-unknown` and `decrypt-meta-key-id-missing` are oracle-only.
- Actualist has no state in which a key is loaded but its ID is not selected, or the reverse. The
  `request` and `pull` replays leave the context out when the case has no key ID; a key ID with no key
  is replayed as it is, and both refuse to encode.
- A key test whose text is not JSON, and one whose fields are missing, are all "not unlocked" for
  Actualist. Actual separates `decrypt-failure`, `old-key-style` and a throw; only the outcome is compared.
- The `pull` replay applies the messages to a starter database and reads `messages_crdt`; the merkle is
  left empty so the re-pull loop does not run. `fileDecrypt` of an empty plaintext is compared as it is.
- The server's own endpoints (`/user-get-key`, `/user-create-key`, upload and download) are not run.
- The web implementation's answers are recorded for every blob and changed blob (`web`) and compared
  only by the generator (it must seal the same bytes as the node implementation); the replay follows the
  node implementation, which the desktop app and the API use.
