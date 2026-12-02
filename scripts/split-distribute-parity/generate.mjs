#!/usr/bin/env node

// Generates the split Distribute fixture from Actual's own TransactionTable at the pinned release.
// Usage and flow: README.md.
import { spawn } from 'node:child_process';
import { createHash } from 'node:crypto';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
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
import { CASES, NAMED_CASES, SEED, TIME_ZONE } from './cases.mjs';

const scriptPath = fileURLToPath(import.meta.url);
const scriptDirectory = dirname(scriptPath);
const repositoryRoot = resolve(scriptDirectory, '..', '..');
const SCHEMA_VERSION = 1;
const contractName = 'split-distribute-contract.json';
const manifestName = 'split-distribute-manifest.json';
// A click still running this long after it started is recorded as never returning. One case
// otherwise takes well under a second; vitest's start-up is not counted.
const STALLED_CLICK_SECONDS = 30;
const STARTUP_SECONDS = 600;
const helperPaths = [
  'scripts/split-distribute-parity/cases.mjs',
  'scripts/split-distribute-parity/runner.template',
  'scripts/parity/lib/oracle-pin.mjs',
  'scripts/parity/lib/fixture-diff.mjs',
  'scripts/parity/lib/oracle-scratch.mjs',
];
// Pinned in the generator: a different Actual source fails before anything is written.
const expectedSourceHashes = {
  'packages/desktop-client/src/components/transactions/TransactionsTable.tsx':
    '4e0840e1731a64f29eab3ff640502953e217575b980107e7dcfb3f0942f9d9f7',
  'packages/desktop-client/src/components/transactions/TransactionsTable.test.tsx':
    'b6249a85b4e27605b4751fa280d588d3ec028327d8b8350a04f02a6d0aa7d2df',
  'packages/loot-core/src/shared/transactions.ts':
    '99563d32b2fcefa4a33e512fbdb4c3d9c5ba804e9fc9acd50054f2b58addd5c9',
};

if (!hasOracleRoot()) {
  console.error(`Oracle required: set ${ORACLE_ROOT_VARIABLE} to a clean checkout of Actual ${oraclePin.tag}.`);
  process.exit(2);
}
const checking = process.argv.includes('--check');
const checkout = pinnedOracleRoot();
const fixtureDirectory = pinnedFixtureDirectory('SplitDistribute');
const outputRoot = checking
  ? mkdtempSync(join(tmpdir(), 'actualist-split-distribute-check-'))
  : resolve(argument('--output') ?? fixtureDirectory);

function argument(name) {
  const index = process.argv.indexOf(name);
  return index === -1 ? null : process.argv[index + 1];
}

function sha256(data) {
  return createHash('sha256').update(data).digest('hex');
}

const version = JSON.parse(readFileSync(join(checkout, 'packages/desktop-client/package.json'), 'utf8')).version;
if (version !== oraclePin.packageVersion) throw new Error(`Expected desktop-client ${oraclePin.packageVersion}, found ${version}`);
for (const [path, expectedHash] of Object.entries(expectedSourceHashes)) {
  const sourcePath = join(checkout, path);
  if (!existsSync(sourcePath)) throw new Error(`Pinned source is missing: ${path}`);
  const actualHash = sha256(readFileSync(sourcePath));
  if (actualHash !== expectedHash) throw new Error(`Pinned source hash mismatch for ${path}: ${actualHash}`);
}
const yarnPath = join(checkout, '.yarn/releases/yarn-4.17.1.cjs');
if (!existsSync(yarnPath)) throw new Error('Install the pinned Actual checkout with Yarn 4.17.1 before generating');

const readJSONLines = path => (existsSync(path) ? readFileSync(path, 'utf8') : '')
  .split('\n')
  .filter(Boolean)
  .map(line => JSON.parse(line));
const readProgress = path => {
  try {
    return { ...JSON.parse(readFileSync(path, 'utf8')), since: statSync(path).mtimeMs };
  } catch {
    return null;
  }
};

