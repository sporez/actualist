#!/usr/bin/env node

// Generates the overspent categories fixture from Actual's own code at the pinned release.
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
import { CASES, CURRENT_MONTH, SHEET_MONTHS, TIME_ZONE, TODAY } from './cases.mjs';

const scriptPath = fileURLToPath(import.meta.url);
const scriptDirectory = dirname(scriptPath);
const repositoryRoot = resolve(scriptDirectory, '..', '..');
const SCHEMA_VERSION = 1;
const contractName = 'overspent-contract.json';
const manifestName = 'overspent-manifest.json';
const helperPaths = [
  'scripts/overspent-parity/cases.mjs',
  'scripts/overspent-parity/budget-runner.template',
  'scripts/overspent-parity/hook-runner.template',
  'scripts/parity/lib/oracle-pin.mjs',
  'scripts/parity/lib/fixture-diff.mjs',
  'scripts/parity/lib/oracle-scratch.mjs',
];
// Pinned in the generator: a different Actual source fails before anything is written.
const expectedSourceHashes = {
  'packages/desktop-client/src/hooks/useOverspentCategories.ts':
    '50997b47da62176771cba206dae620c1cdc75162b7e49f605f6dc525cd1c17fb',
  'packages/desktop-client/src/hooks/useCategories.ts':
    '716402230674158509ee158ff6f8893aa21f8da92aa870e85d9a4af34ad55fc4',
  'packages/desktop-client/src/hooks/useSpreadsheet.tsx':
    'c8aca4a907d1662acab44a4f1e8fb681c36a8dffc49fbfe314e2c38cdb9bcc65',
  'packages/desktop-client/src/hooks/useSyncedPref.ts':
    '2a0cd9246714328dc879e5e3e19191077058286c0b1dbc992cdf6c2fad0fbb1b',
  'packages/desktop-client/src/spreadsheet/bindings.ts':
    '369829fef24616bc76cf6a4b664ef5286ac53940aabdf2d5e6779f6dc593265f',
  'packages/desktop-client/src/budget/queries.ts':
    '8e47af4f052fc4570ea6a02a916e7b3230578ef1c2f5c64dd65d3924430343ec',
  'packages/desktop-client/src/mocks.tsx':
    '82d2bb21897a0d802268f4f9e717291e80389ede78afbe4eed8f264d1887baf6',
  'packages/desktop-client/src/mocks/connection.ts':
    'c3389c6f099f5ca508a5c036b75ec6fe285a571ccc44af13456e0cd6827188ef',
  'packages/desktop-client/src/prefs/prefsSlice.ts':
    '1bd2bae3f44ed3883b020c183718ef1cd2e63c6989b8c51e6172e926edc38bd6',
  'packages/loot-core/src/server/budget/base.ts':
    '6f56290497c7fb0a4b59247b9dbfc5bd7e37bb24740e2822afe53458f78eab91',
  'packages/loot-core/src/server/budget/app.ts':
    'b0f5014bdb243cc153641c18b8512c5eb2cc44eb52bae74d2c2c30829e5b38f5',
  'packages/loot-core/src/server/db/index.ts':
    '7a626d81b749ff00710bd95efc851d911291be3ca299636e4644f8509799c3b9',
  'packages/loot-core/src/server/spreadsheet/app.ts':
    '65c5515cb8514ada39feaabf9b79a32ea04ec7957303855f91ef7339592d422f',
  'packages/loot-core/src/server/sheet.ts':
    'c09b7ff8ce8737d22e0810c5e1b3d23f97b72e000e26e5b32010d7cf1d3f9555',
  'packages/loot-core/src/shared/months.ts':
    '7fb8010b085fb87c0dfcd09f24acc1d7d5ec958e7981b2a335917491328a2aa5',
};

