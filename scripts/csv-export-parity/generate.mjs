#!/usr/bin/env node

// Generates the CSV export fixture from Actual's own export handlers and account page queries at the
// pinned release. Usage and flow: README.md.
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
import { ALL_CASES, DATE, ORACLE_ONLY, TIME_ZONE, WORLD } from './cases.mjs';

const scriptPath = fileURLToPath(import.meta.url);
const scriptDirectory = dirname(scriptPath);
const repositoryRoot = resolve(scriptDirectory, '..', '..');
const SCHEMA_VERSION = 1;
const contractName = 'csv-export-contract.json';
const manifestName = 'csv-export-manifest.json';
const helperPaths = [
  'scripts/csv-export-parity/cases.mjs',
  'scripts/csv-export-parity/server.template',
  'scripts/csv-export-parity/client.template',
  'scripts/parity/lib/oracle-pin.mjs',
  'scripts/parity/lib/fixture-diff.mjs',
  'scripts/parity/lib/oracle-scratch.mjs',
];
// Pinned in the generator: a different Actual source fails before anything is written.
const expectedSourceHashes = {
  'packages/loot-core/src/server/transactions/export/export-to-csv.ts':
    'c6a9402e6445041bb69dd52aae55774f781ca5f7ab7ee1ca23516ab33cb0e784',
  'packages/loot-core/src/server/transactions/app.ts':
    '6fbfa6064e60e2817fa9870a8e1762a69ee10d1b87893f40ab49dd683cac767c',
  'packages/loot-core/src/server/aql/schema/index.ts':
    '2e460034ff87e0aa46cfe52a524e5bec27686e1e3dc028e9546af56ce58359cd',
  'packages/loot-core/src/server/aql/schema/executors.ts':
    'f8869a70b722beec361f1309e7a92f9b982b480314ae63c3b97ae161be93d375',
  'packages/loot-core/src/server/aql/compiler.ts':
    '6448895f96f1d01bf861aad524d7828b6f751fe5f824b7d88ba2039860dcdfc3',
  'packages/loot-core/src/server/db/index.ts':
    '7a626d81b749ff00710bd95efc851d911291be3ca299636e4644f8509799c3b9',
  'packages/loot-core/src/server/main.ts':
    '5a55e03d6659968a0c06d5227bd406069fddeb0fd23209876ffc103227a256e8',
  'packages/loot-core/src/shared/util.ts':
    '9ea3252854b0cc2f9f237cd9a2fa9b2e23fa856921ce5841cb0b44141a0a6dd1',
  'packages/desktop-client/src/queries/index.ts':
    '51c38694a72716e1f27b93540a7eb4d8843d96d082580a9835575bf3db94b6bc',
  'packages/desktop-client/src/components/accounts/Account.tsx':
    '706049305e62ef5bd75ff972f318eaa459aa1218960976cb8e15808a40d63345',
};

if (!hasOracleRoot()) {
  console.error(`Oracle required: set ${ORACLE_ROOT_VARIABLE} to a clean checkout of Actual ${oraclePin.tag}.`);
  process.exit(2);
}
const checking = process.argv.includes('--check');
const checkout = pinnedOracleRoot();
const fixtureDirectory = pinnedFixtureDirectory('CSVExport');
const outputRoot = checking
  ? mkdtempSync(join(tmpdir(), 'actualist-csv-export-check-'))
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
    process.stderr.write((result.stdout ?? '').slice(-30000));
    process.stderr.write((result.stderr ?? '').slice(-30000));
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

