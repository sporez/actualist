// The encryption plan: pure input, no expectation from Actual. runner.template runs every case through
// Actual's real code (README.md lists the sources) and decides nothing itself.
//
// Kinds of case:
//
// - KEY_CASES: a password and a salt. Actual's `createKey` (the key the budget is encrypted with).
// - ENCRYPT_CASES: a password, salt, key ID and plaintext. Actual's `encrypt` with every random byte
//   drawn from a stream seeded by the case id, so the IV and the ciphertext are reproducible.
// - DECRYPT_CASES: one ENCRYPT_CASE's blob changed by `ops` (a flipped bit, a shorter tag, another key,
//   a different meta field). Actual's `decrypt` of the changed blob, the same call the budget download
//   and the key test make.
// - SYNC_ENCODE_CASES: messages through the sync encoder (`encode`): the SyncRequest with the key ID
//   and each message sealed in a MessageEnvelope.
// - SYNC_DECODE_CASES: a SyncResponse of envelopes through the sync decoder (`decode`).
// - KEY_TEST_CASES: the server's key record (id, salt, test) and a password through Actual's real
//   `key-test` handler. The record starts as the output of Actual's real `key-make` handler.
// - KEY_MAKE_CASES: Actual's real `key-make` handler, with the key, salt and test message it produces.
//
// All data is synthetic. Bytes are written as hex or base64.
export const SEED_PREFIX = 'actualist-encryption';

// Text as the fixture stores it. JSON written by JSON.stringify keeps a lone UTF-16 surrogate as a
// \\ud800 escape that Foundation's reader rejects (and the whole file with it), so such text is
// stored as its UTF-16 code units.
export const portable = value =>
  typeof value === 'string' && !value.isWellFormed()
    ? { utf16: Array.from({ length: value.length }, (_, index) => value.charCodeAt(index)) }
    : value;

const b64 = text => Buffer.from(text, 'utf8').toString('base64');
// The protobuf bytes of a sync Message (dataset 1, row 2, column 3, value 4), as hex. The value is
// given as hex so a case can carry bytes that are not UTF-8.
const field = (number, bytes) => `${((number << 3) | 2).toString(16).padStart(2, '0')}${bytes.length.toString(16).padStart(2, '0')}${Buffer.from(bytes).toString('hex')}`;
const protoMessage = (dataset, row, column, valueHex) => field(1, Buffer.from(dataset)) + field(2, Buffer.from(row)) + field(3, Buffer.from(column)) + field(4, Buffer.from(valueHex, 'hex'));
const ramp = length => ({ ramp: length });
const text = value => ({ utf8: value });
const hex = value => ({ hex: value });

export const BASE_KEY = { id: 'key-1', password: 'synthetic-password-1', salt: b64('synthetic-salt-32-bytes-for-tests!') };

// A key of the plan: the password and salt Actual's createKey reads.
const keyCase = (id, description, fields) => ({ id, description, ...fields });