if (!hasOracleRoot()) {
  console.error(`Oracle required: set ${ORACLE_ROOT_VARIABLE} to a clean checkout of Actual ${oraclePin.tag}.`);
  process.exit(2);
}
const checking = process.argv.includes('--check');
const checkout = pinnedOracleRoot();
const fixtureDirectory = pinnedFixtureDirectory('Overspent');
const outputRoot = checking
  ? mkdtempSync(join(tmpdir(), 'actualist-overspent-check-'))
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
function runRunner({ template, packageRelative, runnerName, plan, dataDirectory = false }) {
  const packageRoot = join(checkout, packageRelative);
  const scratch = ignoredRunnerDirectory(checkout, packageRelative);
  const runnerRelative = join(scratch.packageRelative, runnerName);
  const configPath = join(scratch.directory, 'vitest.config.mts');
  const workDirectory = mkdtempSync(join(tmpdir(), 'actualist-overspent-run-'));
  const planPath = join(workDirectory, 'plan.json');
  const outputPath = join(workDirectory, 'records.json');
  const runner = readFileSync(join(scriptDirectory, template), 'utf8')
    .replace('__PLAN_PATH__', JSON.stringify(planPath))
    .replace('__OUTPUT_PATH__', JSON.stringify(outputPath));
  const extension = runnerName.slice(runnerName.indexOf('.'));
  const include = `[${JSON.stringify(`${scratch.packageRelative}/*${extension}`)}]`;
  const config = packageRelative === 'packages/loot-core'
    ? [
      `import base from ${JSON.stringify(join(packageRoot, 'vitest.config.ts'))};`,
      `export default { ...base, test: { ...base.test, include: ${include} } };`,
      '',
    ]
    : [
      `import base from ${JSON.stringify(join(packageRoot, 'vite.config.mts'))};`,
      'export default async env => {',
      '  const config = await base(env);',
      `  return { ...config, test: { ...config.test, include: ${include} } };`,
      '};',
      '',
    ];
  try {
    writeFileSync(planPath, JSON.stringify(plan));
    writeFileSync(join(packageRoot, runnerRelative), runner);
    writeFileSync(configPath, config.join('\n'));
    const environment = { ...process.env, TZ: TIME_ZONE };
    if (dataDirectory) {
      environment.ACTUAL_DATA_DIR = join(scratch.directory, 'data');
      mkdirSync(environment.ACTUAL_DATA_DIR, { recursive: true });
    }
    run([yarnPath, 'vitest', '--run', '--root', packageRoot, '--config', configPath, runnerRelative, '--reporter=dot'], environment, packageRoot);
    return JSON.parse(readFileSync(outputPath, 'utf8'));
  } finally {
    scratch.cleanup();
    rmSync(workDirectory, { force: true, recursive: true });
  }
}

assertPinnedOracle(checkout, 'before generating');
const started = Date.now();

const budgets = runRunner({
  template: 'budget-runner.template',
  packageRelative: 'packages/loot-core',
  runnerName: 'overspent-budgets.test.ts',
  plan: { today: TODAY, currentMonth: CURRENT_MONTH, sheetMonths: SHEET_MONTHS, cases: CASES },
  dataDirectory: true,
});
if (!Array.isArray(budgets) || budgets.length !== CASES.length) {
  throw new Error(`Budget runner returned ${budgets?.length} cases; the plan has ${CASES.length}`);
}
budgets.forEach((record, index) => {
  if (record.id !== CASES[index].id) throw new Error(`Budget order mismatch at ${index}: ${record.id}`);
});

const hooks = runRunner({
  template: 'hook-runner.template',
  packageRelative: 'packages/desktop-client',
  runnerName: 'overspent-hooks.test.tsx',
  plan: {
    cases: CASES.map((item, index) => ({ id: item.id, budgetType: item.budgetType, steps: budgets[index].steps })),
  },
});
assertPinnedOracle(checkout, 'after generating');
const oracleSeconds = ((Date.now() - started) / 1000).toFixed(1);
if (!Array.isArray(hooks) || hooks.length !== CASES.length) {
  throw new Error(`Hook runner returned ${hooks?.length} cases; the plan has ${CASES.length}`);
}

const records = CASES.map((item, index) => {
  const budget = budgets[index];
  const hook = hooks[index];
  if (hook.id !== item.id) throw new Error(`Hook order mismatch at ${index}: ${hook.id}`);
  return {
    id: item.id,
    description: item.description,
    budgetType: item.budgetType,
    world: budget.world,
    steps: budget.steps.map((step, stepIndex) => {
      const result = hook.steps[stepIndex];
      if (result.month !== step.month) throw new Error(`${item.id}: hook step ${stepIndex} is ${result.month}, expected ${step.month}`);
      return {
        month: step.month,
        listed: step.categories.list.map(entry => entry.id),
        cells: step.cells,
        categories: result.categories,
        amounts: result.amounts,
        total: result.total,
      };
    }),
  };
});

// The author's intent per case. A miss means the scenario does not reach the state it describes,
// so no fixture is written.
const misses = [];
for (const [index, item] of CASES.entries()) {
  const record = records[index];
  for (const [stepIndex, categoryID, state] of item.reaches ?? []) {
    const cells = record.steps[stepIndex]?.cells[categoryID];
    const ok = {
      negative: typeof cells?.leftover === 'number' && cells.leftover < 0,
      zero: cells?.leftover === 0,
      positive: typeof cells?.leftover === 'number' && cells.leftover > 0,
      carryover: cells?.carryover === true,
      'no-carryover': cells?.carryover === false,
      'no-cell': cells?.leftover === null,
    }[state];
    if (!ok) misses.push(`${item.id} step ${stepIndex} ${categoryID}: wanted ${state}, cells ${JSON.stringify(cells)}`);
  }
}
if (misses.length > 0) {
  for (const miss of misses) console.error(`overspent expectation: ${miss}`);
  throw new Error(`${misses.length} expectation(s) missed; no fixture written`);
}

const contractText = [
  '{',
  `  "schemaVersion": ${SCHEMA_VERSION},`,
  `  "oracle": ${JSON.stringify({ tag: oraclePin.tag, commit: oraclePin.commit, packageVersion: oraclePin.packageVersion })},`,
  `  "syntheticData": ${JSON.stringify({ only: true, today: TODAY, currentMonth: CURRENT_MONTH, sheetMonths: SHEET_MONTHS })},`,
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
    command: `${ORACLE_ROOT_VARIABLE}=<pinned-actual> node scripts/overspent-parity/generate.mjs`,
    sha256: sha256(readFileSync(scriptPath)),
  },
  helpers: helperPaths.map(path => ({ path, sha256: sha256(readFileSync(join(repositoryRoot, path))) })),
  seed: null,
  timeZone: TIME_ZONE,
  amountUnits: 'integer minor units',
  execution: "Budget runner: each case's world seeded through loot-core's db functions on an offline in-memory SQLite database, the budget sheets built by budget/createBudget with the clock frozen, then the get-categories handler's payload and every category's leftover and carryover cell recorded for each asked month. Hook runner: Actual's useOverspentCategories under renderHook with the real SpreadsheetProvider, useCategories and synced-preference store; only the connection is mocked, answering get-categories and get-cell with the recorded values, and the hook is rerendered through the case's months.",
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
    for (const difference of drift) console.error(`overspent parity drift: ${difference}`);
    process.exit(1);
  }
  console.log(`Overspent fixtures match a fresh generation (${records.length} cases).`);
} else {
  console.log(`Generated overspent fixture (${oraclePin.tag}, ${records.length} cases, oracle ${oracleSeconds}s).`);
}
