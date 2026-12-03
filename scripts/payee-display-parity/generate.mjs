#!/usr/bin/env node

// Generates the payee display fixture from Actual's own query handlers and screen components at
// the pinned release. Usage and flow: README.md.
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
import { ACCOUNTS, PAYEES, TIME_ZONE, TRANSACTIONS } from './cases.mjs';

const scriptPath = fileURLToPath(import.meta.url);
const scriptDirectory = dirname(scriptPath);
const repositoryRoot = resolve(scriptDirectory, '..', '..');
const SCHEMA_VERSION = 1;
const contractName = 'payee-display-contract.json';
const manifestName = 'payee-display-manifest.json';
const UNKNOWN_PAYEE = 'no-such-payee';
const helperPaths = [
  'scripts/payee-display-parity/cases.mjs',
  'scripts/payee-display-parity/data-runner.template',
  'scripts/payee-display-parity/screen-runner.template',
  'scripts/parity/lib/oracle-pin.mjs',
  'scripts/parity/lib/fixture-diff.mjs',
  'scripts/parity/lib/oracle-scratch.mjs',
];
// Pinned in the generator: a different Actual source fails before anything is written.
const expectedSourceHashes = {
  'packages/loot-core/src/server/db/index.ts':
    '7a626d81b749ff00710bd95efc851d911291be3ca299636e4644f8509799c3b9',
  'packages/loot-core/src/server/aql/schema/index.ts':
    '2e460034ff87e0aa46cfe52a524e5bec27686e1e3dc028e9546af56ce58359cd',
  'packages/loot-core/src/server/aql/compiler.ts':
    '6448895f96f1d01bf861aad524d7828b6f751fe5f824b7d88ba2039860dcdfc3',
  'packages/desktop-client/src/hooks/useDisplayPayee.tsx':
    '861870c5a326841bef1eb5aa0907b0c934ee8e83a9ed294702723bfb07bca9d9',
  'packages/desktop-client/src/payees/queries.ts':
    '802a1bb055deafddaa622c87816e8227fb83733258649f8277464750787f8fb4',
  'packages/desktop-client/src/components/mobile/transactions/TransactionListItem.tsx':
    '6d4d0f56b48e626e1e080113c9a8c4e7d7fbdddb060bf5d08ed0908c2c716808',
  'packages/desktop-client/src/components/rules/Value.tsx':
    '73c1c36fa04fc5961566b8ba605455782e99e09f274d32b84f7e84a27b320443',
  'packages/desktop-client/src/components/util/DisplayId.tsx':
    'f49b2d9dca7192fcbca149c67de1ffa1e46ec3abc097cb8846bc95258e437253',
};

if (!hasOracleRoot()) {
  console.error(`Oracle required: set ${ORACLE_ROOT_VARIABLE} to a clean checkout of Actual ${oraclePin.tag}.`);
  process.exit(2);
}
const checking = process.argv.includes('--check');
const checkout = pinnedOracleRoot();
const fixtureDirectory = pinnedFixtureDirectory('PayeeDisplay');
const outputRoot = checking
  ? mkdtempSync(join(tmpdir(), 'actualist-payee-display-check-'))
  : resolve(argument('--output') ?? fixtureDirectory);

function argument(name) {
  const index = process.argv.indexOf(name);
  return index === -1 ? null : process.argv[index + 1];
}

