#!/usr/bin/env node

// Generates the category learning fixture (the payee category rules Actual writes after a client
// call) from Actual's own handlers at the pinned release. Usage and flow: README.md.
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
import { cases, ORACLE_TODAY } from './cases.mjs';

const scriptPath = fileURLToPath(import.meta.url);
const scriptDirectory = dirname(scriptPath);
const repositoryRoot = resolve(scriptDirectory, '..', '..');
const SCHEMA_VERSION = 1;
const TIME_ZONE = 'UTC';
const contractName = 'category-learning-contract.json';
const manifestName = 'category-learning-manifest.json';
const helperPaths = [
  'scripts/category-learning-parity/cases.mjs',
  'scripts/category-learning-parity/oracle-runner.template',
  'scripts/parity/lib/oracle-pin.mjs',
  'scripts/parity/lib/fixture-diff.mjs',
];
// Hashed from the oracle checkout at generation; the pin makes them exact.
const sourceFiles = [
  'packages/loot-core/src/server/transactions/transaction-rules.ts',
  'packages/loot-core/src/server/transactions/index.ts',
  'packages/loot-core/src/server/transactions/app.ts',
  'packages/loot-core/src/server/transactions/transfer.ts',
  'packages/loot-core/src/server/rules/rule.ts',
  'packages/loot-core/src/server/rules/rule-utils.ts',
  'packages/loot-core/src/server/aql/schema/index.ts',
  'packages/loot-core/src/server/db/index.ts',
  'packages/loot-core/src/server/accounts/sync.ts',
  'packages/loot-core/src/server/schedules/app.ts',
  'packages/loot-core/src/shared/months.ts',
  'packages/loot-core/src/mocks/setup.ts',
  // The client calls the cases mirror.
  'packages/desktop-client/src/components/transactions/TransactionList.tsx',
  'packages/desktop-client/src/components/mobile/transactions/TransactionEdit.tsx',
  'packages/desktop-client/src/accounts/reconciliation.ts',
];
const MINTED_ID = /^id\d+$/;

if (!hasOracleRoot()) {
  console.error(`Oracle required: set ${ORACLE_ROOT_VARIABLE} to a clean checkout of Actual ${oraclePin.tag}.`);
  process.exit(2);
}
const checking = process.argv.includes('--check');
const checkout = pinnedOracleRoot();
const fixtureDirectory = pinnedFixtureDirectory('CategoryLearning');
const outputRoot = checking
  ? mkdtempSync(join(tmpdir(), 'actualist-category-learning-check-'))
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
if (packageVersion !== oraclePin.packageVersion) {
  throw new Error(`Expected @actual-app/core ${oraclePin.packageVersion}, found ${packageVersion}`);
}
for (const path of sourceFiles) {
  if (!existsSync(join(checkout, path))) throw new Error(`Pinned source is missing: ${path}`);
}
if (new Set(cases.map(item => item.id)).size !== cases.length) throw new Error('case IDs are not unique');

// The runner, its config and the data directory live in a git-ignored folder of the loot-core
// package, so parallel verifies never see them. The config is the package's own with `include`
// widened to that folder.
const lootCore = join(checkout, 'packages/loot-core');
const scratch = ignoredRunnerDirectory(checkout, 'packages/loot-core');
const runnerRelative = join(scratch.packageRelative, 'category-learning-oracle.test.ts');
const runnerPath = join(lootCore, runnerRelative);
const configPath = join(scratch.directory, 'vitest.config.mts');
const temporaryDataDirectory = join(scratch.directory, 'data');

const workDirectory = mkdtempSync(join(tmpdir(), 'actualist-category-learning-run-'));
const planPath = join(workDirectory, 'plan.json');
const outputPath = join(workDirectory, 'records.json');
const runner = readFileSync(join(scriptDirectory, 'oracle-runner.template'), 'utf8')
  .replace('__PLAN_PATH__', JSON.stringify(planPath))
  .replace('__OUTPUT_PATH__', JSON.stringify(outputPath));

let raw;
const started = Date.now();
try {
  writeFileSync(planPath, JSON.stringify({ cases }));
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
  raw = JSON.parse(readFileSync(outputPath, 'utf8'));
} finally {
  scratch.cleanup();
  rmSync(workDirectory, { force: true, recursive: true });
}
assertPinnedOracle(checkout, 'after generating');
const oracleSeconds = ((Date.now() - started) / 1000).toFixed(1);

if (!Array.isArray(raw) || raw.length !== cases.length) {
  throw new Error(`Oracle returned ${raw?.length} cases; the matrix has ${cases.length}`);
}

