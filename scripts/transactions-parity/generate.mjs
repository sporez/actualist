#!/usr/bin/env node

// Generates the transaction creation and edit fixtures (the CRDT messages Actual writes when it
// creates, updates and deletes transactions) from Actual's own handlers at the pinned release.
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

const scriptPath = fileURLToPath(import.meta.url);
const scriptDirectory = dirname(scriptPath);
const repositoryRoot = resolve(scriptDirectory, '..', '..');
const SCHEMA_VERSION = 1;
const TIME_ZONE = 'UTC';
// mocks/setup.ts freezes Date.now() at this value, so it is the sort_order
// Actual gives a row that carries none.
const FROZEN_NOW = 123456789;
const contractName = 'transactions-contract.json';
const editContractName = 'transactions-edit-contract.json';
const manifestName = 'transactions-manifest.json';
const helperPaths = [
  'scripts/transactions-parity/matrix.json',
  'scripts/transactions-parity/oracle-runner.template',
  'scripts/parity/lib/oracle-pin.mjs',
  'scripts/parity/lib/fixture-diff.mjs',
];
// Hashed from the oracle checkout at generation; the pin makes them exact.
const sourceFiles = [
  'packages/loot-core/src/server/transactions/app.ts',
  'packages/loot-core/src/server/transactions/index.ts',
  'packages/loot-core/src/server/transactions/transfer.ts',
  'packages/loot-core/src/server/accounts/app.ts',
  'packages/loot-core/src/server/accounts/sync.ts',
  'packages/loot-core/src/server/accounts/payees.ts',
  'packages/loot-core/src/server/payees/app.ts',
  'packages/loot-core/src/server/db/index.ts',
  'packages/loot-core/src/server/mutators.ts',
  'packages/loot-core/src/server/transactions/transaction-rules.ts',
  'packages/loot-core/src/shared/transactions.ts',
  'packages/loot-core/src/shared/transfer.ts',
  'packages/loot-core/src/shared/util.ts',
  'packages/loot-core/src/shared/months.ts',
  'packages/loot-core/src/mocks/setup.ts',
  // The client calls the edit cases mirror.
  'packages/desktop-client/src/hooks/useTransactionBatchActions.ts',
  'packages/desktop-client/src/components/transactions/TransactionList.tsx',
  'packages/desktop-client/src/components/mobile/transactions/TransactionEdit.tsx',
];
const MINTED_ID = /^id\d+$/;
const SORT_ORDER_TOKEN = '<sort-order>';

if (!hasOracleRoot()) {
  console.error(`Oracle required: set ${ORACLE_ROOT_VARIABLE} to a clean checkout of Actual ${oraclePin.tag}.`);
  process.exit(2);
}
const checking = process.argv.includes('--check');
const checkout = pinnedOracleRoot();
const fixtureDirectory = pinnedFixtureDirectory('Transactions');
const outputRoot = checking
  ? mkdtempSync(join(tmpdir(), 'actualist-transactions-check-'))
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

const matrix = JSON.parse(readFileSync(join(scriptDirectory, 'matrix.json'), 'utf8'));
// The runner, its config and the data directory live in a git-ignored folder of the loot-core
// package, so parallel verifies never see them. The config is the package's own with `include`
// widened to that folder.
const lootCore = join(checkout, 'packages/loot-core');
const scratch = ignoredRunnerDirectory(checkout, 'packages/loot-core');
const runnerRelative = join(scratch.packageRelative, 'transactions-oracle.test.ts');
const runnerPath = join(lootCore, runnerRelative);
const configPath = join(scratch.directory, 'vitest.config.mts');
const temporaryDataDirectory = join(scratch.directory, 'data');

const workDirectory = mkdtempSync(join(tmpdir(), 'actualist-transactions-run-'));
const planPath = join(workDirectory, 'plan.json');
const outputPath = join(workDirectory, 'records.json');
const runner = readFileSync(join(scriptDirectory, 'oracle-runner.template'), 'utf8')
  .replace('__PLAN_PATH__', JSON.stringify(planPath))
  .replace('__OUTPUT_PATH__', JSON.stringify(outputPath));

