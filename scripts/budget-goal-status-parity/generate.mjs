#!/usr/bin/env node

// Generates the budget goal status fixture from Actual's own code at the pinned release.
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
import { CURRENT_MONTH, SEQUENCE_CASES, SHEET_MONTHS, STATES, TIME_ZONE, TODAY, TONE_CASES } from './cases.mjs';

const scriptPath = fileURLToPath(import.meta.url);
const scriptDirectory = dirname(scriptPath);
const repositoryRoot = resolve(scriptDirectory, '..', '..');
const SCHEMA_VERSION = 1;
const contractName = 'budget-goal-status-contract.json';
const manifestName = 'budget-goal-status-manifest.json';
const helperPaths = [
  'scripts/budget-goal-status-parity/cases.mjs',
  'scripts/budget-goal-status-parity/sequence-runner.template',
  'scripts/budget-goal-status-parity/tone-runner.template',
  'scripts/parity/lib/oracle-pin.mjs',
  'scripts/parity/lib/fixture-diff.mjs',
];
// Pinned in the generator: a different Actual source fails before anything is written.
const expectedSourceHashes = {
  'packages/desktop-client/src/components/budget/util.ts':
    '81906f4207ed9b147682e96daf58c9e2abd094158dc98f7efc7bae12ca0a661a',
  'packages/desktop-client/src/components/budget/BalanceWithCarryover.tsx':
    '3134d4c931eaf8116343944409029ecca66621aaae87cca8889207c860afbc4c',
  'packages/desktop-client/src/components/budget/GoalStatus.tsx':
    '264fe7827e4733aeab2acf837eeafc25ee111510f3e5fee24e142d65933a7ab2',
  'packages/desktop-client/src/components/mobile/budget/BalanceCell.tsx':
    '425de3d7166eea7196db19b77e899d661c40afa93d12e3a6f9250a068bc1f27e',
  'packages/desktop-client/src/hooks/useFeatureFlag.ts':
    '9cd5011208471da42bb845c0966259b8505c629755ecc0432c79d4ff8a8c75bf',
  'packages/desktop-client/src/spreadsheet/bindings.ts':
    '369829fef24616bc76cf6a4b664ef5286ac53940aabdf2d5e6779f6dc593265f',
  'packages/desktop-client/src/prefs/prefsSlice.ts':
    '1bd2bae3f44ed3883b020c183718ef1cd2e63c6989b8c51e6172e926edc38bd6',
  'packages/desktop-client/src/components/modals/EnvelopeBudgetMonthMenuModal.tsx':
    '419c0deb8e25ee061cff95772c41f3e7e09bef32a51af7dd3ec12ce0191390f5',
  'packages/desktop-client/src/components/mobile/budget/BudgetCell.tsx':
    '1365f98d4fb150e663eeb54aa133e307cdbf0f8d5ac7caef0da3f324ab5530f8',
  'packages/component-library/src/theme.ts':
    'adf1ab5fee04109790b7abfe9fcde324d58e5a0b0c5338622ce397cc4f026104',
  'packages/loot-core/src/shared/util.ts':
    '9ea3252854b0cc2f9f237cd9a2fa9b2e23fa856921ce5841cb0b44141a0a6dd1',
  'packages/loot-core/src/server/budget/goal-template.ts':
    '446052b7e18f3c48cb6e0cc1d006d7b0bd92a60e4d10400de83b1bce4f112279',
  'packages/loot-core/src/server/budget/category-template-context.ts':
    'cbf06f543b4d90aed83af367552cd97ebdea8a548664a3b75021efc701215ba1',
  'packages/loot-core/src/server/budget/actions.ts':
    '92fa792ba865ec7623af56b8bd5eccd006521571416684a31d6353627f629251',
  'packages/loot-core/src/server/budget/base.ts':
    '6f56290497c7fb0a4b59247b9dbfc5bd7e37bb24740e2822afe53458f78eab91',
  'packages/loot-core/src/server/sheet.ts':
    'c09b7ff8ce8737d22e0810c5e1b3d23f97b72e000e26e5b32010d7cf1d3f9555',
};

