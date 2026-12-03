#!/usr/bin/env node

// Generates the encryption fixture from Actual's own code at the pinned release.
// Usage and flow: README.md.
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  assertPinnedOracle,
  hasOracleRoot,
  oraclePin,
  ORACLE_ROOT_VARIABLE,
  pinnedFixtureDirectory,
  pinnedOracleRoot,
} from '../parity/lib/oracle-pin.mjs';
import { compareWithCommitted } from '../parity/lib/fixture-diff.mjs';
import { ignoredRunnerDirectory } from '../parity/lib/oracle-scratch.mjs';
import {
  BASE_KEY,
  DECRYPT_CASES,
  ENCRYPT_CASES,
  KEY_CASES,
  KEY_MAKE_CASES,
  KEY_MAKERS,
  KEY_TEST_CASES,
  portable,
  SEED_PREFIX,
  SYNC_DECODE_CASES,
  SYNC_ENCODE_CASES,
  UPLOAD_SHAPE,
} from './cases.mjs';

const scriptPath = fileURLToPath(import.meta.url);
const scriptDirectory = dirname(scriptPath);
const repositoryRoot = resolve(scriptDirectory, '..', '..');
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
// Pinned in the generator: a different Actual source fails before anything is written.
const expectedSourceHashes = {
  'packages/loot-core/src/server/encryption/index.ts':
    'c7cfce6016a2f77cb569445f4885597c0688f3dec779876f393f2330fd57e506',
  'packages/loot-core/src/server/encryption/encryption-internals.ts':
    '22acc0f35a8c046787ad2ceb7fd577dcdf790e1908e256e81f2857558a706f68',
  'packages/loot-core/src/server/encryption/encryption-internals.electron.ts':
    'dce5441d39e0caba120a5c7cee8d98d99bac186bfd4ddf2d9f377a94c6bc706b',
  'packages/loot-core/src/server/encryption/encryption-internals.api.ts':
    'c75b71a70aa1a1b1292c672e2fd7d9fd6ce9aa94a9bc472241c8c88080b4e560',
  'packages/loot-core/src/server/encryption/app.ts':
    'fa3e2a749b6a75bf77139674fe744010a4ed8a709c19b4db30ed3ec98aa9fd8d',
  'packages/loot-core/src/server/sync/encoder.ts':
    '8ee36e5dd1002dcb0523cb4f8db03a4a7aacd8a757a1a3ddb43dc94614700076',
  'packages/loot-core/src/server/sync/make-test-message.ts':
    '3c6322f2c1b6ee0de44d40ecda91656a0c2547286106a1a04fc90b3aa215df22',
  'packages/loot-core/src/server/cloud-storage.ts':
    '4a0e41f37fbdbb34b7d9fd6e2f79d2331b4d3662a0e52f5f716fb66ff1858942',
  'packages/crdt/src/proto/sync.proto':
    'a32aa72552b449ef380fc1a5e8aad44664488d0a481289713b7c7417dfe30dc7',
  'packages/loot-core/src/mocks/setup.ts':
    '1deb435399c7871a57baea5668474ad2e8290d0925f472a1b971a1832ec18b70',
};

if (!hasOracleRoot()) {
  console.error(`Oracle required: set ${ORACLE_ROOT_VARIABLE} to a clean checkout of Actual ${oraclePin.tag}.`);
  process.exit(2);
}
const checking = process.argv.includes('--check');
const checkout = pinnedOracleRoot();
const fixtureDirectory = pinnedFixtureDirectory('Encryption');
const outputRoot = checking
  ? mkdtempSync(join(tmpdir(), 'actualist-encryption-check-'))
  : resolve(argument('--output') ?? fixtureDirectory);

function argument(name) {
  const index = process.argv.indexOf(name);
  return index === -1 ? null : process.argv[index + 1];
}

function sha256(data) {
  return createHash('sha256').update(data).digest('hex');
}

