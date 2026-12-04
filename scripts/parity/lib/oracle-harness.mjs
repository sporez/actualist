// Shared plumbing for generators that run Actual's real code under vitest inside the pinned oracle
// checkout and write one contract plus manifest: the pin and source-hash checks, one scratch runner
// run (scripts/parity/lib/oracle-scratch.mjs), the contract and manifest writer, the --check diff,
// and the matching verifier that needs no oracle. A domain keeps only its cases, its runner
// templates and the code that turns the recorded observations into case records.
import { spawnSync } from 'node:child_process';
import { createHash } from 'node:crypto';
import { existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { dirname, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { compareWithCommitted } from './fixture-diff.mjs';
import {
  assertPinnedOracle,
  hasOracleRoot,
  oraclePin,
  ORACLE_ROOT_VARIABLE,
  pinnedFixtureDirectory,
  pinnedOracleRoot,
  repositoryRoot,
} from './oracle-pin.mjs';
import { ignoredRunnerDirectory } from './oracle-scratch.mjs';

export const SCHEMA_VERSION = 1;
export const sha256 = data => createHash('sha256').update(data).digest('hex');
const sameJSON = (left, right) => JSON.stringify(left) === JSON.stringify(right);
const YARN = '.yarn/releases/yarn-4.17.1.cjs';

function runNode(args, cwd, environment) {
  const result = spawnSync('node', args, { cwd, encoding: 'utf8', env: environment, maxBuffer: 256 * 1024 * 1024 });
  if (result.status !== 0) {
    process.stderr.write((result.stdout ?? '').slice(-20000));
    process.stderr.write((result.stderr ?? '').slice(-20000));
    throw new Error(`node ${args.join(' ')} failed with status ${result.status}`);
  }
}

// Runs one runner template once under vitest in `packageRelative` of the checkout and returns the
// JSON it wrote. The template's __PLAN_PATH__ and __OUTPUT_PATH__ are replaced by files outside the
// checkout. `.test.ts` or `.test.tsx` in `runnerName` picks the include glob.
export function runRunner({ checkout, packageRelative, template, runnerName, plan, timeZone, dataDirectory = false }) {
  const packageRoot = join(checkout, packageRelative);
  const scratch = ignoredRunnerDirectory(checkout, packageRelative);
  const runnerRelative = join(scratch.packageRelative, runnerName);
  const configPath = join(scratch.directory, 'vitest.config.mts');
  const workDirectory = mkdtempSync(join(tmpdir(), 'actualist-oracle-run-'));
  const planPath = join(workDirectory, 'plan.json');
  const outputPath = join(workDirectory, 'records.json');
  const runner = readFileSync(template, 'utf8')
    .replace('__PLAN_PATH__', JSON.stringify(planPath))
    .replace('__OUTPUT_PATH__', JSON.stringify(outputPath));
  const include = `[${JSON.stringify(`${scratch.packageRelative}/*${runnerName.slice(runnerName.indexOf('.'))}`)}]`;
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
    const environment = { ...process.env, TZ: timeZone };
    if (dataDirectory) {
      environment.ACTUAL_DATA_DIR = join(scratch.directory, 'data');
      mkdirSync(environment.ACTUAL_DATA_DIR, { recursive: true });
    }
    runNode(
      [join(checkout, YARN), 'vitest', '--run', '--root', packageRoot, '--config', configPath, runnerRelative, '--reporter=dot'],
      packageRoot,
      environment,
    );
    return JSON.parse(readFileSync(outputPath, 'utf8'));
  } finally {
    scratch.cleanup();
    rmSync(workDirectory, { force: true, recursive: true });
  }
}

// An id Actual's test setup mints (id1, id2, ...) becomes uuid-N by first appearance in the value.
export function withNormalizedIDs(value) {
  const names = new Map();
  const walk = node => {
    if (typeof node === 'string') {
      if (/^id\d+$/.test(node)) {
        if (!names.has(node)) names.set(node, `uuid-${names.size + 1}`);
        return names.get(node);
      }
      if (/\bid\d+\b/.test(node)) throw new Error(`Minted id inside text: ${node}`);
      return node;
    }
    if (Array.isArray(node)) return node.map(walk);
    if (node !== null && typeof node === 'object') {
      return Object.fromEntries(Object.entries(node).map(([key, child]) => [key, walk(child)]));
    }
    return node;
  };
  return walk(value);
}

/**
 * Generates (or with --check, regenerates and diffs) one domain fixture.
 * `build({ checkout, runRunner })` runs the oracle and returns the case records; `contractTop` holds
 * extra top-level contract keys written before `cases`.
 */
export async function generateFixture(options) {
  const {
    scriptUrl, label, fixtureName, contractName, manifestName, helperPaths, expectedSourceHashes,
    timeZone, contractTop = {}, packages = ['loot-core'], execution, scope, normalization = [],
    oracleOnly = [], plannedIDs, build,
  } = options;
  const scriptPath = fileURLToPath(scriptUrl);
  const scriptDirectory = dirname(scriptPath);
  if (!hasOracleRoot()) {
    console.error(`Oracle required: set ${ORACLE_ROOT_VARIABLE} to a clean checkout of Actual ${oraclePin.tag}.`);
    process.exit(2);
  }
  const checking = process.argv.includes('--check');
  const checkout = pinnedOracleRoot();
  const fixtureDirectory = pinnedFixtureDirectory(fixtureName);
  const flag = process.argv.indexOf('--output');
  const outputRoot = checking
    ? mkdtempSync(join(tmpdir(), `actualist-${label}-check-`))
    : resolve(flag === -1 ? fixtureDirectory : process.argv[flag + 1]);

  for (const name of packages) {
    const version = JSON.parse(readFileSync(join(checkout, `packages/${name}/package.json`), 'utf8')).version;
    if (version !== oraclePin.packageVersion) throw new Error(`Expected ${name} ${oraclePin.packageVersion}, found ${version}`);
  }
  for (const [path, expectedHash] of Object.entries(expectedSourceHashes)) {
    const sourcePath = join(checkout, path);
    if (!existsSync(sourcePath)) throw new Error(`Pinned source is missing: ${path}`);
    const actualHash = sha256(readFileSync(sourcePath));
    if (actualHash !== expectedHash) throw new Error(`Pinned source hash mismatch for ${path}: ${actualHash}`);
  }
  if (!existsSync(join(checkout, YARN))) throw new Error('Install the pinned Actual checkout with Yarn 4.17.1 before generating');

  assertPinnedOracle(checkout, 'before generating');
  const started = Date.now();
  const built = await build({
    checkout,
    runRunner: spec => runRunner({ checkout, timeZone, ...spec, template: join(scriptDirectory, spec.template) }),
  });
  assertPinnedOracle(checkout, 'after generating');
  // build returns the case records, or { records, contractTop } when the top-level keys come from the run.
  const records = Array.isArray(built) ? built : built.records;
  const top = { ...contractTop, ...(Array.isArray(built) ? {} : built.contractTop) };
  const oracleSeconds = ((Date.now() - started) / 1000).toFixed(1);
  if (!sameJSON(records.map(record => record.id), plannedIDs)) {
    throw new Error('The records do not match the planned case ids in order');
  }

  const contractText = [
    '{',
    `  "schemaVersion": ${SCHEMA_VERSION},`,
    `  "oracle": ${JSON.stringify({ tag: oraclePin.tag, commit: oraclePin.commit, packageVersion: oraclePin.packageVersion })},`,
    `  "syntheticData": ${JSON.stringify({ only: true })},`,
    `  "environment": ${JSON.stringify({ timeZone })},`,
    ...Object.entries(top).map(([key, value]) => `  ${JSON.stringify(key)}: ${JSON.stringify(value)},`),
    '  "cases": [',
    records.map(record => `    ${JSON.stringify(record)}`).join(',\n'),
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
      command: `${ORACLE_ROOT_VARIABLE}=<pinned-actual> node ${relative(repositoryRoot, scriptPath)}`,
      sha256: sha256(readFileSync(scriptPath)),
    },
    helpers: helperPaths.map(path => ({ path, sha256: sha256(readFileSync(join(repositoryRoot, path))) })),
    seed: null,
    timeZone,
    caseCount: records.length,
    execution,
    scope,
    normalization,
    sourceFiles: Object.keys(expectedSourceHashes).map(path => ({ path, sha256: sha256(readFileSync(join(checkout, path))) })),
    fixtures: [{
      path: logicalPath(contractName),
      sha256: sha256(contractData),
      caseCount: records.length,
      caseIDs: records.map(record => record.id),
    }],
    oracleOnly,
    privacy: { syntheticOnly: true, containsServerCredentials: false, containsPersonalFinancialData: false },
  }, null, 2) + '\n';
  writeFileSync(join(outputRoot, manifestName), manifestText);

  if (checking) {
    const drift = compareWithCommitted(fixtureDirectory, outputRoot, [contractName, manifestName]);
    rmSync(outputRoot, { recursive: true, force: true });
    if (drift.length > 0) {
      for (const difference of drift) console.error(`${label} parity drift: ${difference}`);
      process.exit(1);
    }
    console.log(`${label} parity fixtures match a fresh generation (${records.length} cases).`);
  } else {
    console.log(`Generated ${label} parity fixture (${oraclePin.tag}, ${records.length} cases, oracle ${oracleSeconds}s).`);
  }
}

/**
 * Checks the committed fixture without an oracle: manifest pins, generator and helper hashes, case
 * identity against `cases`, and `checkRecord(record, planned, note)` for each case's shape.
 */
export function verifyFixture(options) {
  const {
    scriptUrl, label, fixtureName, contractName, manifestName, helperPaths, cases, timeZone,
    oracleOnlyIDs = [], checkRecord, checkContract = () => {},
  } = options;
  const scriptDirectory = dirname(fileURLToPath(scriptUrl));
  const fixtureDirectory = pinnedFixtureDirectory(fixtureName);
  const failures = [];
  const note = message => failures.push(message);
  const contractBytes = readFileSync(join(fixtureDirectory, contractName));
  const contract = JSON.parse(contractBytes.toString('utf8'));
  const manifest = JSON.parse(readFileSync(join(fixtureDirectory, manifestName), 'utf8'));
  const pin = { tag: oraclePin.tag, commit: oraclePin.commit, packageVersion: oraclePin.packageVersion };

  if (manifest.schemaVersion !== SCHEMA_VERSION) note(`manifest schemaVersion is ${manifest.schemaVersion}`);
  if (!sameJSON(manifest.actual, pin)) note('manifest actual pin does not match config/parity/oracle-pin.json');
  if (!sameJSON(contract.oracle, pin)) note('contract oracle pin does not match config/parity/oracle-pin.json');
  if (manifest.generator?.sha256 !== sha256(readFileSync(join(scriptDirectory, 'generate.mjs')))) {
    note('generate.mjs changed since the manifest was written');
  }
  for (const helper of manifest.helpers ?? []) {
    if (sha256(readFileSync(join(repositoryRoot, helper.path))) !== helper.sha256) {
      note(`helper ${helper.path} changed since the manifest was written`);
    }
  }
  if (!sameJSON(helperPaths, (manifest.helpers ?? []).map(helper => helper.path))) {
    note('manifest helper list does not match verify.mjs helper list');
  }
  if (manifest.seed !== null) note('manifest seed must be null for this deterministic harness');
  if (manifest.timeZone !== timeZone) note(`manifest timeZone is ${manifest.timeZone}`);
  if (manifest.caseCount !== cases.length) note(`manifest caseCount is ${manifest.caseCount}, cases.mjs has ${cases.length}`);
  if (!Array.isArray(manifest.sourceFiles) || manifest.sourceFiles.length === 0) note('manifest has no oracle source hashes');
  for (const source of manifest.sourceFiles ?? []) {
    if (!/^[0-9a-f]{64}$/.test(source.sha256)) note(`source hash for ${source.path} is malformed`);
  }
  const oracleOnly = (manifest.oracleOnly ?? []).map(entry => entry.id);
  if (!sameJSON(oracleOnly, oracleOnlyIDs)) note(`manifest oracleOnly is [${oracleOnly}], expected [${oracleOnlyIDs}]`);
  for (const entry of manifest.oracleOnly ?? []) {
    if (typeof entry.reason !== 'string' || entry.reason.trim() === '') note(`oracle-only ${entry.id} has no reason`);
  }
  if (manifest.privacy?.syntheticOnly !== true
      || manifest.privacy?.containsServerCredentials !== false
      || manifest.privacy?.containsPersonalFinancialData !== false) {
    note('manifest privacy block is not synthetic-only');
  }
  const fixture = manifest.fixtures?.[0];
  const expectedFixturePath = relative(repositoryRoot, join(fixtureDirectory, contractName));
  if (manifest.fixtures?.length !== 1 || fixture.path !== expectedFixturePath) note(`manifest fixture entry is not ${expectedFixturePath}`);
  if (fixture?.sha256 !== sha256(contractBytes)) note('contract bytes do not match the manifest fixture hash');
  if (!sameJSON(fixture?.caseIDs, cases.map(item => item.id))) note('manifest caseIDs do not match cases.mjs in order');
  if (fixture?.caseCount !== cases.length) note('manifest fixture caseCount does not match cases.mjs');
  if (new Set(cases.map(item => item.id)).size !== cases.length) note('cases.mjs case IDs are not unique');
  if (contract.schemaVersion !== SCHEMA_VERSION) note(`contract schemaVersion is ${contract.schemaVersion}`);
  if (contract.environment?.timeZone !== timeZone) note('contract environment time zone differs');
  checkContract(contract, note);

  if (!Array.isArray(contract.cases) || contract.cases.length !== cases.length) {
    note(`contract has ${contract.cases?.length} cases, cases.mjs has ${cases.length}`);
  } else {
    contract.cases.forEach((record, index) => {
      const planned = cases[index];
      if (record.id !== planned.id || record.kind !== planned.kind) {
        note(`case ${index} is ${record.id}/${record.kind}, cases.mjs says ${planned.id}/${planned.kind}`);
        return;
      }
      if (!sameJSON(record.input, planned.input)) note(`${planned.id}: input differs from cases.mjs`);
      checkRecord(record, planned, message => note(`${planned.id}: ${message}`));
    });
  }
  if (/"id\d+"/.test(contractBytes.toString('utf8'))) note('un-normalized minted id in the contract');

  if (failures.length > 0) {
    for (const failure of failures) console.error(`${label} verify: ${failure}`);
    console.error(`${label} verify failed: ${failures.length} problem(s).`);
    process.exit(1);
  }
  console.log(`${label} parity fixture verified: ${cases.length} cases, ${oracleOnly.length} oracle-only.`);
}
