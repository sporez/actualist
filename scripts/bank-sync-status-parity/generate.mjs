#!/usr/bin/env node

// Generates the BankSyncStatus fixture from Actual's own bank-sync handlers (loot-core
// accounts/app.ts) and the desktop client's status reader at the pinned release. Usage and flow:
// README.md.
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
import { buildPlan, expectationFailures, oracleOnlyEntries, TIME_ZONE, TODAY } from './cases.mjs';

const scriptPath = fileURLToPath(import.meta.url);
const scriptDirectory = dirname(scriptPath);
const repositoryRoot = resolve(scriptDirectory, '..', '..');
const SCHEMA_VERSION = 1;
const contractName = 'bank-sync-status-contract.json';
const manifestName = 'bank-sync-status-manifest.json';
const helperPaths = [
  'scripts/bank-sync-status-parity/cases.mjs',
  'scripts/bank-sync-status-parity/oracle-runner.template',
  'scripts/parity/lib/oracle-pin.mjs',
  'scripts/parity/lib/fixture-diff.mjs',
  'scripts/parity/lib/oracle-scratch.mjs',
];
// Pinned in the generator: a different Actual source fails before anything is written.
const expectedSourceHashes = {
  'packages/loot-core/src/server/accounts/app.ts':
    '11d9c88775fb067397354d6c214b6841f4f4b88b44b8dba403638c9b1eb8cd87',
  'packages/loot-core/src/server/accounts/sync.ts':
    'd69904d577789d25c273e3470607a8f73b095739cae04a580940f547e0aa11a9',
  'packages/desktop-client/src/accounts/syncStatus.ts':
    'b3d171ecc67426e62d0893e662fb39b68f891ee4c9a65b3c58f5de1eebb2a163',
  'packages/loot-core/src/types/models/account.ts':
    '265670ce9fbbfcbd6ffcf639b5a532c30e7ea7ff06111fcd1284f3b1aea3567b',
  'packages/loot-core/src/server/post.ts':
    'c26f3b8336d1bd7666bb7c86650c1aa2eb3b9abbcf3bacfeb9812b30012a8139',
  'packages/loot-core/src/server/__mocks__/post.ts':
    '2e8212fb58f5c8cf372acceac63ac77e4b3e9d890bc6e4168ffd71129c4b1717',
  'packages/loot-core/src/server/errors.ts':
    '0399324ff98730cd9a59aba97eee09dfd257677053551ed4528ecafe1258d1f7',
  'packages/loot-core/src/server/tests/mockSyncServer.ts':
    '4f51d99d9924d816a47b2bb1be9616ca41aa6ed694ea1928a90c45de08fae835',
  'packages/loot-core/src/mocks/setup.ts':
    '1deb435399c7871a57baea5668474ad2e8290d0925f472a1b971a1832ec18b70',
};

if (!hasOracleRoot()) {
  console.error(`Oracle required: set ${ORACLE_ROOT_VARIABLE} to a clean checkout of Actual ${oraclePin.tag}.`);
  process.exit(2);
}
const checking = process.argv.includes('--check');
const checkout = pinnedOracleRoot();
const fixtureDirectory = pinnedFixtureDirectory('BankSyncStatus');
const outputRoot = checking
  ? mkdtempSync(join(tmpdir(), 'actualist-bank-sync-status-check-'))
  : resolve(argument('--output') ?? fixtureDirectory);

function argument(name) {
  const index = process.argv.indexOf(name);
  return index === -1 ? null : process.argv[index + 1];
}

function sha256(data) {
  return createHash('sha256').update(data).digest('hex');
}

function run(command, args, cwd, environment) {
  const result = spawnSync(command, args, { cwd, encoding: 'utf8', env: environment, maxBuffer: 256 * 1024 * 1024 });
  if (result.status !== 0) {
    process.stderr.write((result.stdout ?? '').slice(-20000));
    process.stderr.write((result.stderr ?? '').slice(-20000));
    throw new Error(`${command} ${args.join(' ')} failed with status ${result.status}`);
  }
  return result.stdout.trim();
}

