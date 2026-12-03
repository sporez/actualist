#!/usr/bin/env node

// Generates the rule editor fixture from Actual's own rule editor component, shared rule functions and
// rule handlers at the pinned release. Usage and flow: README.md.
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
import {
  CASES, DATE, DESERIALIZE_FIELDS, FIELD_ERROR_TYPES, LABEL_ACTIONS, LABEL_FIELDS, LABEL_OPS, MAKE_VALUE_ITEMS, ORACLE_ONLY,
  PARSE_ITEMS, RANGE_VECTORS, SHARED_CASES, SHARED_FIELDS, SHARED_OPS, SORT_NUMBERS, TIME_ZONE,
} from './cases.mjs';

const scriptPath = fileURLToPath(import.meta.url);
const scriptDirectory = dirname(scriptPath);
const repositoryRoot = resolve(scriptDirectory, '..', '..');
const SCHEMA_VERSION = 1;
const contractName = 'rule-editor-contract.json';
const manifestName = 'rule-editor-manifest.json';
const helperPaths = [
  'scripts/rule-editor-parity/cases.mjs',
  'scripts/rule-editor-parity/server.template',
  'scripts/rule-editor-parity/client.template',
  'scripts/parity/lib/oracle-pin.mjs',
  'scripts/parity/lib/fixture-diff.mjs',
  'scripts/parity/lib/oracle-scratch.mjs',
];
// Pinned in the generator: a different Actual source fails before anything is written.
const expectedSourceHashes = {
  'packages/desktop-client/src/components/rules/RuleEditor.tsx':
    '24eec7ec488525b11782e4200f086356779f397b0a9d85fd9af864e378c9fe55',
  'packages/desktop-client/src/components/util/betweenRange.ts':
    'ef388ff0039a1a461e067fddd645e90c06755ccbb390843eff022070ce14b5ce',
  'packages/desktop-client/src/util/rule.ts':
    '2f2c81d211189ea7b1d5cad421294ec3a67958dcaa666070d62d6fdd78ed1faa',
  'packages/desktop-client/src/components/util/GenericInput.tsx':
    '0eeb3d5342f92355a9b27edba45fbf20448785f554e30549ded830fe251d4cd4',
  'packages/desktop-client/src/mocks.tsx':
    '82d2bb21897a0d802268f4f9e717291e80389ede78afbe4eed8f264d1887baf6',
  'packages/desktop-client/src/mocks/connection.ts':
    'c3389c6f099f5ca508a5c036b75ec6fe285a571ccc44af13456e0cd6827188ef',
  'packages/component-library/src/select.tsx':
    'e02f34702b9141ae4b4ee186b0a0e7e80966c882fdbd4fb20719f1fd4df0bb71',
  'packages/component-library/src/Menu.tsx':
    '8b302156fb968f84de93a445b08aae37bb0683fea78475bb8ea9078869199944',
  'packages/loot-core/src/shared/rules.ts':
    '234a3d19fee7406c82039dff5d2c27f70771e99fd25a6f5dae83d9d903798465',
  'packages/loot-core/src/server/rules/app.ts':
    '905808b5cbfa4e438a41ef23aeaeda5682f7c7bcec67c845d45e0931da0ec5f6',
  'packages/loot-core/src/server/rules/rule.ts':
    '83aed782d93ce41dd406373668b182da05f4896750a0a12341aa8dcc647f44c7',
  'packages/loot-core/src/server/rules/condition.ts':
    '38c65d0b69b189bd6ee11fd605ec9515041d9624d7d1da768db634a0ee2330b9',
  'packages/loot-core/src/server/rules/action.ts':
    '90c24d57f00d9360cc24b058c33403a7c328f6d8b4f15c22189f82dca197b253',
  'packages/loot-core/src/server/transactions/transaction-rules.ts':
    'af11f6f36e17911a1549dbfa7fc16aad81490439be9fb1384182c23bf73d5515',
};

