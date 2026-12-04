#!/usr/bin/env node

// Generates the sync timestamp fixture from Actual's own Timestamp class (packages/crdt) and sync
// server message store at the pinned release. Usage and flow: README.md.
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
  allCaseIDs, CLIENT_IDS, CLOCKS, MAX_DRIFT, NON_STRING_PARSE, NOW, ORACLE_ONLY_REASONS, ORDER, PARSE,
  SERVERS, SINCE, TIME_ZONE,
} from './cases.mjs';

const scriptPath = fileURLToPath(import.meta.url);
const scriptDirectory = dirname(scriptPath);
const repositoryRoot = resolve(scriptDirectory, '..', '..');
const SCHEMA_VERSION = 1;
const contractName = 'sync-timestamp-contract.json';
const manifestName = 'sync-timestamp-manifest.json';
const helperPaths = [
  'scripts/sync-timestamp-parity/cases.mjs',
  'scripts/sync-timestamp-parity/crdt-runner.template',
  'scripts/sync-timestamp-parity/server-runner.template',
  'scripts/parity/lib/oracle-pin.mjs',
  'scripts/parity/lib/fixture-diff.mjs',
  'scripts/parity/lib/oracle-scratch.mjs',
];
// Pinned in the generator: a different Actual source fails before anything is written.
const expectedSourceHashes = {
  'packages/crdt/src/crdt/timestamp.ts':
    '90d6c01ffeba8d25d5720cb3b1805f2c04e8a5535b9ba209416d44120fc885be',
  'packages/sync-server/src/sync-simple.js':
    '55312bef2090039012392c4cc4c8f65ff26a9d8d9487c6d7e459b9d584e63961',
  'packages/loot-core/src/server/sync/index.ts':
    '7aa475bf1c70cb01cd9e6c08ad3509071dc921988690ae85e8a712e45387b702',
};

if (!hasOracleRoot()) {
  console.error(`Oracle required: set ${ORACLE_ROOT_VARIABLE} to a clean checkout of Actual ${oraclePin.tag}.`);
  process.exit(2);
}
const checking = process.argv.includes('--check');
const checkout = pinnedOracleRoot();
const fixtureDirectory = pinnedFixtureDirectory('SyncTimestamp');
const outputRoot = checking
  ? mkdtempSync(join(tmpdir(), 'actualist-sync-timestamp-check-'))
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

const workDirectory = mkdtempSync(join(tmpdir(), 'actualist-sync-timestamp-run-'));

