#!/usr/bin/env node

// Generates the running balance fixture from Actual's own code at the pinned release.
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
import { ACCOUNT_ID, BALANCE_CASES, PARSE_CASES, PREFERENCE_CASES, TIME_ZONE } from './cases.mjs';

const scriptPath = fileURLToPath(import.meta.url);
const scriptDirectory = dirname(scriptPath);
const repositoryRoot = resolve(scriptDirectory, '..', '..');
const SCHEMA_VERSION = 1;
const contractName = 'running-balance-contract.json';
const manifestName = 'running-balance-manifest.json';
const helperPaths = [
  'scripts/running-balance-parity/cases.mjs',
  'scripts/running-balance-parity/runner.template',
  'scripts/parity/lib/oracle-pin.mjs',
  'scripts/parity/lib/fixture-diff.mjs',
  'scripts/parity/lib/oracle-scratch.mjs',
];
// Pinned in the generator: a different Actual source fails before anything is written.
const expectedSourceHashes = {
  'packages/desktop-client/src/components/transactions/table/columns.ts':
    '8daab8488ab7cb40c72904e2378a2ddf54c0cdc3338a02e01bb213caf54e41b7',
  'packages/desktop-client/src/hooks/useTransactionTableColumns.ts':
    '13d4badd10311b6b4c18413c7e37bf6a81b5d9cf3a5a1f70575952b3aacc47a2',
  'packages/desktop-client/src/hooks/useTransactions.ts':
    'd5b0b374d3c67de28e358d482887bad1fc230faa0bd9821d4673b3be10bc5038',
  'packages/desktop-client/src/components/mobile/accounts/AccountTransactions.tsx':
    '18d0ffb5b47856bf6b4fb13b40af527e55b85e31dc80c4dce29cd353beb5b45e',
  'packages/desktop-client/src/components/modals/AccountMenuModal.tsx':
    '17b95b43e1d0c9fef04f5f6fa8712559377b093e787783f6c57c1f7879601f32',
  'packages/desktop-client/src/hooks/useAccountPreviewTransactions.ts':
    '90bd4a3aef2d465ba2a93cd738ff86c01131d5974c6f8d2934bc00c5696f3b95',
  'packages/desktop-client/src/hooks/usePreviewTransactions.ts':
    '5eaaa355b3ca8f370f4a7fe4c71318a38d8d9a4f02a3000312620c54e9a21f01',
  'packages/desktop-client/src/hooks/useTransactionsSearch.ts':
    '3930461e1e07754118b2c836290e0cb0a0dca9223e8f032ff7abf4a609dad962',
  'packages/desktop-client/src/hooks/useSyncedPref.ts':
    '2a0cd9246714328dc879e5e3e19191077058286c0b1dbc992cdf6c2fad0fbb1b',
  'packages/desktop-client/src/hooks/useSpreadsheet.tsx':
    '53001bfef978cc8c6d7957673ab975e77e443caf6e459338ed46c60de8e8351f',
  'packages/desktop-client/src/hooks/useSheetValue.ts':
    '14552bb0007fa99e49a5249fe43283c7e942d4543c7f8404a6a37439d3dceee8',
  'packages/desktop-client/src/prefs/prefsSlice.ts':
    '1bd2bae3f44ed3883b020c183718ef1cd2e63c6989b8c51e6172e926edc38bd6',
  'packages/desktop-client/src/mocks.tsx':
    '82d2bb21897a0d802268f4f9e717291e80389ede78afbe4eed8f264d1887baf6',
  'packages/desktop-client/src/mocks/connection.ts':
    'c3389c6f099f5ca508a5c036b75ec6fe285a571ccc44af13456e0cd6827188ef',
  'packages/desktop-client/src/transactions/queries.ts':
    '862091c42c8b485b3f5bb58e7c0dbb25c3cb2b341d9beb4fec58acb693c893a6',
  'packages/desktop-client/src/queries/aqlQuery.ts':
    '9cdf1f4e912635a535bdc8c3f537af2a2c8aa0aeca377faad9d42c68b58c7d17',
  'packages/desktop-client/src/spreadsheet/bindings.ts':
    '369829fef24616bc76cf6a4b664ef5286ac53940aabdf2d5e6779f6dc593265f',
};