if (!hasOracleRoot()) {
  console.error(`Oracle required: set ${ORACLE_ROOT_VARIABLE} to a clean checkout of Actual ${oraclePin.tag}.`);
  process.exit(2);
}
const checking = process.argv.includes('--check');
const checkout = pinnedOracleRoot();
const fixtureDirectory = pinnedFixtureDirectory('RuleEditor');
const outputRoot = checking
  ? mkdtempSync(join(tmpdir(), 'actualist-rule-editor-check-'))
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

// One runner file in the oracle, run once, removed whatever happens. It sits in a git-ignored folder of
// its package, so parallel verifies never see it; a config that is the package's own with `include`
// widened to that folder runs it. Plan, output and data stay outside the tracked tree.
function runRunner({ template, packageRelative, runnerName, plan }) {
  const packageRoot = join(checkout, packageRelative);
  const scratch = ignoredRunnerDirectory(checkout, packageRelative);
  const runnerRelative = join(scratch.packageRelative, runnerName);
  const configPath = join(scratch.directory, 'vitest.config.mts');
  const workDirectory = mkdtempSync(join(tmpdir(), 'actualist-rule-editor-run-'));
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
  runnerName: `rule-editor-${mode}.test.ts`,
  plan: { mode, cases },
});

// The stored form of each case: the text the budget file holds.
const storedOf = item => ({
  stage: item.rule.stage,
  conditionsOp: item.rule.conditionsOp,
  conditions: JSON.stringify(item.rule.conditions),
  actions: JSON.stringify(item.rule.actions),
});

assertPinnedOracle(checkout, 'before generating');
const started = Date.now();
const loaded = server('load', CASES.map(item => ({ id: item.id, ...storedOf(item) })));
const loadable = CASES.map((item, index) => ({ item, load: loaded[index] })).filter(entry => entry.load.loadable);
const client = runRunner({
  template: 'client.template',
  packageRelative: 'packages/desktop-client',
  runnerName: 'rule-editor-client.test.tsx',
  plan: {
    cases: loadable.map(({ item, load }) => ({ id: item.id, rule: load.rule, steps: item.steps, choices: item.choices ?? null })),
    labelFields: LABEL_FIELDS,
    labelOps: LABEL_OPS,
    labelActions: LABEL_ACTIONS,
    sharedFields: SHARED_FIELDS,
    sharedOps: SHARED_OPS,
    parseItems: PARSE_ITEMS,
    makeValueItems: MAKE_VALUE_ITEMS,
    fieldErrorTypes: FIELD_ERROR_TYPES,
    sortNumbers: SORT_NUMBERS,
    deserializeFields: DESERIALIZE_FIELDS,
    rangeVectors: RANGE_VECTORS,
  },
});
const finished = server('finish', client.cases.map(entry => ({ id: entry.id, saves: entry.saves.map(save => save.rule) })));
assertPinnedOracle(checkout, 'after generating');
const oracleSeconds = ((Date.now() - started) / 1000).toFixed(1);

if (client.cases.length !== loadable.length) throw new Error(`client run returned ${client.cases.length} cases; the plan has ${loadable.length}`);
client.cases.forEach((record, index) => {
  if (record.id !== loadable[index].item.id) throw new Error(`client order mismatch at ${index}: ${record.id}`);
  if (finished[index].id !== record.id) throw new Error(`finish order mismatch at ${index}: ${finished[index].id}`);
});
if (client.shared.unknownCalls.length > 0) {
  // A connection call nothing answered would change what the editor shows; list it rather than hide it.
  console.warn(`unanswered connection calls: ${client.shared.unknownCalls.join(', ')}`);
}

const keyed = Object.fromEntries(client.cases.map((record, index) => [record.id, { record, finish: finished[index] }]));
const records = CASES.map((item, index) => {
  const load = loaded[index];
  const stored = storedOf(item);
  const input = { stage: stored.stage, conditionsOp: stored.conditionsOp, conditions: stored.conditions, actions: stored.actions };
  const base = { id: item.id, family: item.family, description: item.description, input, steps: item.steps, choices: item.choices ?? null };
  if (!load.loadable) {
    return {
      ...base,
      expected: { editable: false },
      detail: { thrown: load.thrown },
    };
  }
  const { record, finish } = keyed[item.id];
  if (record.crashed) {
    return { ...base, expected: { editable: false }, detail: { crashed: record.crashed, opened: load.rule } };
  }
  return {
    ...base,
    expected: {
      editable: true,
      states: record.states,
      unavailable: record.unavailable,
      saves: record.saves.map((save, position) => {
        const outcome = finish.saves[position];
        const blocked = outcome.error !== null || outcome.rejected !== null;
        return { step: save.step, blocked, stored: blocked ? null : outcome.stored };
      }),
    },
    detail: {
      opened: load.rule,
      sent: record.saves.map(save => save.rule),
      validation: finish.saves.map(outcome => ({ error: outcome.error, rejected: outcome.rejected, messages: outcome.messages })),
    },
  };
});

