#!/usr/bin/env node

// Generates the split editor fixture from Actual's own transaction page, register hook and
// handlers at the pinned release. Usage and flow: README.md.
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
import { CASES, DATE, ORACLE_ONLY, SAVE_NOT_OFFERED, TIME_ZONE, WORLD } from './cases.mjs';
import { normalizer } from './normalize.mjs';

const scriptPath = fileURLToPath(import.meta.url);
const scriptDirectory = dirname(scriptPath);
const repositoryRoot = resolve(scriptDirectory, '..', '..');
const SCHEMA_VERSION = 1;
const contractName = 'split-editor-contract.json';
const manifestName = 'split-editor-manifest.json';
const helperPaths = [
  'scripts/split-editor-parity/cases.mjs',
  'scripts/split-editor-parity/normalize.mjs',
  'scripts/split-editor-parity/server.template',
  'scripts/split-editor-parity/client.template',
  'scripts/parity/lib/oracle-pin.mjs',
  'scripts/parity/lib/fixture-diff.mjs',
  'scripts/parity/lib/oracle-scratch.mjs',
];
// Pinned in the generator: a different Actual source fails before anything is written.
const expectedSourceHashes = {
  'packages/desktop-client/src/components/mobile/transactions/TransactionEdit.tsx':
    'cef43b37b9fa7a0195545354b90a155fc80cbfedbab41af59b512573dc676553',
  'packages/desktop-client/src/components/mobile/transactions/SplitAmountInput.tsx':
    '63c42d90b10d37e822cacf2039fc1e4bcbf389ee2684deb597c69412cedaf26e',
  'packages/desktop-client/src/components/mobile/transactions/AmountInput.tsx':
    '2c239feefac5f2ebf0082ecb8b1052d2ac61a9b8340925d416d58de33bed317f',
  'packages/desktop-client/src/components/mobile/transactions/FocusableAmountInput.tsx':
    '9f77f1b7d9b0f60c68ed754c7edb9531f335cc991f74a36678d2a7fb115b4793',
  'packages/desktop-client/src/components/util/AmountInput.tsx':
    'ea43e67778e57b1b6cd63628bffee488ef367fab456182e4f7a93695068b02b0',
  'packages/desktop-client/src/components/mobile/MobileForms.tsx':
    '1078bfe9d701d2207a5a4be8caa5326a9c973e81aea32571792b81dd49ff1b31',
  'packages/desktop-client/src/components/mobile/utils.ts':
    '1ed5efade6825aa09e24ac253adf56fe2483f4d5ef10206b010a42f755fee92b',
  'packages/desktop-client/src/hooks/useSingleActiveEditForm.tsx':
    '70d0228d7496b7e1870087b0d534a474257345728e66dbce43380f5d3225766c',
  'packages/desktop-client/src/hooks/useTransactionBatchActions.ts':
    'c29e148adeeb315e6cf6c14f64f2a267fb67d9198e1cd10da1689c05070895b5',
  'packages/desktop-client/src/components/transactions/TransactionList.tsx':
    'b62b9fe381dac2daafacc79da299b0383a0ec7001286c9877739046d6e3e82f0',
  'packages/desktop-client/src/components/transactions/TransactionsTable.tsx':
    'e629cace58e7540e49ba5347e9d249f75966f662a3ac82d5c7327b5a6ff65691',
  'packages/desktop-client/src/mocks.tsx':
    '82d2bb21897a0d802268f4f9e717291e80389ede78afbe4eed8f264d1887baf6',
  'packages/desktop-client/src/mocks/connection.ts':
    'c3389c6f099f5ca508a5c036b75ec6fe285a571ccc44af13456e0cd6827188ef',
  'packages/loot-core/src/shared/transactions.ts':
    '99563d32b2fcefa4a33e512fbdb4c3d9c5ba804e9fc9acd50054f2b58addd5c9',
  'packages/loot-core/src/server/transactions/index.ts':
    '2c32a9e4a3f54da01dd54d9a141abaef9f3740daa6900640f804da17db9e6c02',
  'packages/loot-core/src/server/transactions/transfer.ts':
    '309ebae609b20dee6053bc0a84e80e310a0d53fd4aed7c284d7e4379c9305701',
  'packages/loot-core/src/server/transactions/app.ts':
    '6fbfa6064e60e2817fa9870a8e1762a69ee10d1b87893f40ab49dd683cac767c',
  'packages/loot-core/src/server/db/index.ts':
    '7a626d81b749ff00710bd95efc851d911291be3ca299636e4644f8509799c3b9',
  'packages/loot-core/src/server/aql/schema/index.ts':
    '2e460034ff87e0aa46cfe52a524e5bec27686e1e3dc028e9546af56ce58359cd',
  'packages/loot-core/src/server/aql/schema/executors.ts':
    'f8869a70b722beec361f1309e7a92f9b982b480314ae63c3b97ae161be93d375',
};

if (!hasOracleRoot()) {
  console.error(`Oracle required: set ${ORACLE_ROOT_VARIABLE} to a clean checkout of Actual ${oraclePin.tag}.`);
  process.exit(2);
}
const checking = process.argv.includes('--check');
const checkout = pinnedOracleRoot();
const fixtureDirectory = pinnedFixtureDirectory('SplitEditor');
const outputRoot = checking
  ? mkdtempSync(join(tmpdir(), 'actualist-split-editor-check-'))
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
  const workDirectory = mkdtempSync(join(tmpdir(), 'actualist-split-editor-run-'));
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
        // The connection is replaced for every importer.
        `  const alias = [{ find: /^@actual-app\\/core\\/platform\\/client\\/connection$/, replacement: ${JSON.stringify(join(packageRoot, 'src/mocks/connection.ts'))} }];`,
        '  const existing = Array.isArray(config.resolve?.alias) ? config.resolve.alias : Object.entries(config.resolve?.alias ?? {}).map(([find, replacement]) => ({ find, replacement }));',
        `  return { ...config, resolve: { ...config.resolve, alias: [...alias, ...existing] }, test: { ...config.test, include: ${include} } };`,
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
  runnerName: `split-editor-${mode}.test.ts`,
  plan: { mode, world: WORLD, cases },
});