export const KEY_CASES = [
  keyCase('ascii', 'a short password and salt', { password: 'synthetic-password', salt: 'synthetic-salt' }),
  keyCase('base64-salt-44', "a salt like the one key-make stores: 32 random bytes as 44 base64 characters", {
    password: 'correct horse battery staple',
    salt: b64('synthetic-salt-32-bytes-for-tests!'),
  }),
  keyCase('password-one-char', 'a one character password', { password: 'x', salt: 'synthetic-salt' }),
  keyCase('password-spaces', 'spaces inside a password', { password: 'two words and more', salt: 'synthetic-salt' }),
  keyCase('password-padded', 'leading and trailing spaces are part of the password', { password: '  padded  ', salt: 'synthetic-salt' }),
  keyCase('password-newline', 'a newline in the password', { password: 'line one\nline two', salt: 'synthetic-salt' }),
  keyCase('password-tab', 'a tab in the password', { password: 'tab\tseparated', salt: 'synthetic-salt' }),
  keyCase('password-numeric', 'a password of digits', { password: '123456', salt: 'synthetic-salt' }),
  keyCase('password-latin', 'accented Latin letters', { password: 'pässwörd-ñandú', salt: 'synthetic-salt' }),
  keyCase('password-cjk', 'CJK characters', { password: '密码日本語パスワード', salt: 'synthetic-salt' }),
  keyCase('password-emoji', 'emoji, outside the basic plane', { password: '🔐key🙂', salt: 'synthetic-salt' }),
  keyCase('password-nfc', 'é as one composed code point', { password: 'café', salt: 'synthetic-salt' }),
  keyCase('password-nfd', 'é as e and a combining accent: a different key from the composed one', { password: 'café', salt: 'synthetic-salt' }),
  keyCase('password-quote-backslash', 'a quote and a backslash', { password: '"quoted"\\path', salt: 'synthetic-salt' }),
  keyCase('password-nul', 'a NUL character inside the password', { password: 'a\u0000b', salt: 'synthetic-salt' }),
  keyCase('password-127', 'a 127 byte password (under the HMAC block size)', { password: 'p'.repeat(127), salt: 'synthetic-salt' }),
  keyCase('password-128', 'a 128 byte password (exactly the SHA-512 block size)', { password: 'p'.repeat(128), salt: 'synthetic-salt' }),
  keyCase('password-129', 'a 129 byte password (hashed before use as the HMAC key)', { password: 'p'.repeat(129), salt: 'synthetic-salt' }),
  keyCase('password-1000', 'a 1000 character password', { password: 'long-password-'.repeat(72).slice(0, 1000), salt: 'synthetic-salt' }),
  keyCase('salt-one-char', 'a one character salt', { password: 'synthetic-password', salt: 's' }),
  keyCase('salt-spaces', 'a salt with spaces', { password: 'synthetic-password', salt: 'salt with spaces' }),
  keyCase('salt-unicode', 'a non-ASCII salt', { password: 'synthetic-password', salt: 'sälz-塩-🧂' }),
  keyCase('salt-numeric', 'a salt of digits', { password: 'synthetic-password', salt: '0123456789' }),
  keyCase('salt-200', 'a 200 character salt', { password: 'synthetic-password', salt: 'long-salt-'.repeat(20) }),
  keyCase('password-equals-salt', 'the same text as password and salt', { password: 'same-text', salt: 'same-text' }),
  keyCase('password-empty', 'an empty password: the node implementation uses a random secret instead', {
    password: '',
    salt: 'synthetic-salt',
    oracleOnly: "Actual's node implementation (createKeyBuffer) replaces an empty secret with random bytes, so the key is not reproducible; the web implementation derives from the empty password (recorded as web). Actualist's key-make refuses an empty password.",
  }),
  keyCase('salt-empty', 'an empty salt: the node implementation uses a random salt instead', {
    password: 'synthetic-password',
    salt: '',
    oracleOnly: "Actual's node implementation replaces an empty salt with random bytes, so the key is not reproducible; the web implementation derives from the empty salt (recorded as web).",
  }),
  keyCase('password-lone-surrogate', 'a lone UTF-16 surrogate: Buffer.from writes U+FFFD for it', {
    password: 'lone\ud800surrogate',
    salt: 'synthetic-salt',
    oracleOnly: 'A Swift String cannot hold a lone surrogate, so the password cannot be built; Actual derives the key from its U+FFFD replacement.',
  }),
];

// Blob plaintexts.
const ENCRYPT = (id, description, plaintext, fields = {}) => ({
  id,
  description,
  key: BASE_KEY,
  plaintext,
  ...fields,
});