if (!hasOracleRoot()) {
  console.error(`Oracle required: set ${ORACLE_ROOT_VARIABLE} to a clean checkout of Actual ${oraclePin.tag}.`);
  process.exit(2);
}
const checking = process.argv.includes('--check');
const checkout = pinnedOracleRoot();
const fixtureDirectory = pinnedFixtureDirectory('BudgetGoalStatus');
const outputRoot = checking
  ? mkdtempSync(join(tmpdir(), 'actualist-budget-goal-status-check-'))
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
  const workDirectory = mkdtempSync(join(tmpdir(), 'actualist-budget-goal-status-run-'));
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

const sequences = runRunner({
  template: 'sequence-runner.template',
  packageRelative: 'packages/loot-core',
  runnerName: 'budget-goal-status-sequences.test.ts',
  plan: { today: TODAY, currentMonth: CURRENT_MONTH, sheetMonths: SHEET_MONTHS, cases: SEQUENCE_CASES },
  dataDirectory: true,
});
if (!Array.isArray(sequences) || sequences.length !== SEQUENCE_CASES.length) {
  throw new Error(`Sequence runner returned ${sequences?.length} cases; the plan has ${SEQUENCE_CASES.length}`);
}

// Every recorded sequence state becomes a tone case too, on the setting Actual's budget screen has
// with goal templates on: the flag set, the default number format.
const sequenceToneID = (caseID, stateIndex, month, category) => `seq-${caseID}-s${stateIndex}-${month}-${category}`;
const sequenceToneCases = sequences.flatMap((record, caseIndex) => {
  const planned = SEQUENCE_CASES[caseIndex];
  if (record.id !== planned.id) throw new Error(`Sequence order mismatch at ${caseIndex}: ${record.id}`);
  return record.states.flatMap((state, stateIndex) =>
    SHEET_MONTHS.flatMap(month => state[month].categories.map(cell => ({
      id: sequenceToneID(record.id, stateIndex, month, cell.category),
      budgetType: planned.budgetType ?? 'envelope',
      isIncome: cell.isIncome,
      flag: true,
      hideFraction: false,
      numberFormat: 'comma-dot',
      balance: cell.displayed,
      budgeted: cell.budget,
      goal: cell.goal,
      longGoal: cell.longGoal,
    }))),
  );
});

const toneInputs = [...TONE_CASES, ...sequenceToneCases];
const tones = runRunner({
  template: 'tone-runner.template',
  packageRelative: 'packages/desktop-client',
  runnerName: 'budget-goal-status-tones.test.tsx',
  plan: { states: STATES, cases: toneInputs },
});
assertPinnedOracle(checkout, 'after generating');
const oracleSeconds = ((Date.now() - started) / 1000).toFixed(1);

if (!Array.isArray(tones) || tones.length !== toneInputs.length) {
  throw new Error(`Tone runner returned ${tones?.length} cases; the plan has ${toneInputs.length}`);
}
const toneByID = new Map();
tones.forEach((tone, index) => {
  if (tone.id !== toneInputs[index].id) throw new Error(`Tone order mismatch at ${index}: ${tone.id}`);
  toneByID.set(tone.id, tone);
});

const toneRecords = TONE_CASES.map(input => ({ ...input, passed: toneByID.get(input.id).passed, state: toneByID.get(input.id).state }));
const sequenceRecords = sequences.map((record, caseIndex) => {
  const planned = SEQUENCE_CASES[caseIndex];
  const states = record.states.map((state, stateIndex) => Object.fromEntries(SHEET_MONTHS.map(month => [month, {
    available: state[month].available,
    categories: state[month].categories.map(cell => ({
      ...cell,
      state: toneByID.get(sequenceToneID(record.id, stateIndex, month, cell.category)).state,
    })),
  }])));
  return {
    id: record.id,
    description: planned.description,
    budgetType: planned.budgetType ?? 'envelope',
    world: record.world,
    steps: planned.steps.map((step, index) => ({ ...step, ...record.steps[index] })),
    states,
    rowsAfter: record.rowsAfter,
  };
});