assertPinnedOracle(checkout, 'before generating');
const started = Date.now();
const seeded = server('seed', CASES);
const client = runRunner({
  template: 'client.template',
  packageRelative: 'packages/desktop-client',
  runnerName: 'split-editor-client.test.tsx',
  plan: { world: WORLD, date: DATE, cases: CASES, seeded },
});
const persisted = server('persist', CASES.map((item, index) => ({ ...item, sends: client[index].sends.map(send => send.args) })));
assertPinnedOracle(checkout, 'after generating');
const oracleSeconds = ((Date.now() - started) / 1000).toFixed(1);

for (const [name, recorded] of [['seed', seeded], ['client', client], ['persist', persisted]]) {
  if (recorded.length !== CASES.length) throw new Error(`${name} run returned ${recorded.length} cases; the plan has ${CASES.length}`);
  recorded.forEach((record, index) => {
    if (record.id !== CASES[index].id) throw new Error(`${name} order mismatch at ${index}: ${record.id}`);
  });
}

const normalize = normalizer(WORLD);
const PERSISTING = new Set(['save', 'deleteTransaction', 'batchDelete']);
const records = CASES.map((item, index) => {
  const run = client[index];
  const seededIDs = new Set(seeded[index].rows.map(row => row.id));
  const last = item.steps.at(-1);
  const persists = last !== undefined && PERSISTING.has(last.op);
  const states = item.client === 'desktop'
    ? []
    : run.steps.map((entry, position) => ({
        op: entry.step?.op ?? 'open',
        ...normalize.state(entry.state, `${item.id} state ${position}`),
      }));
  const lastRun = run.steps.at(-1);
  const sentAtEnd = run.sends.some(send => send.step === item.steps.length - 1);
  return {
    id: item.id,
    client: item.client,
    description: item.description,
    // The input: the stored rows as Actual seeded them, or the transaction being added, and the steps.
    seeded: seeded[index].rows,
    newTransaction: item.newTransaction,
    steps: item.steps,
    expected: {
      states,
      // For a case ending in a save or a delete: whether that last step sent anything, and the
      // stored rows after every call the run sent.
      sent: persists ? sentAtEnd : null,
      saveOffered: last?.op === 'save' ? lastRun.offered : null,
      confirmations: run.steps.flatMap(entry => entry.confirmed ?? []),
      rows: persists ? normalize.rows(persisted[index].rows, seededIDs, item.id) : null,
    },
  };
});

// The author's intent: every planned save reaches the page's save button, except where the case
// is about its absence.
for (const record of records) {
  const offered = record.expected.saveOffered;
  if (offered !== null && offered !== !SAVE_NOT_OFFERED.includes(record.id)) {
    throw new Error(`${record.id}: the page ${offered ? 'offered' : 'did not offer'} the planned save; no fixture written`);
  }
}

const contractText = [
  '{',
  `  "schemaVersion": ${SCHEMA_VERSION},`,
  `  "oracle": ${JSON.stringify({ tag: oraclePin.tag, commit: oraclePin.commit, packageVersion: oraclePin.packageVersion })},`,
  `  "syntheticData": ${JSON.stringify({ only: true, date: DATE, world: WORLD })},`,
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
    command: `${ORACLE_ROOT_VARIABLE}=<pinned-actual> node scripts/split-editor-parity/generate.mjs`,
    sha256: sha256(readFileSync(scriptPath)),
  },
  helpers: helperPaths.map(path => ({ path, sha256: sha256(readFileSync(join(repositoryRoot, path))) })),
  seed: null,
  timeZone: TIME_ZONE,
  amountUnits: 'integer minor units, signed as stored',
  execution: "Three vitest runs. Seed (loot-core, offline database): the world and each case's rows through upstream's db functions, a split parent's error by recalculateSplit; the stored rows and the client's reads are recorded. Client (desktop-client): Actual's real mobile web TransactionEdit page driven through its own controls, picker and confirmation modals answered through the callbacks the page gave them, with only the connection mocked (rules-run returns the transaction unchanged); desktop cases call the real useTransactionBatchActions().onBatchDelete. Persist (loot-core): each case reseeded, the recorded transactions-batch-update calls sent to the real handler, the stored rows recorded.",
  scope: 'synthetic local behavior only; no rules and no server round trip',
  normalization: [
    'shown payee, category and account names are mapped back to ids; amounts are integer minor units',
    "a parent's stored category is omitted (Actual's views read null for a parent); NULL and empty notes compare equal",
    'sort_order is kept for splits and compared by presence for new transfer legs; a deleted row keeps only its deletion',
    'a deletion the page sends for a split it never stored is left out: no read shows that row',
    'ids a run minted are renamed by role: the added transaction txn, its new splits new-1.. in stored order, a new transfer leg pair:<linked id>',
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
    for (const difference of drift) console.error(`split editor parity drift: ${difference}`);
    process.exit(1);
  }
  console.log(`Split editor fixtures match a fresh generation (${records.length} cases).`);
} else {
  console.log(`Generated split editor fixture (${oraclePin.tag}, ${records.length} cases, oracle ${oracleSeconds}s).`);
}