// Runs one runner from a git-ignored folder of `packageRelative` under a vitest config whose
// `include` is that folder, and returns the JSON it wrote.
function runRunner({ packageRelative, template, extension, baseConfig, replacements, plan }) {
  const packageRoot = join(checkout, packageRelative);
  const scratch = ignoredRunnerDirectory(checkout, packageRelative);
  try {
    const planPath = join(workDirectory, `${template}.plan.json`);
    const outputPath = join(workDirectory, `${template}.output.json`);
    const runnerRelative = join(scratch.packageRelative, `sync-timestamp.test.${extension}`);
    const configPath = join(scratch.directory, 'vitest.config.mts');
    const dataDirectory = join(scratch.directory, 'data');
    writeFileSync(planPath, JSON.stringify(plan));
    mkdirSync(dataDirectory, { recursive: true });
    let runner = readFileSync(join(scriptDirectory, template), 'utf8')
      .replace('__PLAN_PATH__', JSON.stringify(planPath))
      .replace('__OUTPUT_PATH__', JSON.stringify(outputPath));
    for (const [token, value] of Object.entries(replacements(packageRoot))) {
      runner = runner.replace(token, JSON.stringify(value));
    }
    writeFileSync(join(packageRoot, runnerRelative), runner);
    const include = JSON.stringify(`${scratch.packageRelative}/*.test.${extension}`);
    writeFileSync(configPath, baseConfig({ packageRoot, include }));
    const result = spawnSync(
      process.execPath,
      [yarnPath, 'vitest', '--run', '--root', packageRoot, '--config', configPath, runnerRelative],
      {
        cwd: packageRoot,
        encoding: 'utf8',
        env: {
          ...process.env,
          TZ: TIME_ZONE,
          NODE_ENV: 'test',
          ACTUAL_DATA_DIR: dataDirectory,
          ACTUAL_USER_FILES: dataDirectory,
        },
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
let crdt;
let servers;
try {
  crdt = runRunner({
    packageRelative: 'packages/crdt',
    template: 'crdt-runner.template',
    extension: 'ts',
    // The package's own config, with `include` widened to the scratch folder.
    baseConfig: ({ packageRoot, include }) => [
      `import base from ${JSON.stringify(join(packageRoot, 'vitest.config.mts'))};`,
      `export default { ...base, test: { ...base.test, include: [${include}] } };`,
      '',
    ].join('\n'),
    replacements: packageRoot => ({ __TIMESTAMP_MODULE__: join(packageRoot, 'src/crdt/timestamp') }),
    plan: {
      parse: PARSE,
      nonString: NON_STRING_PARSE,
      order: ORDER,
      since: SINCE,
      clientIDs: CLIENT_IDS,
      clocks: CLOCKS,
    },
  });
  servers = runRunner({
    packageRelative: 'packages/sync-server',
    template: 'server-runner.template',
    extension: 'js',
    // The package's own config runs a global setup that migrates an account database; the message
    // store never opens it.
    baseConfig: ({ include }) => `export default { test: { globals: true, coverage: { enabled: false }, fileParallelism: false, include: [${include}] } };\n`,
    replacements: packageRoot => ({ __SYNC_SIMPLE_MODULE__: join(packageRoot, 'src/sync-simple') }),
    plan: { servers: SERVERS },
  });
} finally {
  rmSync(workDirectory, { force: true, recursive: true });
}
assertPinnedOracle(checkout, 'after generating');
const oracleSeconds = ((Date.now() - started) / 1000).toFixed(1);

const caseIDs = allCaseIDs();
if (new Set(caseIDs).size !== caseIDs.length) throw new Error('case ids are not unique');
const checkLength = (name, got, want) => {
  if (got !== want) throw new Error(`${name}: the oracle returned ${got} records for ${want} planned`);
};
checkLength('parse', crdt.parse.length, PARSE.length);
checkLength('nonString', crdt.nonString.length, NON_STRING_PARSE.length);
checkLength('order', crdt.order.length, ORDER.length);
checkLength('since', crdt.since.length, SINCE.length);
checkLength('clientIDs', crdt.clientIDs.length, CLIENT_IDS.length);
checkLength('clocks', crdt.clocks.length, CLOCKS.length);
checkLength('servers', servers.servers.length, SERVERS.length);

const lines = records => records.map(record => `    ${JSON.stringify(record)}`).join(',\n');
const contractText = [
  '{',
  `  "schemaVersion": ${SCHEMA_VERSION},`,
  `  "oracle": ${JSON.stringify({ tag: oraclePin.tag, commit: oraclePin.commit, packageVersion: oraclePin.packageVersion })},`,
  `  "syntheticData": ${JSON.stringify({ only: true })},`,
  `  "environment": ${JSON.stringify({ timeZone: TIME_ZONE, now: NOW, maxDriftMilliseconds: MAX_DRIFT })},`,
  `  "constants": ${JSON.stringify(crdt.constants)},`,
  '  "parse": [',
  lines(crdt.parse),
  '  ],',
  '  "nonString": [',
  lines(crdt.nonString),
  '  ],',
  '  "order": [',
  lines(crdt.order),
  '  ],',
  '  "since": [',
  lines(crdt.since),
  '  ],',
  '  "clientIDs": [',
  lines(crdt.clientIDs),
  '  ],',
  '  "clocks": [',
  lines(crdt.clocks),
  '  ],',
  '  "servers": [',
  lines(servers.servers),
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
    command: `${ORACLE_ROOT_VARIABLE}=<pinned-actual> node scripts/sync-timestamp-parity/generate.mjs`,
    sha256: sha256(readFileSync(scriptPath)),
  },
  helpers: helperPaths.map(path => ({ path, sha256: sha256(readFileSync(join(repositoryRoot, path))) })),
  seed: null,
  timeZone: TIME_ZONE,
  caseCount: caseIDs.length,
  execution: "Actual's Timestamp class (parse, toString, hash, send, recv, since, init, makeClientId) from packages/crdt under vitest with Date.now replaced per case and uuid's v4 replaced per client id case; then the sync server's own message store (sync-simple.js sync) on a fresh SQLite group database per case with Date.now replaced per step",
  scope: 'synthetic local behavior only; no network and no accounts database',
  sourceFiles: Object.keys(expectedSourceHashes).map(path => ({ path, sha256: sha256(readFileSync(join(checkout, path))) })),
  fixtures: [{
    path: logicalPath(contractName),
    sha256: sha256(contractData),
    caseCount: caseIDs.length,
    caseIDs,
  }],
  oracleOnly: [...ORACLE_ONLY_REASONS].map(([id, reason]) => ({ id, reason })),
  privacy: { syntheticOnly: true, containsServerCredentials: false, containsPersonalFinancialData: false },
}, null, 2) + '\n';
writeFileSync(join(outputRoot, manifestName), manifestText);

if (checking) {
  const drift = compareWithCommitted(fixtureDirectory, outputRoot, [contractName, manifestName]);
  rmSync(outputRoot, { recursive: true, force: true });
  if (drift.length > 0) {
    for (const difference of drift) console.error(`sync timestamp parity drift: ${difference}`);
    process.exit(1);
  }
  console.log(`Sync timestamp parity fixtures match a fresh generation (${caseIDs.length} cases).`);
} else {
  console.log(`Generated sync timestamp parity fixture (${oraclePin.tag}, ${caseIDs.length} cases, oracle ${oracleSeconds}s).`);
}