function sha256(data) {
  return createHash('sha256').update(data).digest('hex');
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
const yarnPath = join(checkout, '.yarn/releases/yarn-4.17.1.cjs');
if (!existsSync(yarnPath)) throw new Error('Install the pinned Actual checkout with Yarn 4.17.1 before generating');

const workDirectory = mkdtempSync(join(tmpdir(), 'actualist-payee-display-run-'));

// Runs one runner from a git-ignored folder of `packageRelative`, under the package's own vitest
// config with `include` widened to that folder, and returns the JSON it wrote.
function runRunner({ packageRelative, template, extension, config, plan }) {
  const packageRoot = join(checkout, packageRelative);
  const scratch = ignoredRunnerDirectory(checkout, packageRelative);
  try {
    const planPath = join(workDirectory, `${template}.plan.json`);
    const outputPath = join(workDirectory, `${template}.output.json`);
    const runnerRelative = join(scratch.packageRelative, `payee-display.test.${extension}`);
    const configPath = join(scratch.directory, 'vitest.config.mts');
    const dataDirectory = join(scratch.directory, 'data');
    writeFileSync(planPath, JSON.stringify(plan));
    mkdirSync(dataDirectory, { recursive: true });
    writeFileSync(
      join(packageRoot, runnerRelative),
      readFileSync(join(scriptDirectory, template), 'utf8')
        .replace('__PLAN_PATH__', JSON.stringify(planPath))
        .replace('__OUTPUT_PATH__', JSON.stringify(outputPath)),
    );
    const include = JSON.stringify(`${scratch.packageRelative}/*.test.${extension}`);
    writeFileSync(configPath, [
      `import base from ${JSON.stringify(join(packageRoot, config))};`,
      'export default async env => {',
      "  const config = typeof base === 'function' ? await base(env) : base;",
      `  return { ...config, test: { ...config.test, include: [${include}] } };`,
      '};',
      '',
    ].join('\n'));
    const result = spawnSync(
      process.execPath,
      [yarnPath, 'vitest', '--run', '--root', packageRoot, '--config', configPath, runnerRelative],
      {
        cwd: packageRoot,
        encoding: 'utf8',
        env: { ...process.env, TZ: TIME_ZONE, ACTUAL_DATA_DIR: dataDirectory },
        maxBuffer: 256 * 1024 * 1024,
      },
    );
    if (result.status !== 0) {
      process.stderr.write((result.stdout ?? '').slice(-20000));
      process.stderr.write((result.stderr ?? '').slice(-20000));
      throw new Error(`${template} failed with status ${result.status}`);
    }
    return JSON.parse(readFileSync(outputPath, 'utf8'));
  } finally {
    scratch.cleanup();
  }
}

assertPinnedOracle(checkout, 'before generating');
const started = Date.now();
const payeeIDs = [...PAYEES.map(payee => payee.id), UNKNOWN_PAYEE];
let data;
let screens;
try {
  data = runRunner({
    packageRelative: 'packages/loot-core',
    template: 'data-runner.template',
    extension: 'ts',
    config: 'vitest.config.ts',
    plan: { accounts: ACCOUNTS, payees: PAYEES, transactions: TRANSACTIONS },
  });
  screens = runRunner({
    packageRelative: 'packages/desktop-client',
    template: 'screen-runner.template',
    extension: 'tsx',
    config: 'vite.config.mts',
    plan: { ...data, world: undefined, payeeIDs },
  });
} finally {
  rmSync(workDirectory, { force: true, recursive: true });
}
assertPinnedOracle(checkout, 'after generating');
const oracleSeconds = ((Date.now() - started) / 1000).toFixed(1);

const listed = new Map(data.payees.map(payee => [payee.id, payee.name]));
const payees = payeeIDs.map(id => ({
  id,
  listed: listed.has(id),
  // payees-get: the name Actual's screens are given for the payee.
  name: listed.has(id) ? listed.get(id) : null,
  ruleValue: screens.ruleValues[id],
  displayID: screens.displayIDs[id],
}));
const transactions = data.transactions.map(transaction => ({
  id: transaction.id,
  isParent: transaction.is_parent,
  parentID: transaction.parent_id,
  // The payee id Actual's transactions query returns.
  payee: transaction.payee,
  table: screens.table[transaction.id],
  mobileRow: screens.mobileRows[transaction.id] ?? null,
}));
if (transactions.length !== TRANSACTIONS.length) throw new Error('a planned transaction was not recorded');
const caseIDs = [...payees.map(payee => `payee:${payee.id}`), ...transactions.map(t => `transaction:${t.id}`)];

const contractText = [
  '{',
  `  "schemaVersion": ${SCHEMA_VERSION},`,
  `  "oracle": ${JSON.stringify({ tag: oraclePin.tag, commit: oraclePin.commit, packageVersion: oraclePin.packageVersion })},`,
  `  "syntheticData": ${JSON.stringify({ only: true })},`,
  `  "environment": ${JSON.stringify({ timeZone: TIME_ZONE })},`,
  `  "world": ${JSON.stringify(data.world)},`,
  '  "payees": [',
  payees.map(record => `    ${JSON.stringify(record)}`).join(',\n'),
  '  ],',
  '  "transactions": [',
  transactions.map(record => `    ${JSON.stringify(record)}`).join(',\n'),
  '  ]',
  '}',
].join('\n') + '\n';
const contractData = Buffer.from(contractText, 'utf8');
mkdirSync(outputRoot, { recursive: true });
writeFileSync(join(outputRoot, contractName), contractData);

// Manifest paths name the pinned fixture location, never the temporary --check directory.
const logicalPath = name => relative(repositoryRoot, join(fixtureDirectory, name));
const manifestText = JSON.stringify({
  schemaVersion: SCHEMA_VERSION,
  actual: { tag: oraclePin.tag, commit: oraclePin.commit, packageVersion: oraclePin.packageVersion },
  generator: {
    command: `${ORACLE_ROOT_VARIABLE}=<pinned-actual> node scripts/payee-display-parity/generate.mjs`,
    sha256: sha256(readFileSync(scriptPath)),
  },
  helpers: helperPaths.map(path => ({ path, sha256: sha256(readFileSync(join(repositoryRoot, path))) })),
  seed: null,
  timeZone: TIME_ZONE,
  caseCount: caseIDs.length,
  execution: "Actual's payees-get, accounts-get and transactions query on an offline in-memory SQLite database; then, under vitest, its useDisplayPayee hook inside DisplayPayeeProvider, the mobile TransactionListItem, the rules list's Value and the schedules table's DisplayId rendered on that data",
  scope: 'synthetic local behavior only; no server round trip',
  sourceFiles: Object.keys(expectedSourceHashes).map(path => ({ path, sha256: sha256(readFileSync(join(checkout, path))) })),
  fixtures: [{
    path: logicalPath(contractName),
    sha256: sha256(contractData),
    caseCount: caseIDs.length,
    caseIDs,
  }],
  oracleOnly: [],
  privacy: { syntheticOnly: true, containsServerCredentials: false, containsPersonalFinancialData: false },
}, null, 2) + '\n';
writeFileSync(join(outputRoot, manifestName), manifestText);

if (checking) {
  const drift = compareWithCommitted(fixtureDirectory, outputRoot, [contractName, manifestName]);
  rmSync(outputRoot, { recursive: true, force: true });
  if (drift.length > 0) {
    for (const difference of drift) console.error(`payee display parity drift: ${difference}`);
    process.exit(1);
  }
  console.log(`Payee display parity fixtures match a fresh generation (${caseIDs.length} cases).`);
} else {
  console.log(`Generated payee display parity fixture (${oraclePin.tag}, ${caseIDs.length} cases, oracle ${oracleSeconds}s).`);
}