// Runs the runner on `cases` in its own process group. Resolves with the recorded cases and, when
// a click never returned, the ID of that case; the whole group is killed then.
// The runner and its config live in a git-ignored folder of the desktop-client package, so
// parallel verifies never see them. The config is the package's own with `include` widened to that
// folder.
const desktopClient = join(checkout, 'packages/desktop-client');
const scratch = ignoredRunnerDirectory(checkout, 'packages/desktop-client');
const configPath = join(scratch.directory, 'vitest.config.mts');
writeFileSync(configPath, [
  `import base from ${JSON.stringify(join(desktopClient, 'vite.config.mts'))};`,
  'export default async env => {',
  '  const config = await base(env);',
  `  return { ...config, test: { ...config.test, include: [${JSON.stringify(`${scratch.packageRelative}/*.test.tsx`)}] } };`,
  '};',
  '',
].join('\n'));
let runCount = 0;

function runCases(cases) {
  const workDirectory = mkdtempSync(join(tmpdir(), 'actualist-split-distribute-run-'));
  const planPath = join(workDirectory, 'plan.json');
  const outputPath = join(workDirectory, 'records.jsonl');
  const progressPath = join(workDirectory, 'progress.json');
  const runnerRelative = join(scratch.packageRelative, `split-distribute-${runCount++}.test.tsx`);
  const runnerPath = join(desktopClient, runnerRelative);
  const runner = readFileSync(join(scriptDirectory, 'runner.template'), 'utf8')
    .replace('__PLAN_PATH__', JSON.stringify(planPath))
    .replace('__OUTPUT_PATH__', JSON.stringify(outputPath))
    .replace('__PROGRESS_PATH__', JSON.stringify(progressPath));
  writeFileSync(planPath, JSON.stringify({ cases }));
  writeFileSync(runnerPath, runner);
  const cleanupRun = () => {
    rmSync(runnerPath, { force: true });
    rmSync(workDirectory, { force: true, recursive: true });
  };

  return new Promise((resolvePromise, reject) => {
    const started = Date.now();
    let output = '';
    let stalledID = null;
    const child = spawn(
      process.execPath,
      [yarnPath, 'vitest', '--run', '--root', desktopClient, '--config', configPath, runnerRelative, '--reporter=dot'],
      { cwd: desktopClient, env: { ...process.env, TZ: TIME_ZONE }, detached: true, stdio: ['ignore', 'pipe', 'pipe'] },
    );
    child.stdout.on('data', chunk => { output = (output + chunk).slice(-20000); });
    child.stderr.on('data', chunk => { output = (output + chunk).slice(-20000); });
    const watchdog = setInterval(() => {
      const progress = readProgress(progressPath);
      const now = Date.now();
      if (progress?.phase === 'click' && now - progress.since > STALLED_CLICK_SECONDS * 1000) {
        stalledID = progress.id;
      } else if (!progress && now - started > STARTUP_SECONDS * 1000) {
        stalledID = '(start-up)';
      } else {
        return;
      }
      clearInterval(watchdog);
      try {
        process.kill(-child.pid, 'SIGKILL');
      } catch {
        // The group already ended.
      }
    }, 1000);
    child.on('error', error => {
      clearInterval(watchdog);
      cleanupRun();
      reject(error);
    });
    child.on('exit', status => {
      clearInterval(watchdog);
      const records = readJSONLines(outputPath);
      cleanupRun();
      if (stalledID === '(start-up)') {
        process.stderr.write(output);
        reject(new Error(`vitest did not reach the first case within ${STARTUP_SECONDS}s`));
      } else if (stalledID) {
        resolvePromise({ records, stalledID });
      } else if (status !== 0) {
        process.stderr.write(output);
        reject(new Error(`vitest failed with status ${status}`));
      } else {
        resolvePromise({ records, stalledID: null });
      }
    });
  });
}

assertPinnedOracle(checkout, 'before generating');
const started = Date.now();
const recordsByID = new Map();
const nonTerminating = new Set();
let remaining = CASES;
while (remaining.length > 0) {
  const { records, stalledID } = await runCases(remaining);
  for (const record of records) recordsByID.set(record.id, record);
  if (stalledID) {
    if (recordsByID.has(stalledID)) throw new Error(`${stalledID} was recorded and then stalled`);
    nonTerminating.add(stalledID);
  }
  const next = remaining.filter(item => !recordsByID.has(item.id) && !nonTerminating.has(item.id));
  if (!stalledID && next.length > 0) throw new Error(`The runner ended without recording ${next[0].id}`);
  remaining = next;
}
scratch.cleanup();
assertPinnedOracle(checkout, 'after generating');
const oracleSeconds = ((Date.now() - started) / 1000).toFixed(1);

const namedIDs = new Set(NAMED_CASES.map(item => item.id));
const records = CASES.map(item => {
  const base = {
    id: item.id,
    kind: namedIDs.has(item.id) ? 'named' : 'seeded',
    ...(item.description ? { description: item.description } : {}),
    parent: item.parent,
    children: item.children,
  };
  if (nonTerminating.has(item.id)) return { ...base, outcome: 'nonTerminating', saves: null, amounts: null };
  const record = recordsByID.get(item.id);
  return { ...base, outcome: 'distributed', saves: record.saves, amounts: record.amounts };
});

const contractText = [
  '{',
  `  "schemaVersion": ${SCHEMA_VERSION},`,
  `  "oracle": ${JSON.stringify({ tag: oraclePin.tag, commit: oraclePin.commit, packageVersion: oraclePin.packageVersion })},`,
  `  "syntheticData": ${JSON.stringify({ only: true, seed: SEED, stalledClickSeconds: STALLED_CLICK_SECONDS })},`,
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
    command: `${ORACLE_ROOT_VARIABLE}=<pinned-actual> node scripts/split-distribute-parity/generate.mjs`,
    sha256: sha256(readFileSync(scriptPath)),
  },
  helpers: helperPaths.map(path => ({ path, sha256: sha256(readFileSync(join(repositoryRoot, path))) })),
  seed: SEED,
  timeZone: TIME_ZONE,
  amountUnits: 'integer minor units, signed as stored',
  execution: `Actual's TransactionTable rendered under vitest with one split transaction per case (its error from recalculateSplit); the Distribute button pressed and every saved transaction recorded. A click that had not returned after ${STALLED_CLICK_SECONDS}s is recorded as nonTerminating and its process group killed.`,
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
    for (const difference of drift) console.error(`split distribute parity drift: ${difference}`);
    process.exit(1);
  }
  console.log(`Split distribute fixtures match a fresh generation (${records.length} cases, ${nonTerminating.size} never return).`);
} else {
  console.log(`Generated split distribute fixture (${oraclePin.tag}, ${records.length} cases, ${nonTerminating.size} never return, oracle ${oracleSeconds}s).`);
}