if (!hasOracleRoot()) {
  console.error(`Oracle required: set ${ORACLE_ROOT_VARIABLE} to a clean checkout of Actual ${oraclePin.tag}.`);
  process.exit(2);
}
const checking = process.argv.includes('--check');
const checkout = pinnedOracleRoot();
const fixtureDirectory = pinnedFixtureDirectory('RunningBalances');
const outputRoot = checking
  ? mkdtempSync(join(tmpdir(), 'actualist-running-balance-check-'))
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

for (const name of ['desktop-client', 'loot-core']) {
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
  const workDirectory = mkdtempSync(join(tmpdir(), 'actualist-running-balance-run-'));
  const planPath = join(workDirectory, 'plan.json');
  const outputPath = join(workDirectory, 'records.json');
  const runner = readFileSync(join(scriptDirectory, template), 'utf8')
    .replace('__PLAN_PATH__', JSON.stringify(planPath))
    .replace('__OUTPUT_PATH__', JSON.stringify(outputPath));
  const extension = runnerName.slice(runnerName.indexOf('.'));
  const include = `[${JSON.stringify(`${scratch.packageRelative}/*${extension}`)}]`;
  const config = [
    `import base from ${JSON.stringify(join(packageRoot, 'vite.config.mts'))};`,
    'export default async env => {',
    '  const config = await base(env);',
    // The connection is replaced for every importer, including the modules setupTests loads
    // before a runner's own vi.mock could apply.
    `  const alias = [{ find: /^@actual-app\\/core\\/platform\\/client\\/connection$/, replacement: ${JSON.stringify(join(packageRoot, 'src/mocks/connection.ts'))} }];`,
    '  const existing = Array.isArray(config.resolve?.alias) ? config.resolve.alias : Object.entries(config.resolve?.alias ?? {}).map(([find, replacement]) => ({ find, replacement }));',
    `  return { ...config, resolve: { ...config.resolve, alias: [...alias, ...existing] }, test: { ...config.test, include: ${include} } };`,
    '};',
    '',
  ];
  try {
    writeFileSync(planPath, JSON.stringify(plan));
    writeFileSync(join(packageRoot, runnerRelative), runner);
    writeFileSync(configPath, config.join('\n'));
    const environment = { ...process.env, TZ: TIME_ZONE };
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
  packageRelative: 'packages/desktop-client',
  runnerName: 'running-balances.test.tsx',
  plan: {
    accountID: ACCOUNT_ID,
    balanceCases: BALANCE_CASES,
    parseCases: PARSE_CASES,
    preferenceCases: PREFERENCE_CASES,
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
sameIDs('Balance', output.balances, BALANCE_CASES);
sameIDs('Parse', output.parses, PARSE_CASES);
sameIDs('Preference', output.preferences, PREFERENCE_CASES);

const balances = BALANCE_CASES.map((item, index) => ({
  ...output.balances[index],
  id: `balance-${item.id}`,
  kind: 'balance',
  description: item.description,
  preference: item.preference,
  startingBalance: item.startingBalance,
  search: item.search,
  loadMore: item.loadMore,
  transactions: item.transactions,
}));
const parses = PARSE_CASES.map((item, index) => ({
  id: `parse-${item.id}`,
  kind: 'parse',
  description: item.description,
  // Swift's JSON reader drops a byte order mark at the start of a string, so it is recorded as a
  // flag the replay puts back.
  raw: item.raw?.replace(/^\uFEFF/, '') ?? null,
  byteOrderMark: item.raw?.startsWith('\uFEFF') === true,
  columns: output.parses[index].columns,
}));
const preferences = PREFERENCE_CASES.map((item, index) => ({
  id: `preference-${item.id}`,
  kind: 'preference',
  description: item.description,
  stored: item.stored,
  desktop: output.preferences[index].desktop,
  mobile: output.preferences[index].mobile,
}));

// The author's intent per case. A miss means the scenario does not reach the state it describes
// (for example the page never computed balances), so no fixture is written.
const misses = [];
for (const record of balances) {
  const wantsShown = record.preference === 'true' && !record.search;
  if (record.shown !== wantsShown) misses.push(`${record.id}: page shows balances ${record.shown}, expected ${wantsShown}`);
  if (record.shown !== (record.balances.length > 0) && record.transactions.length > 0) {
    misses.push(`${record.id}: the page's balances do not follow its shown flag`);
  }
  if (record.requests.length === 0) misses.push(`${record.id}: the page never asked for transactions`);
}
for (const record of preferences) {
  if (record.mobile.saves.length !== 1) misses.push(`${record.id}: the mobile toggle saved ${record.mobile.saves.length} preferences`);
  if (record.desktop.saves.length !== 1) misses.push(`${record.id}: the desktop save sent ${record.desktop.saves.length} preferences`);
}
if (misses.length > 0) {
  for (const miss of misses) console.error(`running balance expectation: ${miss}`);
  throw new Error(`${misses.length} expectation(s) missed; no fixture written`);
}
const records = [...balances, ...parses, ...preferences];

const contractText = [
  '{',
  `  "schemaVersion": ${SCHEMA_VERSION},`,
  `  "oracle": ${JSON.stringify({ tag: oraclePin.tag, commit: oraclePin.commit, packageVersion: oraclePin.packageVersion })},`,
  `  "syntheticData": ${JSON.stringify({ only: true, accountID: ACCOUNT_ID })},`,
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
    command: `${ORACLE_ROOT_VARIABLE}=<pinned-actual> node scripts/running-balance-parity/generate.mjs`,
    sha256: sha256(readFileSync(scriptPath)),
  },
  helpers: helperPaths.map(path => ({ path, sha256: sha256(readFileSync(join(repositoryRoot, path))) })),
  seed: null,
  timeZone: TIME_ZONE,
  amountUnits: 'integer minor units',
  execution: "One vitest file in packages/desktop-client. Balance cases: Actual's real mobile web AccountTransactions page (real useTransactions with calculateRunningBalancesTopDown, useSyncedPref, useSheetValue, SpreadsheetProvider and search hook) with only the connection mocked (the transactions query answers the case's rows a page at a time, get-cell answers the account balance) and the list component replaced by a recorder of the props the page gives it, read after the case's loadMore calls and search. Parse cases: parseTransactionTableColumns. Preference cases: the same page (its reading of show-balances-<id>), the real useTransactionTableColumns hook (its reading, and saveColumns for the view with the balance column flipped), and the real AccountMenuModal with its sheet chrome replaced by its children (the toggle row's save).",
  scope: 'synthetic local behavior only; no server round trip',
  sourceFiles: Object.keys(expectedSourceHashes).map(path => ({ path, sha256: sha256(readFileSync(join(checkout, path))) })),
  fixtures: [{
    path: logicalPath(contractName),
    sha256: sha256(contractData),
    caseIDs: records.map(record => record.id),
  }],
  oracleOnly: [],
  privacy: { syntheticOnly: true, containsServerCredentials: false, containsPersonalFinancialData: false },
}, null, 2) + '\n';
writeFileSync(join(outputRoot, manifestName), manifestText);

if (checking) {
  const drift = compareWithCommitted(fixtureDirectory, outputRoot, [contractName, manifestName]);
  rmSync(outputRoot, { recursive: true, force: true });
  if (drift.length > 0) {
    for (const difference of drift) console.error(`running balance parity drift: ${difference}`);
    process.exit(1);
  }
  console.log(`Running balance fixtures match a fresh generation (${records.length} cases).`);
} else {
  console.log(`Generated running balance fixture (${oraclePin.tag}, ${records.length} cases, oracle ${oracleSeconds}s).`);
}
