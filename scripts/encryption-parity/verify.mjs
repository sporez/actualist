#!/usr/bin/env node

// Checks the committed encryption fixture without an oracle: manifest pins, generator and helper
// hashes, case identity and input against cases.mjs, the recorded shape of every case, and the
// author's intended states. Regeneration is generate.mjs.
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { dirname, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { oraclePin, pinnedFixtureDirectory } from '../parity/lib/oracle-pin.mjs';
import {
  DECRYPT_CASES,
  ENCRYPT_CASES,
  KEY_CASES,
  KEY_MAKE_CASES,
  KEY_TEST_CASES,
  portable,
  SEED_PREFIX,
  SYNC_DECODE_CASES,
  SYNC_ENCODE_CASES,
} from './cases.mjs';

const scriptPath = fileURLToPath(import.meta.url);
const repositoryRoot = resolve(dirname(scriptPath), '..', '..');
const fixtureDirectory = pinnedFixtureDirectory('Encryption');
const SCHEMA_VERSION = 1;
const contractName = 'encryption-contract.json';
const manifestName = 'encryption-manifest.json';
const helperPaths = [
  'scripts/encryption-parity/cases.mjs',
  'scripts/encryption-parity/runner.template',
  'scripts/parity/lib/oracle-pin.mjs',
  'scripts/parity/lib/fixture-diff.mjs',
  'scripts/parity/lib/oracle-scratch.mjs',
];
const failures = [];
const note = message => failures.push(message);
const sha256 = data => createHash('sha256').update(data).digest('hex');
const sameJSON = (left, right) => JSON.stringify(left) === JSON.stringify(right);
const byteLength = text => Buffer.from(text ?? '', 'base64').length;

const contractBytes = readFileSync(join(fixtureDirectory, contractName));
const contract = JSON.parse(contractBytes.toString('utf8'));
const manifest = JSON.parse(readFileSync(join(fixtureDirectory, manifestName), 'utf8'));

const pin = { tag: oraclePin.tag, commit: oraclePin.commit, packageVersion: oraclePin.packageVersion };
if (manifest.schemaVersion !== SCHEMA_VERSION) note(`manifest schemaVersion is ${manifest.schemaVersion}`);
if (!sameJSON(manifest.actual, pin)) note('manifest actual pin does not match config/parity/oracle-pin.json');
if (!sameJSON(contract.oracle, pin)) note('contract oracle pin does not match config/parity/oracle-pin.json');
if (manifest.generator?.sha256 !== sha256(readFileSync(join(dirname(scriptPath), 'generate.mjs')))) {
  note('generate.mjs changed since the manifest was written');
}
if (!sameJSON(helperPaths, (manifest.helpers ?? []).map(helper => helper.path))) {
  note('manifest helper list does not match verify.mjs helper list');
}
for (const helper of manifest.helpers ?? []) {
  if (sha256(readFileSync(join(repositoryRoot, helper.path))) !== helper.sha256) {
    note(`helper ${helper.path} changed since the manifest was written`);
  }
}
if (manifest.seed !== SEED_PREFIX) note(`manifest seed is ${manifest.seed}`);
if (!/^v\d+\./.test(manifest.runtime?.node ?? '')) note('manifest does not record the node version Actual ran on');
if (!Array.isArray(manifest.sourceFiles) || manifest.sourceFiles.length === 0) note('manifest has no oracle source hashes');
for (const source of manifest.sourceFiles ?? []) {
  if (!/^[0-9a-f]{64}$/.test(source.sha256)) note(`source hash for ${source.path} is malformed`);
}
if (manifest.privacy?.syntheticOnly !== true
    || manifest.privacy?.containsServerCredentials !== false
    || manifest.privacy?.containsPersonalFinancialData !== false) {
  note('manifest privacy block is not synthetic-only');
}

const plannedOracleOnly = [
  ...KEY_CASES.filter(item => item.oracleOnly).map(item => ({ id: `key-${item.id}`, reason: item.oracleOnly })),
  ...DECRYPT_CASES.filter(item => item.oracleOnly).map(item => ({ id: `decrypt-${item.id}`, reason: item.oracleOnly })),
];
if (!sameJSON(manifest.oracleOnly, plannedOracleOnly)) note('manifest oracleOnly does not match cases.mjs');
for (const entry of manifest.oracleOnly ?? []) {
  if (typeof entry.reason !== 'string' || entry.reason.trim() === '') note(`oracle-only case ${entry.id} has no reason`);
}

const planned = [
  ...KEY_CASES.map(item => ({ ...item, kind: 'key', id: `key-${item.id}` })),
  ...ENCRYPT_CASES.map(item => ({ ...item, kind: 'blob', id: `blob-${item.id}` })),
  ...DECRYPT_CASES.map(item => ({ ...item, kind: 'decrypt', id: `decrypt-${item.id}` })),
  ...SYNC_ENCODE_CASES.map(item => ({ ...item, kind: 'syncEncode', id: `sync-encode-${item.id}` })),
  ...SYNC_DECODE_CASES.map(item => ({ ...item, kind: 'syncDecode', id: `sync-decode-${item.id}` })),
  ...KEY_TEST_CASES.map(item => ({ ...item, kind: 'keyTest', id: `key-test-${item.id}` })),
  ...KEY_MAKE_CASES.map(item => ({ ...item, kind: 'keyMake', id: `key-make-${item.id}` })),
];
const fixture = manifest.fixtures?.[0];
const expectedFixturePath = relative(repositoryRoot, join(fixtureDirectory, contractName));
if (manifest.fixtures?.length !== 1 || fixture.path !== expectedFixturePath) note(`manifest fixture entry is not ${expectedFixturePath}`);
if (fixture?.sha256 !== sha256(contractBytes)) note('contract bytes do not match the manifest fixture hash');
if (!sameJSON(fixture?.caseIDs, planned.map(item => item.id))) note('manifest case IDs do not match cases.mjs in order');
if (new Set(planned.map(item => item.id)).size !== planned.length) note('cases.mjs case IDs are not unique');
if (contract.schemaVersion !== SCHEMA_VERSION) note(`contract schemaVersion is ${contract.schemaVersion}`);
if (contract.syntheticData?.only !== true) note('contract is not marked synthetic-only');

const isOutcome = value => typeof value?.ok === 'boolean' && (!value.ok || (Number.isSafeInteger(value.length) && /^[0-9a-f]{64}$/.test(value.sha256)));

function checkKey(record, item, where) {
  if (!sameJSON(record.input?.password, portable(item.password)) || !sameJSON(record.input?.salt, portable(item.salt))) note(`${where}: input differs from cases.mjs`);
  const { electron, web } = record.actual ?? {};
  if (typeof web?.base64 !== 'string') note(`${where}: no web key recorded`);
  if (typeof electron?.base64 !== 'string' || byteLength(electron.base64) !== 32) note(`${where}: the node key is not 32 bytes`);
  const empty = item.password === '' || item.salt === '';
  if (electron?.reproducible !== !empty) note(`${where}: reproducible is ${electron?.reproducible}`);
  if (!empty && electron?.base64 !== web?.base64) note(`${where}: the node and web keys differ`);
  if (electron?.serialized?.base64 !== electron?.base64) note(`${where}: the exported key is not the derived key`);
}

function checkBlob(record, item, where) {
  if (!sameJSON(record.input?.key, item.key) || !sameJSON(record.input?.plaintext, item.plaintext)) note(`${where}: input differs from cases.mjs`);
  const { sealed, actual } = record;
  if (!isOutcome(actual?.roundTrip) || !actual.roundTrip.ok || actual.roundTrip.sha256 !== actual.plaintext?.sha256) note(`${where}: Actual does not open its own blob`);
  if (byteLength(sealed?.value) !== actual?.plaintext?.length) note(`${where}: ciphertext length is not the plaintext length`);
  if (byteLength(sealed?.meta?.iv) !== 12 || byteLength(sealed?.meta?.authTag) !== 16) note(`${where}: iv or tag size`);
  if (sealed?.meta?.algorithm !== 'aes-256-gcm' || sealed?.meta?.keyId !== item.key.id) note(`${where}: meta algorithm or key id`);
  if (!sameJSON(Object.keys(sealed?.meta ?? {}), ['keyId', 'algorithm', 'iv', 'authTag'])) note(`${where}: meta keys`);
  if (sealed?.header !== JSON.stringify(sealed?.meta)) note(`${where}: header is not the meta as JSON`);
  if (!actual?.web?.sameValue || !actual.web.sameMeta) note(`${where}: web implementation seals differently`);
}

function checkDecrypt(record, item, where) {
  if (!sameJSON(record.input?.ops, item.ops) || record.input?.of !== item.of) note(`${where}: input differs from cases.mjs`);
  if (!isOutcome(record.actual?.node) || !isOutcome(record.actual?.web)) note(`${where}: outcomes are not recorded`);
  if (typeof record.input?.value !== 'string' || typeof record.input?.keyBase64 !== 'string') note(`${where}: blob is not recorded`);
}

function checkSyncEncode(record, item, where) {
  if (!sameJSON(record.input?.messages, item.messages)) note(`${where}: messages differ from cases.mjs`);
  const actual = record.actual ?? {};
  if (actual.ok === true) {
    const envelopes = actual.request?.envelopes ?? [];
    if (envelopes.length !== item.messages.length || actual.plaintexts?.length !== item.messages.length) note(`${where}: envelope count`);
    if (!envelopes.every(envelope => envelope.isEncrypted === item.usesKey)) note(`${where}: envelope encryption flags`);
  } else if (actual.ok !== false || actual.reason !== 'encrypt-failure') {
    note(`${where}: neither a request nor an encrypt-failure`);
  }
}

function checkSyncDecode(record, item, where) {
  if (record.input?.envelopes?.length !== item.envelopes.length) note(`${where}: envelope count differs from cases.mjs`);
  if (record.input?.prefsKeyID !== item.prefsKeyID) note(`${where}: prefs key id differs from cases.mjs`);
  if (typeof record.actual?.ok !== 'boolean') note(`${where}: no outcome`);
}

function checkKeyTest(record, item, where) {
  if (record.input?.password !== item.password) note(`${where}: password differs from cases.mjs`);
  const actual = record.actual ?? {};
  if (typeof actual.unlocked !== 'boolean') note(`${where}: no outcome`);
  if (actual.unlocked && (byteLength(actual.keyBase64) !== 32 || typeof actual.keyId !== 'string')) note(`${where}: unlocked without a stored key`);
  if (!actual.unlocked && !['decrypt-failure', 'old-key-style', 'thrown'].includes(actual.reason)) note(`${where}: reason ${actual.reason}`);
}

function checkKeyMake(record, item, where) {
  const actual = record.actual ?? {};
  if (actual.saltBytes !== 32 || byteLength(actual.salt) !== 32) note(`${where}: salt is not 32 bytes`);
  if (byteLength(actual.keyBase64) !== 32) note(`${where}: key is not 32 bytes`);
  const shape = actual.testShape ?? {};
  if (!sameJSON(shape.keys, ['value', 'meta']) || !sameJSON(shape.metaKeys, ['keyId', 'algorithm', 'iv', 'authTag'])) note(`${where}: test message keys`);
  if (shape.algorithm !== 'aes-256-gcm' || shape.ivBytes !== 12 || shape.authTagBytes !== 16 || !shape.keyIdMatches) note(`${where}: test message meta`);
  if (!sameJSON(actual.upload?.headerKeys, ['keyId', 'algorithm', 'iv', 'authTag']) || actual.upload?.sealedBytes !== actual.upload?.archiveBytes) note(`${where}: upload shape`);
}

if (!Array.isArray(contract.cases) || contract.cases.length !== planned.length) {
  note(`contract has ${contract.cases?.length} cases, cases.mjs has ${planned.length}`);
} else {
  const checkers = { key: checkKey, blob: checkBlob, decrypt: checkDecrypt, syncEncode: checkSyncEncode, syncDecode: checkSyncDecode, keyTest: checkKeyTest, keyMake: checkKeyMake };
  contract.cases.forEach((record, index) => {
    const item = planned[index];
    if (record.id !== item.id || record.kind !== item.kind) {
      note(`case ${index} is ${record.id}, cases.mjs says ${item.id}`);
      return;
    }
    if (record.description !== item.description) note(`${item.id}: description differs from cases.mjs`);
    checkers[item.kind](record, item, item.id);
  });
}

// The author's intent: what must open and what must not.
const byID = Object.fromEntries((contract.cases ?? []).map(record => [record.id, record]));
for (const id of ['untouched', 'untouched-empty', 'meta-extra-fields']) {
  if (byID[`decrypt-${id}`]?.actual?.node?.ok !== true) note(`decrypt-${id}: Actual should open it`);
}
for (const id of ['ciphertext-first-bit', 'tag-first-bit', 'iv-first-bit', 'wrong-key', 'ciphertext-truncated-1']) {
  if (byID[`decrypt-${id}`]?.actual?.node?.ok !== false) note(`decrypt-${id}: Actual should refuse it`);
}
if (byID['key-test-good-password']?.actual?.unlocked !== true) note('key-test-good-password: should unlock');
if (byID['key-test-wrong-password']?.actual?.unlocked !== false) note('key-test-wrong-password: should not unlock');

if (failures.length > 0) {
  for (const failure of failures) console.error(`encryption verify: ${failure}`);
  console.error(`encryption verify failed: ${failures.length} problem(s).`);
  process.exit(1);
}
const counts = kind => contract.cases.filter(record => record.kind === kind).length;
console.log(`Encryption fixture verified: ${contract.cases.length} cases (${counts('key')} key, ${counts('blob')} blob, ${counts('decrypt')} decrypt, ${counts('syncEncode')} sync encode, ${counts('syncDecode')} sync decode, ${counts('keyTest')} key test, ${counts('keyMake')} key make).`);