export const ENCRYPT_CASES = [
  ENCRYPT('empty', 'no bytes', hex('')),
  ENCRYPT('one-byte', 'one byte', hex('7a')),
  ENCRYPT('short-ascii', 'the word hello', text('hello')),
  ENCRYPT('block-16', 'exactly one AES block', ramp(16)),
  ENCRYPT('block-17', 'one block and a byte', ramp(17)),
  ENCRYPT('block-32', 'two blocks', ramp(32)),
  ENCRYPT('utf8-text', 'UTF-8 text with accents, CJK and emoji', text('héllo wörld — ✓ 日本語 🙂')),
  ENCRYPT('every-byte', 'all 256 byte values', hex(Array.from({ length: 256 }, (_, index) => index.toString(16).padStart(2, '0')).join(''))),
  ENCRYPT('zeros-64', '64 zero bytes', hex('00'.repeat(64))),
  ENCRYPT('sync-message', 'the bytes of a protobuf Message (dataset, row, column, value)', hex(protoMessage('payees', 'p1', 'name', Buffer.from('S:Synthetic').toString('hex')))),
  ENCRYPT('ramp-1000', '1000 bytes', ramp(1000)),
  ENCRYPT('ramp-4096', '4096 bytes', ramp(4096)),
  ENCRYPT('ramp-131072', '128 KiB, the size class of a small budget archive', ramp(131072)),
  ENCRYPT('urlsafe-iv', 'a blob whose IV in base64 contains a + or / (the seed is chosen for that)', text('url safe iv'), { seed: 'urlsafe-iv-0' }),
  ENCRYPT('key-id-uuid', 'a UUID key ID', text('keyed by a uuid'), { key: { ...BASE_KEY, id: '7f3c1d2e-9a4b-4c5d-8e6f-0a1b2c3d4e5f' } }),
  ENCRYPT('key-id-long', 'a 200 character key ID', text('keyed by a long id'), { key: { ...BASE_KEY, id: 'k'.repeat(200) } }),
  ENCRYPT('key-unicode-password', 'a key from a non-ASCII password and salt', text('unicode key'), {
    key: { id: 'key-unicode', password: 'pässwörd-日本語-🔐', salt: 'sälz-塩' },
  }),
  ENCRYPT('key-other', 'a second key, used as the wrong key', text('other key'), {
    key: { id: 'key-2', password: 'synthetic-password-2', salt: b64('another-synthetic-salt-for-tests') },
  }),
];

// DECRYPT_CASES. `of` names an ENCRYPT_CASE; `ops` change its blob in order.
//   flip {field, index, bit}            field value (ciphertext), iv or authTag; index may be 'last'
//   keep {field, length}                the first `length` bytes of the field
//   append {field, hex}                 bytes added to the end of the field
//   set {field, hex}                    the field's bytes replaced
//   raw {field, value}                  the meta field (iv, authTag, algorithm, keyId) set to this JSON value
//   drop {field}                        the meta field removed
//   extra {fields}                      more fields in meta
//   reencrypt {ivBytes?, authTagBytes?} the plaintext sealed again by node:crypto with a different IV or tag size
//   swapTag {from}                      the tag of another case's blob
//   swapValue {from}                    the ciphertext of another case's blob
//   otherKey {from}                     decrypted with the key of another case
//   keyBytes {length}                   the key cut to its first `length` bytes
//   keyFlip {index, bit}                the key with one bit flipped
//   encodeTag {style}                   the tag's base64 text written differently: unpadded, newline, spaces
//   encodeIV {style}                    the IV's base64 text written differently: urlsafe
const op = (name, fields) => ({ op: name, ...fields });
const DECRYPT = (id, description, of, ops, fields = {}) => ({ id, description, of, ops, ...fields });