// The author's intent per case. A miss means the scenario does not reach the state it describes,
// so no fixture is written.
const misses = [];
for (const [index, planned] of SEQUENCE_CASES.entries()) {
  for (const [stateIndex, month, category, state] of planned.expect) {
    const cell = sequenceRecords[index].states[stateIndex]?.[month]?.categories.find(entry => entry.category === category);
    if (cell?.state !== state) misses.push(`${planned.id} state ${stateIndex} ${month} ${category}: ${cell?.state} (${JSON.stringify(cell)}), expected ${state}`);
  }
  for (const step of sequenceRecords[index].steps) {
    if (step.error) misses.push(`${planned.id}: ${step.method} threw ${step.error}`);
  }
}
if (misses.length > 0) {
  for (const miss of misses) console.error(`budget goal status expectation: ${miss}`);
  throw new Error(`${misses.length} expectation(s) missed; no fixture written`);
}

const contractText = [
  '{',
  `  "schemaVersion": ${SCHEMA_VERSION},`,
  `  "oracle": ${JSON.stringify({ tag: oraclePin.tag, commit: oraclePin.commit, packageVersion: oraclePin.packageVersion })},`,
  `  "syntheticData": ${JSON.stringify({ only: true, today: TODAY, currentMonth: CURRENT_MONTH, sheetMonths: SHEET_MONTHS })},`,
  `  "states": ${JSON.stringify(STATES)},`,
  '  "toneCases": [',
  toneRecords.map(record => `    ${JSON.stringify(record)}`).join(',\n'),
  '  ],',
  '  "sequenceCases": [',
  sequenceRecords.map(record => `    ${JSON.stringify(record)}`).join(',\n'),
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
    command: `${ORACLE_ROOT_VARIABLE}=<pinned-actual> node scripts/budget-goal-status-parity/generate.mjs`,
    sha256: sha256(readFileSync(scriptPath)),
  },
  helpers: helperPaths.map(path => ({ path, sha256: sha256(readFileSync(join(repositoryRoot, path))) })),
  seed: null,
  timeZone: TIME_ZONE,
  amountUnits: 'integer minor units',
  execution: "Tone cases: Actual's BalanceWithCarryover rendered under vitest with mocked sheet values, the feature flag and number format in the synced prefs, makeBalanceAmountStyle recorded through a wrapper around the original. Sequence cases: Actual handlers (budget/overwrite-goal-template, budget/apply-goal-template, budget/budget-amount) on an offline in-memory SQLite database with a loaded spreadsheet and the clock frozen; every recorded state is colored by the same tone runner with the flag on.",
  scope: 'synthetic local behavior only; no server round trip',
  sourceFiles: Object.keys(expectedSourceHashes).map(path => ({ path, sha256: sha256(readFileSync(join(checkout, path))) })),
  fixtures: [{
    path: logicalPath(contractName),
    sha256: sha256(contractData),
    toneCaseIDs: toneRecords.map(record => record.id),
    sequenceCaseIDs: sequenceRecords.map(record => record.id),
  }],
  oracleOnly: [],
  privacy: { syntheticOnly: true, containsServerCredentials: false, containsPersonalFinancialData: false },
}, null, 2) + '\n';
writeFileSync(join(outputRoot, manifestName), manifestText);

if (checking) {
  const drift = compareWithCommitted(fixtureDirectory, outputRoot, [contractName, manifestName]);
  rmSync(outputRoot, { recursive: true, force: true });
  if (drift.length > 0) {
    for (const difference of drift) console.error(`budget goal status parity drift: ${difference}`);
    process.exit(1);
  }
  console.log(`Budget goal status fixtures match a fresh generation (${toneRecords.length} tone, ${sequenceRecords.length} sequence cases).`);
} else {
  console.log(`Generated budget goal status fixture (${oraclePin.tag}, ${toneRecords.length} tone and ${sequenceRecords.length} sequence cases, oracle ${oracleSeconds}s).`);
}