// The direct-call cases.
const shared = client.shared;
const sharedExpected = {
  'shared-type-table': Object.fromEntries(shared.typeTable.map(entry => [entry.field, { type: entry.type, validOps: entry.validOps, isValid: entry.isValid }])),
  'shared-parse-unparse': shared.parse,
  'shared-make-value': shared.makeValue,
  'shared-field-errors': shared.fieldErrors,
  'shared-sort-numbers': shared.sortNumbers,
  'shared-deserialize-field': shared.deserializeField,
  'shared-ranges': shared.ranges,
  'labels-fields': { fields: Object.fromEntries(shared.labels.fields.map(entry => [entry.field, entry.label])) },
  'labels-ops': {
    ops: Object.fromEntries(shared.labels.ops.map(entry => [entry.op, entry.label])),
    dateOps: Object.fromEntries(shared.labels.ops.map(entry => [entry.op, entry.dateLabel])),
  },
  'labels-actions': { actions: Object.fromEntries(shared.labels.actions.map(entry => [entry.op, entry.label])) },
};
for (const entry of SHARED_CASES) {
  if (!(entry.id in sharedExpected)) throw new Error(`no shared record for ${entry.id}`);
  records.push({ id: entry.id, family: 'shared', description: entry.description, input: null, steps: [], choices: null, expected: sharedExpected[entry.id], detail: null });
}

const contractText = [
  '{',
  `  "schemaVersion": ${SCHEMA_VERSION},`,
  `  "oracle": ${JSON.stringify({ tag: oraclePin.tag, commit: oraclePin.commit, packageVersion: oraclePin.packageVersion })},`,
  `  "syntheticData": ${JSON.stringify({ only: true, date: DATE })},`,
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
    command: `${ORACLE_ROOT_VARIABLE}=<pinned-actual> node scripts/rule-editor-parity/generate.mjs`,
    sha256: sha256(readFileSync(scriptPath)),
  },
  helpers: helperPaths.map(path => ({ path, sha256: sha256(readFileSync(join(repositoryRoot, path))) })),
  seed: null,
  timeZone: TIME_ZONE,
  execution: "Three vitest runs. Load (loot-core): each stored rule through upstream's ruleModel.toJS, the Rule constructor (makeRule without its payee-mapping id migration) and Rule.serialize, as budget load and rules-get do; a rule whose constructor throws a RuleError is not loaded. Client (desktop-client): Actual's real RuleEditor component rendered with that rule and driven through its own field, operator, stage, any/all selects and Save button; only the connection is mocked, and the rule the editor sends is recorded. Finish (loot-core): each saved rule through the rule-validate handler and upstream's serializeConditionsOrActions. The shared functions and label tables are called directly in the client run.",
  scope: 'synthetic rules only; the editor is not driven through its value inputs, the any/all and stage buttons and the field, operator and action selects are',
  normalization: [
    'select labels are mapped back to keys through the editor\'s own mapField, friendlyOp and getAllocationMethods',
    'the saved rule is the serialization upstream writes to the budget file: internal field names (description, acct, imported_description), no editor-only keys',
    'a save is blocked when the rule-validate handler returns an error or the rule model rejects it',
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
    for (const difference of drift) console.error(`rule editor parity drift: ${difference}`);
    process.exit(1);
  }
  console.log(`Rule editor fixtures match a fresh generation (${records.length} cases).`);
} else {
  console.log(`Generated rule editor fixture (${oraclePin.tag}, ${records.length} cases, oracle ${oracleSeconds}s).`);
}
