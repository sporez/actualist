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
import {
  buildPlan,
  expectationFailures,
  FAMILIES,
  groupedQueryProjection,
  oracleOnlyEntries,
  ORACLE_ONLY_FIELDS,
  SEED,
  TIME_ZONE,
} from './cases.mjs';

const scriptPath = fileURLToPath(import.meta.url);
const scriptDirectory = dirname(scriptPath);
const repositoryRoot = resolve(scriptDirectory, '..', '..');
const helperPaths = [
  'scripts/transaction-query-parity/cases.mjs',
  'scripts/transaction-query-parity/oracle-runner.template',
  'scripts/transaction-query-parity/page-runner.template',
  'scripts/transaction-query-parity/rows-runner.template',
  'scripts/parity/lib/oracle-pin.mjs',
  'scripts/parity/lib/fixture-diff.mjs',
  'scripts/parity/lib/oracle-scratch.mjs',
];
const EXPECTED_TAG = oraclePin.tag;
const EXPECTED_COMMIT = oraclePin.commit;
const EXPECTED_VERSION = oraclePin.packageVersion;
const SCHEMA_VERSION = 1;
const contractName = 'transaction-query-contract.json';
const manifestName = 'transaction-query-manifest.json';
const groupedName = 'grouped-query-cases.json';
const expectedSourceHashes = {
  'packages/loot-core/src/server/filters/app.ts':
    '3d7eb3bb3e838016c7dfa4c977f2373475d530b14964c78e54602b350731f1cc',
  'packages/loot-core/src/server/rules/condition.ts':
    '38c65d0b69b189bd6ee11fd605ec9515041d9624d7d1da768db634a0ee2330b9',
  'packages/loot-core/src/server/transactions/transaction-rules.ts':
    'af11f6f36e17911a1549dbfa7fc16aad81490439be9fb1384182c23bf73d5515',
  'packages/loot-core/src/server/aql/schema/executors.ts':
    'f8869a70b722beec361f1309e7a92f9b982b480314ae63c3b97ae161be93d375',
  'packages/loot-core/src/server/aql/schema/index.ts':
    '2e460034ff87e0aa46cfe52a524e5bec27686e1e3dc028e9546af56ce58359cd',
  'packages/loot-core/src/server/db/mappings.ts':
    '6ec833744859b6e14f9a83a91cbfa99980bfe1b69750c567a146e7b2ff0573b9',
  'packages/loot-core/src/server/sync/serialization.ts':
    '0fef74e9f988e02a2d2098ba89f481f87d0717e53f20077399f2a90c62f339bf',
  'packages/loot-core/src/mocks/setup.ts':
    '1deb435399c7871a57baea5668474ad2e8290d0925f472a1b971a1832ec18b70',
  'packages/loot-core/vitest.config.ts':
    '6f2c9f05129e31e5177db80f835111ba59bccce02e4cf95e8254db771ec326a0',
  'packages/desktop-client/src/components/filters/FiltersMenu.tsx':
    '8b8ee198fc9d8a2286a24ef4396d01876ea9da8f8cb88007bf919b00aa619e89',
  'packages/desktop-client/src/components/filters/SavedFilterMenuButton.tsx':
    '4453bea5de864579101213d2c27df3567a52d1b0002c752641a538928390379e',
  'packages/desktop-client/src/queries/index.ts':
    '51c38694a72716e1f27b93540a7eb4d8843d96d082580a9835575bf3db94b6bc',
  'packages/desktop-client/src/components/accounts/Account.tsx':
    '706049305e62ef5bd75ff972f318eaa459aa1218960976cb8e15808a40d63345',
  'packages/desktop-client/src/components/filters/FiltersStack.tsx':
    'dd1fa1a7ac1c514d08b55cf24e16afc4c7e7c68fe05f09c799448375d4584032',
  'packages/desktop-client/src/components/filters/AppliedFilters.tsx':
    'aea81a68214e018db03abac563eadc748ac714e793ea26d1048abea58604ba87',
  'packages/desktop-client/src/components/filters/FilterExpression.tsx':
    '6abfa13253597b10e656e9d3caf22190fd415aa2d3921cd2ebf03c40677a7edc',
  'packages/desktop-client/src/components/filters/FilterMenu.tsx':
    'de40a3eb0644d5aaadf2be18145a68a4645cad1da3dcf275ce33ff9cd36d4198',
  'packages/desktop-client/src/components/rules/Value.tsx':
    '73c1c36fa04fc5961566b8ba605455782e99e09f274d32b84f7e84a27b320443',
  'packages/desktop-client/src/components/FeatureErrorFallback.tsx':
    '58cd604bbdc046be79b422bd95f72d295103dca0d4d9412020d70205083dea47',
  'packages/desktop-client/src/hooks/useTransactionFilters.ts':
    '880b8eb6ceab73a477f189602da6903d990e75ca81be4231c9ff5a544be77930',
  'packages/desktop-client/src/queries/pagedQuery.ts':
    '7dd2e549e29edc533be91c157f023c7607badc39ee446e0ddeaca3d1b0d3b516',
  'packages/desktop-client/src/queries/liveQuery.ts':
    '23814d43adf258f20efa55f859affbfa69c0208e1e869668f0fe6c1966a98fbf',
  'packages/desktop-client/src/mocks/connection.ts':
    'c3389c6f099f5ca508a5c036b75ec6fe285a571ccc44af13456e0cd6827188ef',
  'packages/loot-core/src/server/rules/rule-utils.ts':
    '03b2ca26d6273dea911323ffa22e25291c5c8f2c8b07596df7b90dce0c377c31',
  'packages/loot-core/src/server/aql/compiler.ts':
    '6448895f96f1d01bf861aad524d7828b6f751fe5f824b7d88ba2039860dcdfc3',
  'packages/loot-core/src/shared/rules.ts':
    '234a3d19fee7406c82039dff5d2c27f70771e99fd25a6f5dae83d9d903798465',
  'packages/loot-core/src/shared/tags.ts':
    '77d79149d90a0123ed1883eb14b827cf4bea8fd05435f2bba827d18b0d081c1e',
  'packages/loot-core/src/shared/unicodeLike.ts':
    '25d4af9ed87d235923f71a4eb03bbfc049e1aad1eee015f866ea7e607cbf298b',
  'packages/loot-core/src/shared/normalisation.ts':
    'a3eb2322f8cce7ecf06a4c87aae444cf34ad4838140a76afd014af84dc047dfb',
  'packages/loot-core/src/platform/server/sqlite/regexp.ts':
    '2db65df42885ef3ce2078aa0de216832b602498a833c570d8cbec1e4764f12e7',
  'packages/loot-core/src/server/schedules/app.ts':
    '5d34d3a2fd2bcfa74dc8fd21178a3975e7dcd6762b1bad77d087a16718d837fe',
  'packages/desktop-client/src/components/reports/graphs/showActivity.ts':
    '43c519f835baef6a0ec3e9cb9efcdf9cb01ca2a28f3e2d223f848e520a6b283d',
};