export const DECRYPT_CASES = [
  DECRYPT('untouched', 'the blob as Actual sealed it', 'short-ascii', []),
  DECRYPT('untouched-empty', 'an empty plaintext as Actual sealed it', 'empty', []),
  DECRYPT('ciphertext-first-bit', 'a flipped bit in the first ciphertext byte', 'short-ascii', [op('flip', { field: 'value', index: 0, bit: 0 })]),
  DECRYPT('ciphertext-last-bit', 'a flipped bit in the last ciphertext byte', 'short-ascii', [op('flip', { field: 'value', index: 'last', bit: 7 })]),
  DECRYPT('ciphertext-flip-large', 'a flipped bit in the middle of a 128 KiB ciphertext', 'ramp-131072', [op('flip', { field: 'value', index: 65536, bit: 3 })]),
  DECRYPT('tag-first-bit', 'a flipped bit in the first tag byte', 'short-ascii', [op('flip', { field: 'authTag', index: 0, bit: 0 })]),
  DECRYPT('tag-last-bit', 'a flipped bit in the last tag byte', 'short-ascii', [op('flip', { field: 'authTag', index: 'last', bit: 7 })]),
  DECRYPT('tag-flip-empty-plaintext', 'a flipped tag bit on an empty plaintext', 'empty', [op('flip', { field: 'authTag', index: 3, bit: 2 })]),
  DECRYPT('iv-first-bit', 'a flipped bit in the first IV byte', 'short-ascii', [op('flip', { field: 'iv', index: 0, bit: 0 })]),
  DECRYPT('iv-last-bit', 'a flipped bit in the last IV byte', 'short-ascii', [op('flip', { field: 'iv', index: 'last', bit: 7 })]),
  DECRYPT('ciphertext-truncated-1', 'the ciphertext one byte shorter', 'short-ascii', [op('keep', { field: 'value', length: 4 })]),
  DECRYPT('ciphertext-extended-1', 'the ciphertext one byte longer', 'short-ascii', [op('append', { field: 'value', hex: '00' })]),
  DECRYPT('ciphertext-emptied', 'the ciphertext removed from a non-empty blob', 'short-ascii', [op('set', { field: 'value', hex: '' })]),
  DECRYPT('ciphertext-added-to-empty', 'a byte added to the ciphertext of an empty plaintext', 'empty', [op('append', { field: 'value', hex: '00' })]),
  DECRYPT('ciphertext-of-another-blob', 'the ciphertext of another blob under this blob\'s IV and tag', 'short-ascii', [op('swapValue', { from: 'utf8-text' })]),
  DECRYPT('tag-of-another-blob', 'the tag of another blob', 'short-ascii', [op('swapTag', { from: 'utf8-text' })]),
  DECRYPT('tag-empty', 'an empty tag', 'short-ascii', [op('set', { field: 'authTag', hex: '' })]),
  DECRYPT('tag-all-zero', 'a tag of 16 zero bytes', 'short-ascii', [op('set', { field: 'authTag', hex: '00'.repeat(16) })]),
  DECRYPT('tag-truncated-15', 'the real tag cut to 15 bytes', 'short-ascii', [op('keep', { field: 'authTag', length: 15 })]),
  DECRYPT('tag-truncated-12', 'the real tag cut to 12 bytes', 'short-ascii', [op('keep', { field: 'authTag', length: 12 })]),
  DECRYPT('tag-truncated-8', 'the real tag cut to 8 bytes', 'short-ascii', [op('keep', { field: 'authTag', length: 8 })]),
  DECRYPT('tag-extended-17', 'the real tag with a zero byte added', 'short-ascii', [op('append', { field: 'authTag', hex: '00' })]),
  DECRYPT('tag-sealed-12-bytes', 'a blob sealed with a 12 byte tag', 'short-ascii', [op('reencrypt', { authTagBytes: 12 })]),
  DECRYPT('iv-empty', 'an empty IV', 'short-ascii', [op('set', { field: 'iv', hex: '' })]),
  DECRYPT('iv-8-bytes', 'the real IV cut to 8 bytes', 'short-ascii', [op('keep', { field: 'iv', length: 8 })]),
  DECRYPT('iv-11-bytes', 'the real IV cut to 11 bytes', 'short-ascii', [op('keep', { field: 'iv', length: 11 })]),
  DECRYPT('iv-13-bytes', 'the real IV with a zero byte added', 'short-ascii', [op('append', { field: 'iv', hex: '00' })]),
  DECRYPT('iv-sealed-16-bytes', 'a blob sealed with a 16 byte IV', 'short-ascii', [op('reencrypt', { ivBytes: 16 })]),
  DECRYPT('iv-sealed-8-bytes', 'a blob sealed with an 8 byte IV', 'short-ascii', [op('reencrypt', { ivBytes: 8 })]),
  DECRYPT('wrong-key', 'decrypted with another password\'s key', 'short-ascii', [op('otherKey', { from: 'key-other' })]),
  DECRYPT('wrong-key-bit', 'the right key with one bit flipped', 'short-ascii', [op('keyFlip', { index: 0, bit: 0 })]),
  DECRYPT('key-16-bytes', 'the key cut to 16 bytes', 'short-ascii', [op('keyBytes', { length: 16 })]),
  DECRYPT('key-31-bytes', 'the key cut to 31 bytes', 'short-ascii', [op('keyBytes', { length: 31 })]),
  DECRYPT('algorithm-uppercase', 'the algorithm named AES-256-GCM', 'short-ascii', [op('raw', { field: 'algorithm', value: 'AES-256-GCM' })]),
  DECRYPT('algorithm-cbc', 'the algorithm named aes-256-cbc', 'short-ascii', [op('raw', { field: 'algorithm', value: 'aes-256-cbc' })]),
  DECRYPT('algorithm-128-gcm', 'the algorithm named aes-128-gcm', 'short-ascii', [op('raw', { field: 'algorithm', value: 'aes-128-gcm' })]),
  DECRYPT('algorithm-unknown', 'an unknown algorithm name', 'short-ascii', [op('raw', { field: 'algorithm', value: 'rot13' })]),
  DECRYPT('algorithm-missing', 'no algorithm in the meta', 'short-ascii', [op('drop', { field: 'algorithm' })]),
  DECRYPT('algorithm-null', 'a null algorithm', 'short-ascii', [op('raw', { field: 'algorithm', value: null })]),
  DECRYPT('iv-missing', 'no IV in the meta', 'short-ascii', [op('drop', { field: 'iv' })]),
  DECRYPT('iv-null', 'a null IV', 'short-ascii', [op('raw', { field: 'iv', value: null })]),
  DECRYPT('iv-number', 'an IV that is a number', 'short-ascii', [op('raw', { field: 'iv', value: 5 })]),
  DECRYPT('iv-empty-text', 'an empty IV text', 'short-ascii', [op('raw', { field: 'iv', value: '' })]),
  DECRYPT('iv-not-base64', 'an IV of characters that are not base64', 'short-ascii', [op('raw', { field: 'iv', value: '!!!!!!!!!!!!' })]),
  DECRYPT('iv-urlsafe', 'the IV written with the URL-safe base64 alphabet', 'urlsafe-iv', [op('encodeIV', { style: 'urlsafe' })]),
  DECRYPT('tag-missing', 'no tag in the meta', 'short-ascii', [op('drop', { field: 'authTag' })]),
  DECRYPT('tag-null', 'a null tag', 'short-ascii', [op('raw', { field: 'authTag', value: null })]),
  DECRYPT('tag-unpadded', 'the tag written without its base64 padding', 'short-ascii', [op('encodeTag', { style: 'unpadded' })]),
  DECRYPT('tag-trailing-newline', 'the tag followed by a newline', 'short-ascii', [op('encodeTag', { style: 'newline' })]),
  DECRYPT('tag-spaces', 'spaces inside the tag text', 'short-ascii', [op('encodeTag', { style: 'spaces' })]),
  DECRYPT('meta-extra-fields', 'extra fields in the meta', 'short-ascii', [op('extra', { fields: { note: 'ignored', version: 2 } })]),
  DECRYPT('meta-key-id-unknown', 'a key ID Actual has not loaded', 'short-ascii', [op('raw', { field: 'keyId', value: 'not-loaded' })], {
    oracleOnly: "Actual picks the key by the meta's key ID inside decrypt (missing-key). Actualist's primitive takes the key bytes; the key is chosen from the file's key ID by the store before any decrypt, which needs a keychain and a server transport.",
  }),
  DECRYPT('meta-key-id-missing', 'no key ID in the meta', 'short-ascii', [op('drop', { field: 'keyId' })], {
    oracleOnly: "Actual picks the key by the meta's key ID inside decrypt (missing-key). Actualist's primitive takes the key bytes; the key is chosen from the file's key ID by the store before any decrypt.",
  }),
];