let raw;
const started = Date.now();
try {
  writeFileSync(planPath, JSON.stringify(matrix));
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

function assertCaseOrder(recorded, planned, name) {
  if (!Array.isArray(recorded) || recorded.length !== planned.length) {
    throw new Error(`Oracle returned ${recorded?.length} ${name} cases; the matrix has ${planned.length}`);
  }
  recorded.forEach((record, index) => {
    if (record.id !== planned[index].id) throw new Error(`Case order mismatch at ${index}: ${record.id}`);
  });
}
assertCaseOrder(raw?.creates, matrix.cases, 'creation');
assertCaseOrder(raw?.edits, matrix.editCases, 'edit');

// Actual's test setup mints ids as id1, id2, ... and restarts the counter per
// case. Each minted id is renamed by the role it plays in the case, so the fixture
// never depends on mint order; setup ids are explicit and untouched. A role with
// two candidates fails generation.
function roleNames(kind, messages, accountMessages) {
  const roles = new Map();
  const claim = (id, role) => {
    if (roles.has(id)) return;
    if ([...roles.values()].includes(role)) throw new Error(`${kind}: two minted ids want the role ${role}`);
    roles.set(id, role);
  };
  for (const message of accountMessages) if (MINTED_ID.test(message.row)) claim(message.row, 'acct-new');
  for (const message of messages) {
    if (!MINTED_ID.test(message.row)) continue;
    if (message.dataset === 'payees' || message.dataset === 'payee_mapping') claim(message.row, 'payee-new');
    else if (message.dataset === 'transactions') {
      claim(message.row, kind === 'manual' || kind === 'transfer' ? 'txn-paired' : 'txn-new');
    }
  }
  return roles;
}

function normalizeRecord(record) {
  let messages = record.messages;
  if (record.kind === 'starting-balance') {
    // Account creation belongs to account-lifecycle: drop the account row and its
    // transfer payee, keep the Starting Balance payee and the opening transaction.
    const transferPayees = new Set(messages.filter(m => m.dataset === 'payees' && m.column === 'transfer_acct').map(m => m.row));
    messages = messages.filter(m => m.dataset !== 'accounts'
      && !((m.dataset === 'payees' || m.dataset === 'payee_mapping') && transferPayees.has(m.row)));
  }
  const roles = roleNames(record.kind, messages, record.messages.filter(m => m.dataset === 'accounts'));
  const rename = value => (typeof value === 'string' && roles.has(value) ? roles.get(value) : value);
  const expected = messages.map(message => {
    const row = rename(message.row);
    const value = message.column === 'sort_order' && message.value !== null ? SORT_ORDER_TOKEN : rename(message.value);
    if (typeof value === 'string' && /\bid\d+\b/.test(value) && !roles.has(value)) {
      throw new Error(`${record.id}: un-renamed minted id in ${message.dataset}.${message.column}: ${value}`);
    }
    return { dataset: message.dataset, row, column: message.column, value };
  });
  const output = {
    id: record.id,
    kind: record.kind,
    input: matrixByID.get(record.id),
    expected,
  };
  if (record.date !== undefined) output.input = { ...output.input, date: record.date };
  if (record.importResult !== undefined) output.importResult = record.importResult;
  return output;
}

// An edit case's minted ids are named by role: a seeded transfer's second leg `<row id>-pair`
// (reported by the runner), and what the call itself mints by the table it lands in. Ids are
// renamed in the messages and in both row sets.
function normalizeEditRecord(record) {
  const roles = new Map(Object.entries(record.seedRoles));
  const mintedRole = { transactions: 'txn-paired', payees: 'payee-new', payee_mapping: 'payee-new', rules: 'rule-new' };
  for (const message of record.messages) {
    if (!MINTED_ID.test(message.row) || roles.has(message.row)) continue;
    const role = mintedRole[message.dataset];
    if (!role) throw new Error(`${record.id}: minted id in unexpected dataset ${message.dataset}`);
    if ([...roles.values()].includes(role)) throw new Error(`${record.id}: two minted ids want the role ${role}`);
    roles.set(message.row, role);
  }
  // A whole-row update resends a seeded row's own sort order; only a new one becomes the token.
  const seededOrder = new Map(record.seeded.transactions.map(row => [row.id, row.sort_order]));
  const isNewOrder = message => message.column === 'sort_order' && message.value !== null
    && message.value !== seededOrder.get(message.row);
  const rename = value => {
    if (typeof value !== 'string') return value;
    if (roles.has(value)) return roles.get(value);
    if (/\bid\d+\b/.test(value)) throw new Error(`${record.id}: un-renamed minted id: ${value}`);
    return value;
  };
  const renameRows = tables => Object.fromEntries(Object.entries(tables).map(([table, rows]) => [
    table,
    rows
      .map(row => Object.fromEntries(Object.entries(row).map(([column, value]) => [column, rename(value)])))
      .sort((left, right) => (left.id < right.id ? -1 : 1)),
  ]));
  return {
    id: record.id,
    kind: record.kind,
    input: editByID.get(record.id),
    seeded: renameRows(record.seeded),
    expected: record.messages.map(message => ({
      dataset: message.dataset,
      row: rename(message.row),
      column: message.column,
      value: isNewOrder(message) ? SORT_ORDER_TOKEN : rename(message.value),
    })),
    rows: renameRows(record.rows),
  };
}

function accepted(record) {
  if (record.error !== null) throw new Error(`${record.id}: Actual refused: ${record.error}`);
  if (record.messages.length === 0) throw new Error(`${record.id}: Actual wrote no messages`);
  return record;
}

const matrixByID = new Map(matrix.cases.map(item => [item.id, item]));
const editByID = new Map(matrix.editCases.map(item => [item.id, item]));
const records = raw.creates.map(record => normalizeRecord(accepted(record)));
const editRecords = raw.edits.map(record => normalizeEditRecord(accepted(record)));

function contractBuffer(cases) {
  return Buffer.from([
    '{',
    `  "schemaVersion": ${SCHEMA_VERSION},`,
    `  "oracle": ${JSON.stringify({ tag: oraclePin.tag, commit: oraclePin.commit, packageVersion: oraclePin.packageVersion })},`,
    `  "syntheticData": ${JSON.stringify({ only: true })},`,
    `  "environment": ${JSON.stringify({ timeZone: TIME_ZONE, frozenNow: FROZEN_NOW, sortOrderToken: SORT_ORDER_TOKEN })},`,
    '  "cases": [',
    cases.map(record => `    ${JSON.stringify(record)}`).join(',\n'),
    '  ]',
    '}',
  ].join('\n') + '\n', 'utf8');
}
const contracts = [
  { name: contractName, records, data: contractBuffer(records) },
  { name: editContractName, records: editRecords, data: contractBuffer(editRecords) },
];
const oracleOnly = matrix.editCases
  .filter(item => item.oracleOnly)
  .map(item => ({ id: item.id, reason: item.oracleOnly }));
const caseCount = records.length + editRecords.length;
mkdirSync(outputRoot, { recursive: true });
for (const contract of contracts) writeFileSync(join(outputRoot, contract.name), contract.data);

// Manifest paths name the pinned fixture location, never the temporary --check directory.
const logicalPath = name => relative(repositoryRoot, join(fixtureDirectory, name));
const manifestText = JSON.stringify({
  schemaVersion: SCHEMA_VERSION,
  actual: { tag: oraclePin.tag, commit: oraclePin.commit, packageVersion: oraclePin.packageVersion },
  generator: {
    command: `${ORACLE_ROOT_VARIABLE}=<pinned-actual> node scripts/transactions-parity/generate.mjs`,
    sha256: sha256(readFileSync(scriptPath)),
  },
  helpers: helperPaths.map(path => ({ path, sha256: sha256(readFileSync(join(repositoryRoot, path))) })),
  seed: null,
  timeZone: TIME_ZONE,
  caseCount,
  amountUnits: 'integer minor units',
  execution: 'Actual payee-create + transactions-batch-update (added, updated, deleted), transactions-import and account-create (with a starting balance) handlers on an offline in-memory SQLite database; the CRDT messages each wrote, in write order, and for the edit cases the stored rows before and after',
  scope: 'synthetic local handler behavior only; no server round trip',
  normalization: [
    `sort_order is recorded as ${SORT_ORDER_TOKEN} when Actual writes it: its value is the frozen Date.now() ${FROZEN_NOW}, and Actualist orders rows with its own base; only the cell's presence is compared`,
    'the new transaction in a manual or transfer case is the explicit id txn-new; every other minted id is named by its role (txn-paired, txn-new, payee-new)',
    'starting-balance cases drop the account row and its transfer payee (account-lifecycle owns them) and keep the Starting Balance payee and the opening transaction',
    'CRDT messages are kept verbatim, in the order Actual wrote them; the replay compares them as a multiset',
    'edit cases name a seeded transfer\'s second leg <row id>-pair and ids the call mints txn-paired, payee-new and rule-new',
    'edit cases record transaction and payee rows before the call (with sort_order, the frozen clock) and after it (without sort_order)',
    'amounts and dates are never normalized',
  ],
  sourceFiles: sourceFiles.map(path => ({ path, sha256: sha256(readFileSync(join(checkout, path))) })),
  fixtures: contracts.map(contract => ({
    path: logicalPath(contract.name),
    sha256: sha256(contract.data),
    caseCount: contract.records.length,
    caseIDs: contract.records.map(record => record.id),
    oracleOnly: contract.name === editContractName ? oracleOnly : [],
  })),
  oracleOnly: [],
  privacy: {
    syntheticOnly: true,
    containsServerCredentials: false,
    containsPersonalFinancialData: false,
  },
}, null, 2) + '\n';
writeFileSync(join(outputRoot, manifestName), manifestText);

if (checking) {
  const drift = compareWithCommitted(fixtureDirectory, outputRoot, [contractName, editContractName, manifestName]);
  rmSync(outputRoot, { recursive: true, force: true });
  if (drift.length > 0) {
    for (const difference of drift) console.error(`transactions parity drift: ${difference}`);
    process.exit(1);
  }
  console.log(`Transactions parity fixtures match a fresh generation (${records.length} creation, ${editRecords.length} edit cases).`);
} else {
  console.log(`Generated transactions parity fixtures (${oraclePin.tag}, ${records.length} creation, ${editRecords.length} edit cases, oracle ${oracleSeconds}s).`);
}