if (!hasOracleRoot()) {
  console.error(`Oracle required: set ${ORACLE_ROOT_VARIABLE} to a clean checkout of Actual ${EXPECTED_TAG}.`);
  process.exit(2);
}
const checking = process.argv.includes('--check');
const checkout = pinnedOracleRoot();
const fixtureDirectory = pinnedFixtureDirectory('TransactionQuery');
const groupedDirectory = pinnedFixtureDirectory('Splits');
const outputRoot = checking
  ? mkdtempSync(join(tmpdir(), 'actualist-transaction-query-check-'))
  : resolve(argument('--output') ?? fixtureDirectory);
const groupedOutputRoot = checking || argument('--output') ? outputRoot : groupedDirectory;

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

// One runner file in a git-ignored scratch folder of its package, run once and removed whatever
// happens, so parallel verifies never see it. The config is the package's own with `include` widened to
// that folder. In desktop-client the connection module is upstream's own mock for every importer,
// including the modules setupTests loads before a runner's vi.mock could apply.
function runRunner(packageRelative, template, runnerName, input) {
  const packageRoot = join(checkout, packageRelative);
  const scratch = ignoredRunnerDirectory(checkout, packageRelative);
  const runnerRelative = join(scratch.packageRelative, runnerName);
  const configPath = join(scratch.directory, 'vitest.config.mts');
  const dataDirectory = join(scratch.directory, 'data');
  const workDirectory = mkdtempSync(join(tmpdir(), 'actualist-transaction-query-run-'));
  const planPath = join(workDirectory, 'plan.json');
  const outputPath = join(workDirectory, 'output.json');
  const include = JSON.stringify([runnerRelative]);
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
      `  const alias = [{ find: /^@actual-app\\/core\\/platform\\/client\\/connection$/, replacement: ${JSON.stringify(join(packageRoot, 'src/mocks/connection.ts'))} }];`,
      '  const existing = Array.isArray(config.resolve?.alias) ? config.resolve.alias : Object.entries(config.resolve?.alias ?? {}).map(([find, replacement]) => ({ find, replacement }));',
      `  return { ...config, resolve: { ...config.resolve, alias: [...alias, ...existing] }, test: { ...config.test, include: ${include} } };`,
      '};',
      '',
    ];
  try {
    writeFileSync(planPath, JSON.stringify(input));
    mkdirSync(dataDirectory, { recursive: true });
    writeFileSync(join(packageRoot, runnerRelative), readFileSync(join(scriptDirectory, template), 'utf8')
      .replace('__PLAN_PATH__', JSON.stringify(planPath))
      .replace('__OUTPUT_PATH__', JSON.stringify(outputPath)));
    writeFileSync(configPath, config.join('\n'));
    run('node', [
      '../../.yarn/releases/yarn-4.17.1.cjs', 'vitest', '--run', '--root', packageRoot, '--config', configPath, runnerRelative,
    ], packageRoot, { ...process.env, ACTUAL_DATA_DIR: dataDirectory, TZ: TIME_ZONE });
    return JSON.parse(readFileSync(outputPath, 'utf8'));
  } finally {
    scratch.cleanup();
    rmSync(workDirectory, { force: true, recursive: true });
  }
}