// Sync messages. Values are Actual's serialized cell values.
const message = (index, fields = {}) => ({
  timestamp: `2026-12-01T10:00:0${index}.000Z-0000-aaaaaaaaaaaaaaaa`,
  dataset: 'payees',
  row: `p-${index}`,
  column: 'name',
  value: `S:Payee ${index}`,
  ...fields,
});

export const SYNC_ENCODE_CASES = [
  { id: 'single', description: 'one message, the budget has a key', key: BASE_KEY, usesKey: true, messages: [message(1)] },
  { id: 'three', description: 'three messages, the budget has a key', key: BASE_KEY, usesKey: true, messages: [message(1), message(2), message(3, { column: 'tombstone', value: '0:' })] },
  { id: 'no-messages', description: 'no messages, the budget has a key', key: BASE_KEY, usesKey: true, messages: [] },
  { id: 'unicode', description: 'non-ASCII text in every field', key: BASE_KEY, usesKey: true, messages: [message(1, { row: 'p-é', value: 'S:Café 日本語 🙂' })] },
  { id: 'empty-value', description: 'an empty value', key: BASE_KEY, usesKey: true, messages: [message(1, { value: '' })] },
  { id: 'large-value', description: 'a 20000 character value', key: BASE_KEY, usesKey: true, messages: [message(1, { value: `S:${'long note '.repeat(2000)}` })] },
  { id: 'numeric-value', description: 'a numeric value', key: BASE_KEY, usesKey: true, messages: [message(1, { dataset: 'transactions', column: 'amount', value: 'N:-4250' })] },
  { id: 'plaintext', description: 'a budget without a key', key: null, usesKey: false, messages: [message(1), message(2)] },
  { id: 'key-loaded-not-selected', description: 'a key is loaded but the budget names no key ID', key: BASE_KEY, usesKey: false, messages: [message(1)] },
  { id: 'key-named-not-loaded', description: 'the budget names a key ID, but no key is loaded', key: null, usesKey: true, loadedKeyID: 'key-1', messages: [message(1)] },
];