// Actual's test setup mints ids as id1, id2, ... Each is renamed by the role it plays: seeded ids
// are reported by the runner, a rule the call creates is named after the payee it is for, and a
// transaction the call mints is the second leg of a transfer (`txn-paired`) or, for a posted
// schedule, the post (`txn-new`). A role with two candidates fails generation.
function normalizeRecord(record, item) {
  if (record.error !== null) throw new Error(`${record.id}: Actual refused: ${record.error}`);
  if (record.today !== ORACLE_TODAY) throw new Error(`${record.id}: oracle today is ${record.today}`);
  const roles = new Map(Object.entries(record.seedRoles));
  const claim = (id, role) => {
    if (!MINTED_ID.test(id) || roles.has(id)) return;
    if ([...roles.values()].includes(role)) throw new Error(`${record.id}: two minted ids want the role ${role}`);
    roles.set(id, role);
  };
  for (const row of record.rows.rules) {
    if (!MINTED_ID.test(row.id) || roles.has(row.id)) continue;
    const payee = JSON.parse(row.conditions)[0]?.value;
    claim(row.id, `rule-new-${payee}`);
  }
  for (const row of record.rows.transactions) {
    claim(row.id, item.call.kind === 'schedule-post' ? 'txn-new' : 'txn-paired');
  }
  const rename = value => {
    if (typeof value !== 'string') return value;
    if (roles.has(value)) return roles.get(value);
    if (/\bid\d+\b/.test(value)) throw new Error(`${record.id}: un-renamed minted id: ${value}`);
    return value;
  };
  const renameRows = (tables, key) => Object.fromEntries(Object.entries(tables).map(([table, rows]) => [
    table,
    rows
      .map(row => Object.fromEntries(Object.entries(row).map(([column, value]) => [column, rename(value)])))
      .sort((left, right) => (String(left[key(table)]) < String(right[key(table)]) ? -1 : 1)),
  ]));
  const key = table => (table === 'schedules_json_paths' ? 'schedule_id' : 'id');
  return {
    id: record.id,
    kind: item.call.kind,
    input: item,
    seeded: renameRows(record.seeded, key),
    expected: record.messages.map(message => ({
      dataset: message.dataset,
      row: rename(message.row),
      column: message.column,
      value: rename(message.value),
    })),
    rows: renameRows(record.rows, key),
  };
}

const records = raw.map((record, index) => {
  if (record.id !== cases[index].id) throw new Error(`Case order mismatch at ${index}: ${record.id}`);
  return normalizeRecord(record, cases[index]);
});

const contract = Buffer.from([
  '{',
  `  "schemaVersion": ${SCHEMA_VERSION},`,
  `  "oracle": ${JSON.stringify({ tag: oraclePin.tag, commit: oraclePin.commit, packageVersion: oraclePin.packageVersion })},`,
  `  "syntheticData": ${JSON.stringify({ only: true })},`,
  `  "environment": ${JSON.stringify({ timeZone: TIME_ZONE, today: ORACLE_TODAY })},`,
  '  "cases": [',
  records.map(record => `    ${JSON.stringify(record)}`).join(',\n'),
  '  ]',
  '}',
].join('\n') + '\n', 'utf8');
const oracleOnly = cases.filter(item => item.oracleOnly).map(item => ({ id: item.id, reason: item.oracleOnly }));
mkdirSync(outputRoot, { recursive: true });
writeFileSync(join(outputRoot, contractName), contract);

// Manifest paths name the pinned fixture location, never the temporary --check directory.
const manifestText = JSON.stringify({
  schemaVersion: SCHEMA_VERSION,
  actual: { tag: oraclePin.tag, commit: oraclePin.commit, packageVersion: oraclePin.packageVersion },
  generator: {
    command: `${ORACLE_ROOT_VARIABLE}=<pinned-actual> node scripts/category-learning-parity/generate.mjs`,
    sha256: sha256(readFileSync(scriptPath)),
  },
  helpers: helperPaths.map(path => ({ path, sha256: sha256(readFileSync(join(repositoryRoot, path))) })),
  seed: null,
  timeZone: TIME_ZONE,
  today: ORACLE_TODAY,
  caseCount: records.length,
  amountUnits: 'integer minor units',
  execution: 'Actual transactions-batch-update (with learnCategories as the client derives it from the preference), rules-run plus batch update for a reconciliation adjustment, and schedule/post-transaction on an offline in-memory SQLite database; the stored state before each call, the rules messages it wrote and the rows afterwards',
  scope: 'synthetic local handler behavior only; no server round trip',
  normalization: [
    'minted ids are named by role: a seeded transfer\'s second leg <row id>-pair, a seeded schedule\'s rule rule-<schedule id> and next-date row <schedule id>-next, a rule the call creates rule-new-<payee id>, a transaction the call mints txn-paired (txn-new for a posted schedule)',
    'only rules messages are recorded, in write order; transactions are compared as rows',
    'amounts and dates are never normalized',
  ],
  sourceFiles: sourceFiles.map(path => ({ path, sha256: sha256(readFileSync(join(checkout, path))) })),
  fixtures: [{
    path: relative(repositoryRoot, join(fixtureDirectory, contractName)),
    sha256: sha256(contract),
    caseCount: records.length,
    caseIDs: records.map(record => record.id),
    oracleOnly,
  }],
  oracleOnly: [],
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
    for (const difference of drift) console.error(`category-learning parity drift: ${difference}`);
    process.exit(1);
  }
  console.log(`Category learning parity fixture matches a fresh generation (${records.length} cases).`);
} else {
  console.log(`Generated category learning parity fixture (${oraclePin.tag}, ${records.length} cases, oracle ${oracleSeconds}s).`);
}