const started = Date.now();
const output = runRunner('packages/loot-core', 'oracle-runner.template', 'transaction-query-oracle.test.ts', plan);
// The filters are then opened, picked and deleted on the real account page, and the page's own last
// query of each step is run over the same rows.
const pagePlan = output.records.filter(record => record.pageInput).map(record => {
  const { filters } = record.pageInput;
  if (record.kind === 'selection') {
    const planned = plan.cases.find(planCase => planCase.id === record.id);
    return { record, steps: planned.steps.map(step => (step.do === 'saved' ? { do: 'saved', filterID: record.filterIDs[step.filter] } : step)) };
  }
  const steps = filters.map(filter => ({ do: 'saved', filterID: filter.id }));
  return record.kind === 'uncategorized'
    ? { record, steps, path: '/accounts/uncategorized', accountID: record.accountID }
    : { record, steps };
});
const pages = runRunner('packages/desktop-client', 'page-runner.template', 'transaction-query-page.test.tsx', {
  cases: pagePlan.map(({ record, ...item }) => ({ id: record.id, input: record.pageInput, ...item })),
});
const listed = [];
pagePlan.forEach(({ record }, index) => {
  const { steps, accountFilter } = pages[index];
  const planned = steps.slice(1);
  const clean = ({ do: action, deletes: _deletes, ...state }) => ({ do: action, ...state });
  delete record.pageInput;
  if (record.kind === 'selection') {
    const deleted = steps.at(-1).deletes;
    record.steps = planned.map(clean);
    record.deletions = deleted.map(id => ({ id, messages: record.deletionMessages[id] }));
    delete record.deletionMessages;
    delete record.filterIDs;
  } else {
    const { do: _action, ...page } = clean(steps.at(-1));
    record.page = page;
  }
  for (const state of record.steps ?? [record.page]) {
    if (state.queried) listed.push({ state, world: record.world, accountFilter });
  }
});
const rows = runRunner('packages/loot-core', 'rows-runner.template', 'transaction-query-rows.test.ts', {
  worlds: output.worlds, queries: listed.map(({ state, world, accountFilter }) => ({ world, query: state.query, accountFilter })),
});
listed.forEach(({ state }, index) => Object.assign(state, rows[index]));
assertPinnedOracle(checkout, 'after generating');
const oracleSeconds = Math.round((Date.now() - started) / 1000);

const { worlds, records } = output;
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
  for (const failure of failures) console.error(`transaction query expectation: ${failure}`);
  const keptPath = join(tmpdir(), 'actualist-transaction-query-failed-contract.json');
  writeFileSync(keptPath, JSON.stringify(output, null, 1));
  console.error(`Synthetic records from the failed run kept at ${keptPath}; no fixture was written.`);
  process.exit(1);
}

// Manifest paths name the pinned fixture location, never the temporary --check directory.
const logicalPath = (directory, name) => relative(repositoryRoot, join(directory, name));
const caseIDs = records.map(record => record.id);
const oracleOnly = oracleOnlyEntries(plan);
const oraclePinRecord = { tag: EXPECTED_TAG, commit: EXPECTED_COMMIT, packageVersion: EXPECTED_VERSION };

const contractText = [
  '{',
  `  "schemaVersion": ${SCHEMA_VERSION},`,
  `  "oracle": ${JSON.stringify(oraclePinRecord)},`,
  `  "syntheticData": ${JSON.stringify({ only: true, timeZone: TIME_ZONE })},`,
  `  "worlds": {\n${Object.entries(worlds).map(([name, world]) => `    ${JSON.stringify(name)}: ${JSON.stringify(world)}`).join(',\n')}\n  },`,
  '  "cases": [',
  records.map(record => `    ${JSON.stringify(record)}`).join(',\n'),
  '  ]',
  '}',
].join('\n') + '\n';
const contractData = Buffer.from(contractText, 'utf8');
mkdirSync(outputRoot, { recursive: true });
writeFileSync(join(outputRoot, contractName), contractData);