function run(args, environment, cwd) {
  const result = spawnSync(process.execPath, args, {
    cwd,
    encoding: 'utf8',
    env: environment,
    maxBuffer: 256 * 1024 * 1024,
  });
  if (result.status !== 0) {
    process.stderr.write((result.stdout ?? '').slice(-20000));
    process.stderr.write((result.stderr ?? '').slice(-20000));
    throw new Error(`node ${args.join(' ')} failed with status ${result.status}`);
  }
}

for (const name of ['loot-core']) {
  const version = JSON.parse(readFileSync(join(checkout, `packages/${name}/package.json`), 'utf8')).version;
  if (version !== oraclePin.packageVersion) throw new Error(`Expected ${name} ${oraclePin.packageVersion}, found ${version}`);
}
for (const [path, expectedHash] of Object.entries(expectedSourceHashes)) {
  const sourcePath = join(checkout, path);
  if (!existsSync(sourcePath)) throw new Error(`Pinned source is missing: ${path}`);
  const actualHash = sha256(readFileSync(sourcePath));
  if (actualHash !== expectedHash) throw new Error(`Pinned source hash mismatch for ${path}: ${actualHash}`);
}
const yarnPath = join(checkout, '.yarn/releases/yarn-4.17.1.cjs');
if (!existsSync(yarnPath)) throw new Error('Install the pinned Actual checkout with Yarn 4.17.1 before generating');

