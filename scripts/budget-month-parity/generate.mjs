#!/usr/bin/env node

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
import { buildPlan, expectationFailures, oracleOnlyEntries, SEED, TODAY, CURRENCY } from './cases.mjs';

const scriptPath = fileURLToPath(import.meta.url);
const scriptDirectory = dirname(scriptPath);
const repositoryRoot = resolve(scriptDirectory, '..', '..');
const helperPaths = [
  'scripts/budget-month-parity/cases.mjs',
  'scripts/budget-month-parity/oracle-runner.template',
  'scripts/parity/lib/oracle-pin.mjs',
  'scripts/parity/lib/fixture-diff.mjs',
];
const EXPECTED_TAG = oraclePin.tag;
const EXPECTED_COMMIT = oraclePin.commit;
const EXPECTED_VERSION = oraclePin.packageVersion;
const SCHEMA_VERSION = 1;
const contractName = 'budget-month-contract.json';
const manifestName = 'budget-month-manifest.json';
const expectedSourceHashes = {
  'packages/loot-core/src/server/budget/actions.ts':
    '92fa792ba865ec7623af56b8bd5eccd006521571416684a31d6353627f629251',
  'packages/loot-core/src/server/budget/app.ts':
    'b0f5014bdb243cc153641c18b8512c5eb2cc44eb52bae74d2c2c30829e5b38f5',
  'packages/loot-core/src/server/budget/base.ts':
    '6f56290497c7fb0a4b59247b9dbfc5bd7e37bb24740e2822afe53458f78eab91',
  'packages/loot-core/src/server/budget/envelope.ts':
    'bbd07cf2a56f03b5c14d61a50f0cba764f08370895a4c5c2a9cea825626ccdcd',
  'packages/loot-core/src/server/budget/tracking.ts':
    '630feb46acc09301759216838389dd8eb6af53fba22e454d1ef9c6c14e323ad9',
  'packages/loot-core/src/server/budget/util.ts':
    '8c905d864f676d1ab1a5f16abdcc5da4f4e3f47d119906c65c84f0398c44f185',
  'packages/loot-core/src/server/db/index.ts':
    '7a626d81b749ff00710bd95efc851d911291be3ca299636e4644f8509799c3b9',
  'packages/loot-core/src/server/mutators.ts':
    '2b054d547133cbfc38eec503cd4f6f07e3ea5372f87723b362ad10867ba5566b',
  'packages/loot-core/src/server/sync/index.ts':
    '7aa475bf1c70cb01cd9e6c08ad3509071dc921988690ae85e8a712e45387b702',
  'packages/loot-core/src/platform/server/sqlite/index.ts':
    'a106c3ba2dc335857ad813352e6c2e46ebc061862aea35b1e04043fcc334bd0b',
  'packages/loot-core/src/platform/server/sqlite/index.electron.ts':
    'd902e5dabd07e1fcef382c3518556dd3c9852fcc77995722d3ce58910c09d9f4',
  'packages/loot-core/src/shared/months.ts':
    '7fb8010b085fb87c0dfcd09f24acc1d7d5ec958e7981b2a335917491328a2aa5',
  'packages/loot-core/src/mocks/setup.ts':
    '1deb435399c7871a57baea5668474ad2e8290d0925f472a1b971a1832ec18b70',
  'packages/desktop-client/src/components/budget/envelope/budgetsummary/ToBudgetMenu.tsx':
    '01d3b12acf55615c8ce674ddcc3744f76e8b4e64434c4e54d0ebf0f9649a90a2',
  'packages/desktop-client/src/components/budget/envelope/BalanceMenu.tsx':
    '8ed39e30c63c4486d4b61615e91063616ea9fd594928c4143e1da5ea46641c22',
  'packages/desktop-client/src/budget/mutations.ts':
    'd0781dba39ddccd4de2cb5939d0559076741a91f272ad9c9921ca9507f1c01b9',
};

if (!hasOracleRoot()) {
  console.error(`Oracle required: set ${ORACLE_ROOT_VARIABLE} to a clean checkout of Actual ${EXPECTED_TAG}.`);
  process.exit(2);
}
const checking = process.argv.includes('--check');
const checkout = pinnedOracleRoot();
const fixtureDirectory = pinnedFixtureDirectory('BudgetMonth');
const outputRoot = checking
  ? mkdtempSync(join(tmpdir(), 'actualist-budget-month-check-'))
  : resolve(argument('--output') ?? fixtureDirectory);

function argument(name) {
  const index = process.argv.indexOf(name);
  return index === -1 ? null : process.argv[index + 1];
}

function sha256(data) {
  return createHash('sha256').update(data).digest('hex');
}

function run(command, args, cwd, environment) {
  const result = spawnSync(command, args, {
    cwd,
    encoding: 'utf8',
    env: environment,
    maxBuffer: 256 * 1024 * 1024,
  });
  if (result.status !== 0) {
    process.stderr.write((result.stdout ?? '').slice(-20000));
    process.stderr.write((result.stderr ?? '').slice(-20000));
    throw new Error(`${command} ${args.join(' ')} failed with status ${result.status}`);
  }
  return result.stdout.trim();
}

const packageVersion = JSON.parse(
  readFileSync(join(checkout, 'packages/loot-core/package.json'), 'utf8'),
).version;
if (packageVersion !== EXPECTED_VERSION) {
  throw new Error(`Expected @actual-app/core ${EXPECTED_VERSION}, found ${packageVersion}`);
}
for (const [path, expectedHash] of Object.entries(expectedSourceHashes)) {
  const sourcePath = join(checkout, path);
  if (!existsSync(sourcePath)) throw new Error(`Pinned source is missing: ${path}`);
  const actualHash = sha256(readFileSync(sourcePath));
  if (actualHash !== expectedHash) {
    throw new Error(`Pinned source hash mismatch for ${path}: ${actualHash}`);
  }
}