// Envelopes for the decoder. Each is built by Actual's own encoder (`encrypted`, `plaintext`) or from raw bytes.
//   mutate: {op:'flip', part:'data'|'iv'|'authTag', index, bit} on the EncryptedData inside the envelope
//           {op:'keep', part, length}, {op:'set', part, hex}, {op:'reencrypt', ivBytes}
//           {op:'content', hex} replaces the envelope content
const env = (id, fields = {}) => ({ id, kind: 'encrypted', message: message(Number(id.slice(-1)) || 1), ...fields });

export const SYNC_DECODE_CASES = [
  { id: 'one-encrypted', description: 'one encrypted message', key: BASE_KEY, prefsKeyID: 'key-1', loaded: true, envelopes: [env('e1')] },
  { id: 'three-encrypted', description: 'three encrypted messages', key: BASE_KEY, prefsKeyID: 'key-1', loaded: true, envelopes: [env('e1'), env('e2'), env('e3')] },
  { id: 'empty-response', description: 'a response with no messages', key: BASE_KEY, prefsKeyID: 'key-1', loaded: true, envelopes: [] },
  { id: 'unicode', description: 'non-ASCII text in an encrypted message', key: BASE_KEY, prefsKeyID: 'key-1', loaded: true, envelopes: [env('e1', { message: message(1, { row: 'p-é', value: 'S:Café 日本語 🙂' }) })] },
  { id: 'plaintext-no-key', description: 'plaintext messages in a budget without a key', key: null, prefsKeyID: null, loaded: false, envelopes: [env('e1', { kind: 'plaintext' }), env('e2', { kind: 'plaintext' })] },
  { id: 'plaintext-in-encrypted-budget', description: 'a plaintext message in a budget with a key', key: BASE_KEY, prefsKeyID: 'key-1', loaded: true, envelopes: [env('e1', { kind: 'plaintext' })] },
  { id: 'mixed', description: 'plaintext and encrypted messages together', key: BASE_KEY, prefsKeyID: 'key-1', loaded: true, envelopes: [env('e1', { kind: 'plaintext' }), env('e2'), env('e3', { kind: 'plaintext' })] },
  { id: 'wrong-key', description: 'messages sealed with another key under the same key ID', key: BASE_KEY, sealedWith: { id: 'key-1', password: 'synthetic-password-2', salt: b64('another-synthetic-salt-for-tests') }, prefsKeyID: 'key-1', loaded: true, envelopes: [env('e1')] },
  { id: 'key-not-loaded', description: 'the budget names a key ID but no key is loaded', key: BASE_KEY, prefsKeyID: 'key-1', loaded: false, envelopes: [env('e1')] },
  { id: 'no-key-id', description: 'an encrypted message in a budget that names no key ID', key: BASE_KEY, prefsKeyID: null, loaded: true, envelopes: [env('e1')] },
  { id: 'tampered-data', description: 'a flipped bit in the ciphertext', key: BASE_KEY, prefsKeyID: 'key-1', loaded: true, envelopes: [env('e1', { mutate: { op: 'flip', part: 'data', index: 0, bit: 0 } })] },
  { id: 'tampered-tag', description: 'a flipped bit in the tag', key: BASE_KEY, prefsKeyID: 'key-1', loaded: true, envelopes: [env('e1', { mutate: { op: 'flip', part: 'authTag', index: 0, bit: 0 } })] },
  { id: 'tampered-iv', description: 'a flipped bit in the IV', key: BASE_KEY, prefsKeyID: 'key-1', loaded: true, envelopes: [env('e1', { mutate: { op: 'flip', part: 'iv', index: 0, bit: 0 } })] },
  { id: 'one-bad-among-good', description: 'one tampered message among good ones', key: BASE_KEY, prefsKeyID: 'key-1', loaded: true, envelopes: [env('e1'), env('e2', { mutate: { op: 'flip', part: 'data', index: 1, bit: 1 } }), env('e3')] },
  { id: 'content-garbage', description: 'encrypted content that is not an EncryptedData message', key: BASE_KEY, prefsKeyID: 'key-1', loaded: true, envelopes: [env('e1', { mutate: { op: 'content', hex: 'ffffffffffffffff' } })] },
  { id: 'content-empty', description: 'an encrypted envelope with no content', key: BASE_KEY, prefsKeyID: 'key-1', loaded: true, envelopes: [env('e1', { mutate: { op: 'content', hex: '' } })] },
  { id: 'iv-16-bytes', description: 'a message sealed with a 16 byte IV', key: BASE_KEY, prefsKeyID: 'key-1', loaded: true, envelopes: [env('e1', { mutate: { op: 'reencrypt', ivBytes: 16 } })] },
  { id: 'iv-empty', description: 'an empty IV', key: BASE_KEY, prefsKeyID: 'key-1', loaded: true, envelopes: [env('e1', { mutate: { op: 'set', part: 'iv', hex: '' } })] },
  { id: 'tag-truncated-8', description: 'the tag cut to 8 bytes', key: BASE_KEY, prefsKeyID: 'key-1', loaded: true, envelopes: [env('e1', { mutate: { op: 'keep', part: 'authTag', length: 8 } })] },
  { id: 'decrypts-to-garbage', description: 'a validly sealed payload that is not a Message', key: BASE_KEY, prefsKeyID: 'key-1', loaded: true, envelopes: [env('e1', { kind: 'sealed-bytes', hex: 'ffffffffffffffffffff' })] },
  { id: 'plaintext-invalid-utf8', description: 'a plaintext message whose value is not valid UTF-8', key: null, prefsKeyID: null, loaded: false, envelopes: [env('e1', { kind: 'plaintext-bytes', hex: protoMessage('payees', 'p1', 'name', '53ffee') })] },
  { id: 'plaintext-garbage', description: 'a plaintext message that is not protobuf', key: null, prefsKeyID: null, loaded: false, envelopes: [env('e1', { kind: 'plaintext-bytes', hex: 'ffffffffffff' })] },
];