const packageVersion = JSON.parse(readFileSync(join(checkout, 'packages/loot-core/package.json'), 'utf8')).version;
if (packageVersion !== oraclePin.packageVersion) {
  throw new Error(`Expected @actual-app/core ${oraclePin.packageVersion}, found ${packageVersion}`);
}
for (const [path, expectedHash] of Object.entries(expectedSourceHashes)) {
  const sourcePath = join(checkout, path);
  if (!existsSync(sourcePath)) throw new Error(`Pinned source is missing: ${path}`);
  const actualHash = sha256(readFileSync(sourcePath));
  if (actualHash !== expectedHash) throw new Error(`Pinned source hash mismatch for ${path}: ${actualHash}`);
}

const plan = buildPlan();
// The runner, its config and the data directory live in a git-ignored folder of the loot-core
// package, so parallel verifies never see them. The config is the package's own with `include`
// widened to that folder.
const lootCore = join(checkout, 'packages/loot-core');
const scratch = ignoredRunnerDirectory(checkout, 'packages/loot-core');
const runnerRelative = join(scratch.packageRelative, 'bank-sync-status-oracle.test.ts');
const runnerPath = join(lootCore, runnerRelative);
const configPath = join(scratch.directory, 'vitest.config.mts');
const temporaryDataDirectory = join(scratch.directory, 'data');

const workDirectory = mkdtempSync(join(tmpdir(), 'actualist-bank-sync-status-run-'));
const planPath = join(workDirectory, 'plan.json');
const contractTempPath = join(workDirectory, 'contract.json');
const template = readFileSync(join(scriptDirectory, 'oracle-runner.template'), 'utf8');
const runner = template
  .replace('__PLAN_PATH__', JSON.stringify(planPath))
  .replace('__CONTRACT_PATH__', JSON.stringify(contractTempPath))
  .replace('__SYNC_STATUS_MODULE__', JSON.stringify(join(checkout, 'packages/desktop-client/src/accounts/syncStatus.ts')));