const plan = buildPlan();
// The runner, its config and the data directory live in a git-ignored folder of the loot-core
// package, so parallel verifies never see them. The config is the package's own with `include`
// widened to that folder.
const lootCore = join(checkout, 'packages/loot-core');
const scratch = ignoredRunnerDirectory(checkout, 'packages/loot-core');
const runnerRelative = join(scratch.packageRelative, 'budget-month-oracle.test.ts');
const runnerPath = join(lootCore, runnerRelative);
const configPath = join(scratch.directory, 'vitest.config.mts');
const temporaryDataDirectory = join(scratch.directory, 'data');

const workDirectory = mkdtempSync(join(tmpdir(), 'actualist-budget-month-run-'));
const planPath = join(workDirectory, 'plan.json');
const contractTempPath = join(workDirectory, 'contract.json');
const template = readFileSync(join(scriptDirectory, 'oracle-runner.template'), 'utf8');
const runner = template
  .replace('__PLAN_PATH__', JSON.stringify(planPath))
  .replace('__CONTRACT_PATH__', JSON.stringify(contractTempPath));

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
  ], lootCore, { ...process.env, ACTUAL_DATA_DIR: temporaryDataDirectory });
  records = JSON.parse(readFileSync(contractTempPath, 'utf8'));
} finally {
  scratch.cleanup();
  rmSync(workDirectory, { force: true, recursive: true });
}
assertPinnedOracle(checkout, 'after generating');

if (!Array.isArray(records) || records.length !== plan.cases.length) {
  throw new Error(`Oracle returned ${records?.length} cases; the plan has ${plan.cases.length}`);
}
const failures = [];
records.forEach((record, index) => {
  const planned = plan.cases[index];
  if (record.id !== planned.id) throw new Error(`Case order mismatch at ${index}: ${record.id}`);
  for (const failure of expectationFailures(record, planned)) {
    failures.push(`${record.id}: ${failure}`);
  }
});
if (failures.length > 0) {
  for (const failure of failures) console.error(`budget-month expectation: ${failure}`);
  const keptPath = join(tmpdir(), 'actualist-budget-month-failed-contract.json');
  writeFileSync(keptPath, JSON.stringify(records, null, 1));
  console.error(`Synthetic records from the failed run kept at ${keptPath}; no fixture was written.`);
  process.exit(1);
}

// Manifest paths name the pinned fixture location, never the temporary --check directory.
const logicalPath = name => relative(repositoryRoot, join(fixtureDirectory, name));
const caseIDs = records.map(record => record.id);
const generatedCount = records.filter(record => record.source === 'generated').length;
const namedCount = records.length - generatedCount;
const oracleOnly = oracleOnlyEntries(plan);

const contractText = [
  '{',
  `  "schemaVersion": ${SCHEMA_VERSION},`,
  `  "oracle": ${JSON.stringify({ tag: EXPECTED_TAG, commit: EXPECTED_COMMIT, packageVersion: EXPECTED_VERSION })},`,
  `  "syntheticData": ${JSON.stringify({ only: true, accountIDs: ['checking', 'savings'], currencyCode: CURRENCY })},`,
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
    command: `${ORACLE_ROOT_VARIABLE}=<pinned-actual> node scripts/budget-month-parity/generate.mjs`,
    sha256: sha256(readFileSync(scriptPath)),
  },
  helpers: helperPaths.map(path => ({ path, sha256: sha256(readFileSync(join(repositoryRoot, path))) })),
  seed: SEED,
  today: TODAY,
  generatedCaseCount: generatedCount,
  namedCaseCount: namedCount,
  caseCount: records.length,
  amountUnits: 'integer minor units',
  execution: 'Actual core handlers through runHandler on an offline in-memory SQLite database with the spreadsheet loaded; CRDT cells read from messages_crdt after each step',
  scope: 'synthetic local spreadsheet and CRDT output only; no server round trip',
  normalization: [
    'message timestamps and message ids are dropped',
    'cells of one step are sorted by dataset, row and column; writes to the same cell keep their write order',
    'sheet state is read after each step for the months at or after the step affectedFrom month',
    'a missing cell is recorded as null; the harness never substitutes a zero',
  ],
  sourceFiles: Object.entries(expectedSourceHashes).map(([path, expectedHash]) => ({
    path,
    sha256: expectedHash,
  })),
  fixtures: [{
    path: logicalPath(contractName),
    sha256: sha256(contractData),
    caseCount: records.length,
    caseIDs,
  }],
  oracleOnly,
  privacy: {
    syntheticOnly: true,
    containsServerCredentials: false,
    containsPersonalFinancialData: false,
  },
}, null, 2) + '\n';
writeFileSync(join(outputRoot, manifestName), manifestText);

if (checking) {
  const drift = compareWithCommitted(fixtureDirectory, outputRoot, [contractName, manifestName]);
  rmSync(outputRoot, { recursive: true, force: true });
  if (drift.length > 0) {
    for (const difference of drift) console.error(`budget-month parity drift: ${difference}`);
    process.exit(1);
  }
  console.log(`Budget-month parity fixtures match a fresh generation (${records.length} cases).`);
} else {
  console.log(`Generated budget-month parity fixture (${oraclePin.tag}, ${namedCount} named, ${generatedCount} generated).`);
}