// KEY_TEST_CASES run the real key-make handler for `maker`, then change the server's record.
//   record: {salt?, id?, test?} replaces those fields; `test` may be a string (the raw text) or a
//           mutation {op, ...} of the parsed test content:
//             {op:'meta', field, value}, {op:'dropMeta', field}, {op:'topLevel', field, value}, {op:'dropTop', field},
//             {op:'value', value}, {op:'rawText', text}, {op:'tagKeep', length}, {op:'ivSealed', ivBytes}
const KEY_TEST = (id, description, fields = {}) => ({ id, description, maker: 'base', password: BASE_KEY.password, ...fields });
export const KEY_MAKERS = {
  base: { password: BASE_KEY.password },
  unicode: { password: 'pässwörd-日本語-🔐' },
};

export const KEY_TEST_CASES = [
  KEY_TEST('good-password', 'the right password'),
  KEY_TEST('good-password-unicode', 'the right non-ASCII password', { maker: 'unicode', password: KEY_MAKERS.unicode.password }),
  KEY_TEST('wrong-password', 'another password', { password: 'synthetic-password-2' }),
  KEY_TEST('password-case', 'the right password in another case', { password: BASE_KEY.password.toUpperCase() }),
  KEY_TEST('password-trailing-space', 'the right password with a trailing space', { password: `${BASE_KEY.password} ` }),
  KEY_TEST('password-nfd', 'the non-ASCII password with its accents decomposed', { maker: 'unicode', password: KEY_MAKERS.unicode.password.normalize('NFD') }),
  KEY_TEST('password-empty', 'an empty password: the node implementation uses a random secret', { password: '' }),
  KEY_TEST('wrong-salt', 'a different salt from the server', { record: { salt: b64('a-different-salt-from-the-server!') } }),
  KEY_TEST('test-missing', 'a key without a test message (an old key)', { record: { test: null } }),
  KEY_TEST('test-empty-text', 'an empty test message text', { record: { test: '' } }),
  KEY_TEST('test-not-json', 'a test message that is not JSON', { record: { test: { op: 'rawText', text: 'not json' } } }),
  KEY_TEST('test-json-null', 'a test message that is JSON null', { record: { test: { op: 'rawText', text: 'null' } } }),
  KEY_TEST('test-json-array', 'a test message that is a JSON array', { record: { test: { op: 'rawText', text: '[]' } } }),
  KEY_TEST('test-json-empty-object', 'a test message that is an empty object', { record: { test: { op: 'rawText', text: '{}' } } }),
  KEY_TEST('test-value-missing', 'no value in the test message', { record: { test: { op: 'dropTop', field: 'value' } } }),
  KEY_TEST('test-value-not-base64', 'a value that is not base64', { record: { test: { op: 'value', value: '***not base64***' } } }),
  KEY_TEST('test-value-tampered', 'a value with one bit flipped', { record: { test: { op: 'flipValue', index: 0, bit: 0 } } }),
  KEY_TEST('test-meta-missing', 'no meta in the test message', { record: { test: { op: 'dropTop', field: 'meta' } } }),
  KEY_TEST('test-meta-key-id-differs', 'a meta key ID that is not the record\'s key ID', { record: { test: { op: 'meta', field: 'keyId', value: 'another-key-id' } } }),
  KEY_TEST('test-meta-key-id-missing', 'no key ID in the meta', { record: { test: { op: 'dropMeta', field: 'keyId' } } }),
  KEY_TEST('test-meta-algorithm-uppercase', 'the algorithm named AES-256-GCM', { record: { test: { op: 'meta', field: 'algorithm', value: 'AES-256-GCM' } } }),
  KEY_TEST('test-meta-algorithm-other', 'the algorithm named aes-256-cbc', { record: { test: { op: 'meta', field: 'algorithm', value: 'aes-256-cbc' } } }),
  KEY_TEST('test-meta-algorithm-missing', 'no algorithm in the meta', { record: { test: { op: 'dropMeta', field: 'algorithm' } } }),
  KEY_TEST('test-meta-iv-missing', 'no IV in the meta', { record: { test: { op: 'dropMeta', field: 'iv' } } }),
  KEY_TEST('test-meta-tag-missing', 'no tag in the meta', { record: { test: { op: 'dropMeta', field: 'authTag' } } }),
  KEY_TEST('test-meta-tag-truncated', 'the tag cut to 8 bytes', { record: { test: { op: 'tagKeep', length: 8 } } }),
  KEY_TEST('test-meta-iv-16-bytes', 'a test message sealed with a 16 byte IV', { record: { test: { op: 'ivSealed', ivBytes: 16 } } }),
  KEY_TEST('test-extra-fields', 'extra fields in the test message and its meta', { record: { test: { op: 'extraFields' } } }),
  KEY_TEST('record-id-differs', 'a record ID that is not the meta\'s key ID', { record: { id: 'another-record-id' } }),
];

export const KEY_MAKE_CASES = [
  { id: 'make-base', description: "Actual's key-make for a password: the key ID, the 32 byte salt and the test message it sends", maker: 'base' },
  { id: 'make-unicode', description: "Actual's key-make for a non-ASCII password", maker: 'unicode' },
];

// An upload as cloud-storage makes it: the zip's bytes sealed with the budget key, the meta sent
// in X-ACTUAL-ENCRYPT-META. `archive` names an ENCRYPT_CASE whose plaintext stands for the zip.
export const UPLOAD_SHAPE = { archive: 'ramp-4096' };