// One runner file in the oracle, run once, removed whatever happens. It sits in a git-ignored
// folder of its package, so parallel verifies never see it; a config that is the package's own with
// `include` widened to that folder runs it. Plan, output and data stay outside the tracked tree.
function runRunner({ template, packageRelative, runnerName, plan }) {
  const packageRoot = join(checkout, packageRelative);
  const scratch = ignoredRunnerDirectory(checkout, packageRelative);
  const runnerRelative = join(scratch.packageRelative, runnerName);
  const configPath = join(scratch.directory, 'vitest.config.mts');
  const workDirectory = mkdtempSync(join(tmpdir(), 'actualist-csv-export-run-'));
  const planPath = join(workDirectory, 'plan.json');
  const outputPath = join(workDirectory, 'records.json');
  const dataDirectory = join(scratch.directory, 'data');
  const runner = readFileSync(join(scriptDirectory, template), 'utf8')
    .replace('__PLAN_PATH__', JSON.stringify(planPath))
    .replace('__OUTPUT_PATH__', JSON.stringify(outputPath));
  const extension = runnerName.slice(runnerName.indexOf('.'));
  const include = `[${JSON.stringify(`${scratch.packageRelative}/*${extension}`)}]`;
  const isClient = packageRelative === 'packages/desktop-client';
  const config = isClient
    ? [
        `import base from ${JSON.stringify(join(packageRoot, 'vite.config.mts'))};`,
        'export default async env => {',
        '  const config = await base(env);',
        `  return { ...config, test: { ...config.test, include: ${include} } };`,
        '};',
        '',
      ]
    : [
        `import base from ${JSON.stringify(join(packageRoot, 'vitest.config.ts'))};`,
        `export default { ...base, test: { ...base.test, include: ${include} } };`,
        '',
      ];
  try {
    mkdirSync(dataDirectory, { recursive: true });
    writeFileSync(planPath, JSON.stringify(plan));
    writeFileSync(join(packageRoot, runnerRelative), runner);
    writeFileSync(configPath, config.join('\n'));
    const environment = { ...process.env, TZ: TIME_ZONE, ...(isClient ? {} : { ACTUAL_DATA_DIR: dataDirectory }) };
    run([yarnPath, 'vitest', '--run', '--root', packageRoot, '--config', configPath, runnerRelative, '--reporter=dot'], environment, packageRoot);
    return JSON.parse(readFileSync(outputPath, 'utf8'));
  } finally {
    scratch.cleanup();
    rmSync(workDirectory, { force: true, recursive: true });
  }
}

const server = (mode, cases) => runRunner({
  template: 'server.template',
  packageRelative: 'packages/loot-core',
  runnerName: `csv-export-${mode}.test.ts`,
  plan: { mode, world: WORLD, cases },
});

assertPinnedOracle(checkout, 'before generating');
const started = Date.now();
const seededAll = server('seed', ALL_CASES);
const world = seededAll[0];
if (world.id !== 'world') throw new Error('the seed run did not start with the world');
const seeded = seededAll.slice(1);
const withFilters = ALL_CASES.map((item, index) => ({
  ...item,
  export: seeded[index].filters ? { ...item.export, filters: seeded[index].filters } : item.export,
}));
const queried = runRunner({
  template: 'client.template',
  packageRelative: 'packages/desktop-client',
  runnerName: 'csv-export-client.test.tsx',
  plan: { cases: withFilters },
});
const exported = server('export', withFilters.map((item, index) => ({ ...item, query: queried[index].query })));
assertPinnedOracle(checkout, 'after generating');
const oracleSeconds = ((Date.now() - started) / 1000).toFixed(1);

for (const [name, recorded, offset] of [['seed', seeded, 0], ['client', queried, 0], ['export', exported, 0]]) {
  if (recorded.length !== ALL_CASES.length) throw new Error(`${name} run returned ${recorded.length} cases; the plan has ${ALL_CASES.length}`);
  recorded.forEach((record, index) => {
    if (record.id !== ALL_CASES[index].id) throw new Error(`${name} order mismatch at ${index + offset}: ${record.id}`);
  });
}

// The author's intent, so a harness that silently exported nothing fails here.
const EXPECTED_RECORD_COUNTS = { 'plain-single': 1, 'account-empty': 0, 'account-only-deleted-rows': 0, 'search-no-match': 0 };
for (const [id, count] of Object.entries(EXPECTED_RECORD_COUNTS)) {
  const index = ALL_CASES.findIndex(item => item.id === id);
  if (exported[index].records.length !== count) {
    throw new Error(`${id}: expected ${count} exported rows, Actual exported ${exported[index].records.length}`);
  }
}
for (const item of ALL_CASES.filter(entry => entry.id.startsWith('split-') && entry.rows.some(row => row.is_child && !row.deleted && row.parent_id))) {
  const record = exported[ALL_CASES.indexOf(item)];
  if (!record.records.some(cells => cells.Notes.startsWith('(SPLIT'))) {
    throw new Error(`${item.id}: Actual exported no split markers; no fixture written`);
  }
}

const records = ALL_CASES.map((item, index) => ({
  id: item.id,
  description: item.description,
  // The input: the export the page asked for (with the filters and the query Actual's own page code
  // built) and the rows as Actual stored them.
  export: { ...withFilters[index].export, query: queried[index].query },
  seeded: { transactions: seeded[index].transactions, preferences: seeded[index].preferences },
  expected: {
    bom: exported[index].bom,
    csv: exported[index].csv,
    records: exported[index].records,
    sha256: sha256(Buffer.from((exported[index].bom ? '﻿' : '') + exported[index].csv, 'utf8')),
  },
}));

const contractText = [
  '{',
  `  "schemaVersion": ${SCHEMA_VERSION},`,
  `  "oracle": ${JSON.stringify({ tag: oraclePin.tag, commit: oraclePin.commit, packageVersion: oraclePin.packageVersion })},`,
  `  "syntheticData": ${JSON.stringify({ only: true, date: DATE, world: WORLD, tables: world.tables })},`,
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
    command: `${ORACLE_ROOT_VARIABLE}=<pinned-actual> node scripts/csv-export-parity/generate.mjs`,
    sha256: sha256(readFileSync(scriptPath)),
  },
  helpers: helperPaths.map(path => ({ path, sha256: sha256(readFileSync(join(repositoryRoot, path))) })),
  seed: null,
  timeZone: TIME_ZONE,
  amountUnits: 'integer minor units, signed as stored; the CSV carries what Actual wrote',
  execution: "Three vitest runs. Seed (loot-core, offline database): the world and each case's rows through upstream's db functions (a split parent's error by recalculateSplit); the stored tables are recorded, and for a filtered case the filters upstream's make-filters-from-conditions returns. Client (desktop-client): the account page's own queries.transactions and queries.transactionsSearch, with the page's filter, sort and search composition from Account.tsx, serialized as Account.onExport sends it. Export (loot-core): each case reseeded and the real transactions-export-query handler (transactions-export for the API case) run with that query; the CSV is recorded with a leading byte order mark as a flag, and what upstream's csv-parse reads from it.",
  scope: 'synthetic local behavior only; no rules, no server round trip, no file save dialog',
  normalization: [
    'the leading byte order mark Actual writes is recorded as a flag and left out of the CSV text',
    'rows are the stored rows exactly as Actual wrote them (date as the integer day, flags as 0/1, a NULL stays NULL)',
  ],
  sourceFiles: Object.keys(expectedSourceHashes).map(path => ({ path, sha256: sha256(readFileSync(join(checkout, path))) })),
  fixtures: [{
    path: logicalPath(contractName),
    sha256: sha256(contractData),
    caseIDs: records.map(record => record.id),
  }],
  oracleOnly: ORACLE_ONLY,
  privacy: { syntheticOnly: true, containsServerCredentials: false, containsPersonalFinancialData: false },
}, null, 2) + '\n';
writeFileSync(join(outputRoot, manifestName), manifestText);

if (checking) {
  const drift = compareWithCommitted(fixtureDirectory, outputRoot, [contractName, manifestName]);
  rmSync(outputRoot, { recursive: true, force: true });
  if (drift.length > 0) {
    for (const difference of drift) console.error(`csv export parity drift: ${difference}`);
    process.exit(1);
  }
  console.log(`CSV export fixtures match a fresh generation (${records.length} cases).`);
} else {
  console.log(`Generated CSV export fixture (${oraclePin.tag}, ${records.length} cases, oracle ${oracleSeconds}s).`);
}