// Splits/grouped-query-cases.json: the Actualist-facing projection of the
// split-modes family, consumed by TransactionSplitQueryTests.
const groupedCases = records
  .map((record, index) => ({ record, planCase: plan.cases[index] }))
  .filter(({ planCase }) => planCase.family === 'splitmodes')
  .map(({ record, planCase }) => groupedQueryProjection(record, planCase));
const groupedText = [
  '{',
  `  "schemaVersion": ${SCHEMA_VERSION},`,
  `  "oracle": ${JSON.stringify(oraclePinRecord)},`,
  '  "amountUnits": "integer minor units",',
  '  "notes": "Generated by scripts/transaction-query-parity/generate.mjs from real Actual queries over the synthetic rows of the splitmodes family; do not edit by hand.",',
  '  "cases": [',
  groupedCases.map(projected => `    ${JSON.stringify(projected)}`).join(',\n'),
  '  ]',
  '}',
].join('\n') + '\n';
const groupedData = Buffer.from(groupedText, 'utf8');
mkdirSync(groupedOutputRoot, { recursive: true });
writeFileSync(join(groupedOutputRoot, groupedName), groupedData);

const manifestText = JSON.stringify({
  schemaVersion: SCHEMA_VERSION,
  actual: oraclePinRecord,
  generator: {
    command: `${ORACLE_ROOT_VARIABLE}=<pinned-actual> node scripts/transaction-query-parity/generate.mjs`,
    sha256: sha256(readFileSync(scriptPath)),
  },
  helpers: helperPaths.map(path => ({ path, sha256: sha256(readFileSync(join(repositoryRoot, path))) })),
  seed: SEED,
  timeZone: TIME_ZONE,
  familyCounts: Object.fromEntries(FAMILIES.map(family => [family, records.filter(record => record.family === family).length])),
  caseCount: records.length,
  amountUnits: 'integer minor units; seeded dates are integer YYYYMMDD, conditions carry ISO day strings',
  execution: 'Actual filter handlers (filter-create, filter-update, make-filters-from-conditions) and aqlQuery over an offline in-memory SQLite budget seeded from the plan worlds, in a vitest run with TZ pinned. The opened cases mount the desktop client\'s real account page over upstream\'s connection mock, answered from what the loot-core run recorded, and run the page\'s own last list query in loot-core',
  scope: 'synthetic local data only; no server round trip',
  normalization: [
    'filter ids minted by uuid v4 are mocked with a counter reset per case and renamed uuid-<n> by first appearance within a case',
    'physical, grouped-root, displayed, context and unmatched id lists of the condition and family cases are sorted; the split-mode cases keep the executor order under an explicit desktop-client orderBy',
    'CRDT messages keep insertion order and drop the clock; table dumps are ordered by id',
    'amounts and dates are never normalized',
  ],
  sourceFiles: Object.entries(expectedSourceHashes).map(([path, expectedHash]) => ({
    path,
    sha256: expectedHash,
  })),
  fixtures: [
    {
      path: logicalPath(fixtureDirectory, contractName),
      sha256: sha256(contractData),
      caseCount: records.length,
      caseIDs,
    },
    {
      path: logicalPath(groupedDirectory, groupedName),
      sha256: sha256(groupedData),
      caseCount: groupedCases.length,
      caseIDs: groupedCases.map(projected => projected.id),
    },
  ],
  oracleOnly,
  oracleOnlyFields: ORACLE_ONLY_FIELDS,
  privacy: {
    syntheticOnly: true,
    containsServerCredentials: false,
    containsPersonalFinancialData: false,
  },
}, null, 2) + '\n';
writeFileSync(join(outputRoot, manifestName), manifestText);

if (checking) {
  const drift = compareWithCommitted(fixtureDirectory, outputRoot, [contractName, manifestName])
    .concat(compareWithCommitted(groupedDirectory, outputRoot, [groupedName]));
  rmSync(outputRoot, { recursive: true, force: true });
  if (drift.length > 0) {
    for (const difference of drift) console.error(`transaction query parity drift: ${difference}`);
    process.exit(1);
  }
  console.log(`Transaction query parity fixtures match a fresh generation (${records.length} cases).`);
} else {
  console.log(`Generated transaction query parity fixture (${oraclePin.tag}, ${records.length} cases, oracle ${oracleSeconds}s).`);
}