assertPinnedOracle(checkout, 'before generating');
const started = Date.now();
let records;
try {
  writeFileSync(planPath, JSON.stringify(plan));
  mkdirSync(temporaryDataDirectory, { recursive: true });
  writeFileSync(runnerPath, runner);
  writeFileSync(configPath, [
    `import base from ${JSON.stringify(join(lootCore, 'vitest.config.ts'))};`,
    `export default { ...base, test: { ...base.test, include: [${JSON.stringify(`${scratch.packageRelative}/*.test.ts`)}] } };`,
    '',
  ].join('\n'));
  run('node', [
    '../../.yarn/releases/yarn-4.17.1.cjs', 'vitest', '--run', '--root', lootCore, '--config', configPath, runnerRelative,
  ], lootCore, { ...process.env, ACTUAL_DATA_DIR: temporaryDataDirectory, TZ: TIME_ZONE });
  ({ records } = JSON.parse(readFileSync(contractTempPath, 'utf8')));
} finally {
  scratch.cleanup();
  rmSync(workDirectory, { force: true, recursive: true });
}
assertPinnedOracle(checkout, 'after generating');
const oracleSeconds = ((Date.now() - started) / 1000).toFixed(1);

if (!Array.isArray(records) || records.length !== plan.cases.length) {
  throw new Error(`Oracle returned ${records?.length} cases; the plan has ${plan.cases.length}`);
}
const failures = [];
records.forEach((record, index) => {
  const planned = plan.cases[index];
  if (record.id !== planned.id) throw new Error(`Case order mismatch at ${index}: ${record.id}`);
  for (const failure of expectationFailures(record, planned)) failures.push(`${record.id}: ${failure}`);
});
if (failures.length > 0) {
  for (const failure of failures) console.error(`bank sync status expectation: ${failure}`);
  const keptPath = join(tmpdir(), 'actualist-bank-sync-status-failed-contract.json');
  writeFileSync(keptPath, JSON.stringify(records, null, 1));
  console.error(`Synthetic records from the failed run kept at ${keptPath}; no fixture was written.`);
  process.exit(1);
}

// Manifest paths name the pinned fixture location, never the temporary --check directory.
const logicalPath = name => relative(repositoryRoot, join(fixtureDirectory, name));
const caseIDs = records.map(record => record.id);
const contractText = [
  '{',
  `  "schemaVersion": ${SCHEMA_VERSION},`,
  `  "oracle": ${JSON.stringify({ tag: oraclePin.tag, commit: oraclePin.commit, packageVersion: oraclePin.packageVersion })},`,
  `  "syntheticData": ${JSON.stringify({ only: true })},`,
  `  "environment": ${JSON.stringify({ today: TODAY, timeZone: TIME_ZONE, seededLastSync: plan.seededLastSync })},`,
  '  "cases": [',
  records.map(record => `    ${JSON.stringify(record)}`).join(',\n'),
  '  ]',
  '}',
].join('\n') + '\n';
const contractData = Buffer.from(contractText, 'utf8');
mkdirSync(outputRoot, { recursive: true });
writeFileSync(join(outputRoot, contractName), contractData);

const manifestText = JSON.stringify({
  schemaVersion: SCHEMA_VERSION,
  actual: { tag: oraclePin.tag, commit: oraclePin.commit, packageVersion: oraclePin.packageVersion },
  generator: {
    command: `${ORACLE_ROOT_VARIABLE}=<pinned-actual> node scripts/bank-sync-status-parity/generate.mjs`,
    sha256: sha256(readFileSync(scriptPath)),
  },
  helpers: helperPaths.map(path => ({ path, sha256: sha256(readFileSync(join(repositoryRoot, path))) })),
  seed: null,
  timeZone: TIME_ZONE,
  caseCount: caseIDs.length,
  syncCaseCount: records.filter(record => record.kind === 'sync').length,
  displayCaseCount: records.filter(record => record.kind === 'display').length,
  execution: "Actual's own handlers simplefin-batch-sync, accounts-bank-sync, simplefin-accounts-link and account-unlink (loot-core accounts/app.ts) over a mocked provider (the server's post) on an offline in-memory SQLite database seeded with linked accounts and a stored bank_sync_status; the desktop client's isAccountFailedSync and getFailedSyncError (accounts/syncStatus.ts) for the display cases",
  scope: 'synthetic local behavior only; no server round trip',
  normalization: [
    'a sync case records, after every step, each account\'s stored bank_sync_status and whether last_sync was kept or replaced (the stamp is the wall clock, so its value is never recorded)',
    'a step that made a handler throw records the message as threw',
  ],
  sourceFiles: Object.keys(expectedSourceHashes).map(path => ({ path, sha256: expectedSourceHashes[path] })),
  fixtures: [{
    path: logicalPath(contractName),
    sha256: sha256(contractData),
    caseCount: caseIDs.length,
    caseIDs,
  }],
  oracleOnly: oracleOnlyEntries(plan),
  privacy: { syntheticOnly: true, containsServerCredentials: false, containsPersonalFinancialData: false },
}, null, 2) + '\n';
writeFileSync(join(outputRoot, manifestName), manifestText);

if (checking) {
  const drift = compareWithCommitted(fixtureDirectory, outputRoot, [contractName, manifestName]);
  rmSync(outputRoot, { recursive: true, force: true });
  if (drift.length > 0) {
    for (const difference of drift) console.error(`bank sync status parity drift: ${difference}`);
    process.exit(1);
  }
  console.log(`Bank sync status parity fixtures match a fresh generation (${caseIDs.length} cases).`);
} else {
  console.log(`Generated bank sync status parity fixture (${oraclePin.tag}, ${caseIDs.length} cases, oracle ${oracleSeconds}s).`);
}