// One runner file in the oracle, run once, removed whatever happens. It sits in a git-ignored folder
// of its package, so parallel verifies never see it; a config that is the package's own with
// `include` widened to that folder runs it. Plan and output stay outside the checkout.
function runRunner({ template, packageRelative, runnerName, plan }) {
  const packageRoot = join(checkout, packageRelative);
  const scratch = ignoredRunnerDirectory(checkout, packageRelative);
  const runnerRelative = join(scratch.packageRelative, runnerName);
  const configPath = join(scratch.directory, 'vitest.config.mts');
  const workDirectory = mkdtempSync(join(tmpdir(), 'actualist-encryption-run-'));
  const planPath = join(workDirectory, 'plan.json');
  const outputPath = join(workDirectory, 'records.json');
  const dataDirectory = join(scratch.directory, 'data');
  const runner = readFileSync(join(scriptDirectory, template), 'utf8')
    .replace('__PLAN_PATH__', JSON.stringify(planPath))
    .replace('__OUTPUT_PATH__', JSON.stringify(outputPath));
  const extension = runnerName.slice(runnerName.indexOf('.'));
  const include = `[${JSON.stringify(`${scratch.packageRelative}/*${extension}`)}]`;
  const config = [
    `import base from ${JSON.stringify(join(packageRoot, 'vitest.config.ts'))};`,
    `export default { ...base, test: { ...base.test, include: ${include} } };`,
    '',
  ];
  try {
    mkdirSync(dataDirectory, { recursive: true });
    writeFileSync(planPath, JSON.stringify(plan));
    writeFileSync(join(packageRoot, runnerRelative), runner);
    writeFileSync(configPath, config.join('\n'));
    const environment = { ...process.env, ACTUAL_DATA_DIR: dataDirectory };
    run([yarnPath, 'vitest', '--run', '--root', packageRoot, '--config', configPath, runnerRelative, '--reporter=dot'], environment, packageRoot);
    return JSON.parse(readFileSync(outputPath, 'utf8'));
  } finally {
    scratch.cleanup();
    rmSync(workDirectory, { force: true, recursive: true });
  }
}

assertPinnedOracle(checkout, 'before generating');
const started = Date.now();
const output = runRunner({
  template: 'runner.template',
  packageRelative: 'packages/loot-core',
  runnerName: 'encryption.test.ts',
  plan: {
    seedPrefix: SEED_PREFIX,
    keyCases: KEY_CASES,
    encryptCases: ENCRYPT_CASES,
    decryptCases: DECRYPT_CASES,
    syncEncodeCases: SYNC_ENCODE_CASES,
    syncDecodeCases: SYNC_DECODE_CASES,
    keyMakeCases: KEY_MAKE_CASES,
    keyTestCases: KEY_TEST_CASES,
    makers: KEY_MAKERS,
    uploadShape: UPLOAD_SHAPE,
  },
});
assertPinnedOracle(checkout, 'after generating');
const oracleSeconds = ((Date.now() - started) / 1000).toFixed(1);

const sameIDs = (name, recorded, planned) => {
  if (!Array.isArray(recorded) || recorded.length !== planned.length) {
    throw new Error(`${name} runner returned ${recorded?.length} cases; the plan has ${planned.length}`);
  }
  recorded.forEach((record, index) => {
    if (record.id !== planned[index].id) throw new Error(`${name} order mismatch at ${index}: ${record.id}`);
  });
};
sameIDs('Key', output.keys, KEY_CASES);
sameIDs('Encrypt', output.encrypts, ENCRYPT_CASES);
sameIDs('Decrypt', output.decrypts, DECRYPT_CASES);
sameIDs('SyncEncode', output.syncEncodes, SYNC_ENCODE_CASES);
sameIDs('SyncDecode', output.syncDecodes, SYNC_DECODE_CASES);
sameIDs('KeyMake', output.keyMakes, KEY_MAKE_CASES);
sameIDs('KeyTest', output.keyTests, KEY_TEST_CASES);

const oracleOnly = [];
const records = [];

for (const [index, item] of KEY_CASES.entries()) {
  const recorded = output.keys[index];
  const id = `key-${item.id}`;
  records.push({
    id,
    kind: 'key',
    description: item.description,
    input: { password: portable(item.password), salt: portable(item.salt) },
    actual: { electron: recorded.electron, web: recorded.web },
  });
  if (item.oracleOnly) oracleOnly.push({ id, reason: item.oracleOnly });
}
for (const [index, item] of ENCRYPT_CASES.entries()) {
  const recorded = output.encrypts[index];
  records.push({
    id: `blob-${item.id}`,
    kind: 'blob',
    description: item.description,
    input: { key: item.key, plaintext: item.plaintext },
    sealed: { keyBase64: recorded.keyBase64, keyId: item.key.id, value: recorded.value, meta: recorded.meta, header: recorded.header },
    actual: { plaintext: recorded.plaintext, roundTrip: recorded.roundTrip, web: recorded.web },
  });
}
for (const [index, item] of DECRYPT_CASES.entries()) {
  const recorded = output.decrypts[index];
  const id = `decrypt-${item.id}`;
  records.push({
    id,
    kind: 'decrypt',
    description: item.description,
    input: { of: item.of, ops: item.ops, keyBase64: recorded.keyBase64, keyId: recorded.keyId, value: recorded.value, meta: recorded.meta },
    actual: { node: recorded.node, web: recorded.web },
  });
  if (item.oracleOnly) oracleOnly.push({ id, reason: item.oracleOnly });
}
for (const [index, item] of SYNC_ENCODE_CASES.entries()) {
  const { id: _recordedID, ...recorded } = output.syncEncodes[index];
  records.push({
    id: `sync-encode-${item.id}`,
    kind: 'syncEncode',
    description: item.description,
    input: {
      groupID: 'group-1',
      fileID: 'file-1',
      since: '2026-12-01T00:00:00.000Z-0000-0000000000000000',
      key: item.key,
      usesKey: item.usesKey,
      keyID: item.usesKey ? (item.key?.id ?? item.loadedKeyID) : null,
      messages: item.messages,
    },
    actual: recorded,
  });
}
for (const [index, item] of SYNC_DECODE_CASES.entries()) {
  const { id: _recordedID, envelopes, prefsKeyID, loadedKey, budgetKey, ...actual } = output.syncDecodes[index];
  records.push({
    id: `sync-decode-${item.id}`,
    kind: 'syncDecode',
    description: item.description,
    input: { envelopes, prefsKeyID, loadedKey, budgetKey },
    actual,
  });
}
for (const [index, item] of KEY_TEST_CASES.entries()) {
  const recorded = output.keyTests[index];
  records.push({
    id: `key-test-${item.id}`,
    kind: 'keyTest',
    description: item.description,
    input: { password: item.password, serverRecord: recorded.serverRecord },
    actual: {
      unlocked: recorded.unlocked,
      reason: recorded.reason ?? null,
      keyId: recorded.keyId ?? null,
      keyBase64: recorded.keyBase64 ?? null,
      savedPrefs: recorded.savedPrefs ?? null,
    },
  });
}
for (const [index, item] of KEY_MAKE_CASES.entries()) {
  const recorded = output.keyMakes[index];
  records.push({
    id: `key-make-${item.id}`,
    kind: 'keyMake',
    description: item.description,
    input: { password: recorded.password },
    actual: {
      keyId: recorded.keyId,
      salt: recorded.salt,
      saltBytes: recorded.saltBytes,
      keyBase64: recorded.keyBase64,
      test: recorded.test,
      testShape: recorded.testShape,
      upload: recorded.upload,
    },
  });
}

// The author's intent per case. A miss means the scenario does not reach the state it describes (a
// tampered blob that Actual still opens, a key that derives differently), so no fixture is written.
const misses = [];
const byID = Object.fromEntries(records.map(record => [record.id, record]));
for (const record of records.filter(entry => entry.kind === 'key')) {
  const { electron, web } = record.actual;
  const item = KEY_CASES.find(entry => `key-${entry.id}` === record.id);
  if (item.oracleOnly) {
    if (item.password === '' || item.salt === '') {
      if (electron.reproducible !== false) misses.push(`${record.id}: the node implementation should draw a random key for an empty value`);
    }
    continue;
  }
  if (electron.reproducible !== true) misses.push(`${record.id}: the node implementation's key is not reproducible`);
  if (electron.base64 !== web.base64) misses.push(`${record.id}: the node and web implementations derive different keys`);
  if (Buffer.from(electron.base64, 'base64').length !== 32) misses.push(`${record.id}: the key is not 32 bytes`);
  if (electron.serialized.base64 !== electron.base64) misses.push(`${record.id}: importKey and exportKey do not return the base64`);
}
for (const record of records.filter(entry => entry.kind === 'blob')) {
  const { plaintext, roundTrip, web } = record.actual;
  if (!roundTrip.ok || roundTrip.sha256 !== plaintext.sha256) misses.push(`${record.id}: Actual does not open its own blob`);
  if (!web.sameValue || !web.sameMeta) misses.push(`${record.id}: the web implementation seals differently`);
  if (!web.nodeOpensWeb.ok || !web.webOpensNode.ok) misses.push(`${record.id}: the node and web implementations do not open each other's blobs`);
  if (Buffer.from(record.sealed.value, 'base64').length !== plaintext.length) misses.push(`${record.id}: the ciphertext is not as long as the plaintext`);
  const ivBytes = Buffer.from(record.sealed.meta.iv, 'base64').length;
  const tagBytes = Buffer.from(record.sealed.meta.authTag, 'base64').length;
  if (ivBytes !== 12 || tagBytes !== 16) misses.push(`${record.id}: iv ${ivBytes} bytes, tag ${tagBytes} bytes`);
}
const mustOpen = ['untouched', 'untouched-empty', 'meta-extra-fields'];
const mustFail = [
  'ciphertext-first-bit', 'ciphertext-last-bit', 'ciphertext-flip-large', 'tag-first-bit', 'tag-last-bit',
  'tag-flip-empty-plaintext', 'iv-first-bit', 'iv-last-bit', 'ciphertext-truncated-1', 'ciphertext-extended-1',
  'ciphertext-emptied', 'ciphertext-added-to-empty', 'ciphertext-of-another-blob', 'tag-of-another-blob', 'tag-all-zero',
  'wrong-key', 'wrong-key-bit', 'key-16-bytes', 'key-31-bytes', 'algorithm-cbc', 'algorithm-unknown', 'algorithm-missing',
  'iv-missing', 'tag-missing', 'iv-number', 'iv-null', 'tag-null',
];
for (const id of mustOpen) if (!byID[`decrypt-${id}`].actual.node.ok) misses.push(`decrypt-${id}: Actual should open it`);
for (const id of mustFail) if (byID[`decrypt-${id}`].actual.node.ok) misses.push(`decrypt-${id}: Actual should refuse it`);
for (const record of records.filter(entry => entry.kind === 'syncEncode')) {
  const wantsFailure = record.id === 'sync-encode-key-named-not-loaded';
  if (wantsFailure === (record.actual.ok === true)) misses.push(`${record.id}: expected ${wantsFailure ? 'a refusal' : 'a request'}`);
  if (record.actual.ok) {
    const sealedAll = record.actual.request.envelopes.every(envelope => envelope.isEncrypted === record.input.usesKey);
    if (!sealedAll) misses.push(`${record.id}: envelopes are not all ${record.input.usesKey ? 'encrypted' : 'plaintext'}`);
    if (record.actual.request.keyId !== (record.input.usesKey ? record.input.keyID : '')) misses.push(`${record.id}: request key ID ${record.actual.request.keyId}`);
    if (JSON.stringify(record.actual.decoded.map(message => message.value)) !== JSON.stringify(record.input.messages.map(message => message.value))) {
      misses.push(`${record.id}: Actual's decoder does not return what its encoder sent`);
    }
  }
}
const decodeMustOpen = ['one-encrypted', 'three-encrypted', 'empty-response', 'unicode', 'plaintext-no-key', 'plaintext-in-encrypted-budget', 'mixed'];
const decodeMustFail = [
  'wrong-key', 'key-not-loaded', 'no-key-id', 'tampered-data', 'tampered-tag', 'tampered-iv', 'one-bad-among-good',
  'content-garbage', 'decrypts-to-garbage',
];
for (const id of decodeMustOpen) if (byID[`sync-decode-${id}`].actual.ok !== true) misses.push(`sync-decode-${id}: Actual should decode it`);
for (const id of decodeMustFail) if (byID[`sync-decode-${id}`].actual.ok !== false) misses.push(`sync-decode-${id}: Actual should refuse it`);
const make = byID['key-make-make-base'].actual;
for (const record of records.filter(entry => entry.kind === 'keyMake')) {
  const shape = record.actual.testShape;
  if (record.actual.saltBytes !== 32) misses.push(`${record.id}: salt is ${record.actual.saltBytes} bytes`);
  if (JSON.stringify(shape.keys) !== JSON.stringify(['value', 'meta']) || shape.algorithm !== 'aes-256-gcm' || !shape.keyIdMatches || shape.ivBytes !== 12 || shape.authTagBytes !== 16 || !shape.valueIsBase64) {
    misses.push(`${record.id}: unexpected test message shape ${JSON.stringify(shape)}`);
  }
}
for (const id of ['good-password', 'good-password-unicode']) {
  const record = byID[`key-test-${id}`];
  const maker = byID[id === 'good-password' ? 'key-make-make-base' : 'key-make-make-unicode'].actual;
  if (record.actual.unlocked !== true || record.actual.keyBase64 !== maker.keyBase64) misses.push(`key-test-${id}: the right password should unlock and store the made key`);
}
for (const id of ['wrong-password', 'password-case', 'wrong-salt', 'test-missing', 'test-not-json', 'test-value-tampered']) {
  if (byID[`key-test-${id}`].actual.unlocked !== false) misses.push(`key-test-${id}: Actual should not unlock`);
}
if (byID['key-test-test-missing'].actual.reason !== 'old-key-style') misses.push('key-test-test-missing: expected old-key-style');
if (byID['key-test-wrong-password'].actual.reason !== 'decrypt-failure') misses.push('key-test-wrong-password: expected decrypt-failure');
if (BASE_KEY.id !== 'key-1' || make.keyId === undefined) misses.push('harness constants changed');
if (misses.length > 0) {
  for (const miss of misses) console.error(`encryption expectation: ${miss}`);
  throw new Error(`${misses.length} expectation(s) missed; no fixture written`);
}

const contractText = [
  '{',
  `  "schemaVersion": ${SCHEMA_VERSION},`,
  `  "oracle": ${JSON.stringify({ tag: oraclePin.tag, commit: oraclePin.commit, packageVersion: oraclePin.packageVersion })},`,
  `  "syntheticData": ${JSON.stringify({ only: true, passwordsAreSynthetic: true })},`,
  '  "cases": [',
  records.map(record => `    ${JSON.stringify(record)}`).join(',\n'),
  '  ]',
  '}',
].join('\n') + '\n';
const contractData = Buffer.from(contractText, 'utf8');
mkdirSync(outputRoot, { recursive: true });
writeFileSync(join(outputRoot, contractName), contractData);

const logicalPath = name => relative(repositoryRoot, join(fixtureDirectory, name));
const manifestText = JSON.stringify({
  schemaVersion: SCHEMA_VERSION,
  actual: { tag: oraclePin.tag, commit: oraclePin.commit, packageVersion: oraclePin.packageVersion },
  generator: {
    command: `${ORACLE_ROOT_VARIABLE}=<pinned-actual> node scripts/encryption-parity/generate.mjs`,
    sha256: sha256(readFileSync(scriptPath)),
  },
  helpers: helperPaths.map(path => ({ path, sha256: sha256(readFileSync(join(repositoryRoot, path))) })),
  seed: SEED_PREFIX,
  runtime: { node: process.version },
  execution: "One vitest file in packages/loot-core. Keys, blobs and changed blobs: createKey, loadKey, encrypt and decrypt of server/encryption/index.ts over the node implementation (encryption-internals.electron.ts, node:crypto), which the desktop app and API use; the web implementation (encryption-internals.ts, WebCrypto) runs the same inputs and is recorded as `web`. Sync: encode and decode of server/sync/encoder.ts with the preference's encryptKeyId set. Key make and key test: the real key-make and key-test handlers of server/encryption/app.ts with the server's reply, the stored keys, the preferences and resetSync replaced by recorders. Every random byte (IV, salt, test message) comes from a SHA-256 stream seeded by the case, through a mock of node:crypto's randomBytes and of crypto.getRandomValues. A few inputs Actual's own encrypt never produces (a 16 byte IV, a shorter tag) are sealed by node:crypto createCipheriv and then read by Actual's decrypt.",
  scope: 'synthetic local behavior only; no server round trip',
  sourceFiles: Object.keys(expectedSourceHashes).map(path => ({ path, sha256: sha256(readFileSync(join(checkout, path))) })),
  fixtures: [{
    path: logicalPath(contractName),
    sha256: sha256(contractData),
    caseIDs: records.map(record => record.id),
  }],
  oracleOnly,
  privacy: { syntheticOnly: true, containsServerCredentials: false, containsPersonalFinancialData: false },
}, null, 2) + '\n';
writeFileSync(join(outputRoot, manifestName), manifestText);

if (checking) {
  const drift = compareWithCommitted(fixtureDirectory, outputRoot, [contractName, manifestName]);
  rmSync(outputRoot, { recursive: true, force: true });
  if (drift.length > 0) {
    for (const difference of drift) console.error(`encryption parity drift: ${difference}`);
    process.exit(1);
  }
  console.log(`Encryption fixtures match a fresh generation (${records.length} cases).`);
} else {
  console.log(`Generated encryption fixture (${oraclePin.tag}, ${records.length} cases, oracle ${oracleSeconds}s).`);
}
