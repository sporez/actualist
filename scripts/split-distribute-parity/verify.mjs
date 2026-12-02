#!/usr/bin/env node

// Checks the committed split Distribute fixture without an oracle: manifest pins, generator and
// helper hashes, case identity and input against cases.mjs, and the recorded shape of every case.
// Regeneration is generate.mjs.
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { dirname, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { oraclePin, pinnedFixtureDirectory } from '../parity/lib/oracle-pin.mjs';
import { CASES, SEED, TIME_ZONE } from './cases.mjs';

const scriptPath = fileURLToPath(import.meta.url);
const repositoryRoot = resolve(dirname(scriptPath), '..', '..');
const fixtureDirectory = pinnedFixtureDirectory('SplitDistribute');
const SCHEMA_VERSION = 1;
const contractName = 'split-distribute-contract.json';
const manifestName = 'split-distribute-manifest.json';
const helperPaths = [
  'scripts/split-distribute-parity/cases.mjs',
  'scripts/split-distribute-parity/runner.template',
  'scripts/parity/lib/oracle-pin.mjs',
  'scripts/parity/lib/fixture-diff.mjs',
  'scripts/parity/lib/oracle-scratch.mjs',
];
const OUTCOMES = new Set(['distributed', 'nonTerminating']);
const failures = [];
const note = message => failures.push(message);
const sha256 = data => createHash('sha256').update(data).digest('hex');
const sameJSON = (left, right) => JSON.stringify(left) === JSON.stringify(right);

const contractBytes = readFileSync(join(fixtureDirectory, contractName));
const contract = JSON.parse(contractBytes.toString('utf8'));
const manifest = JSON.parse(readFileSync(join(fixtureDirectory, manifestName), 'utf8'));

const pin = { tag: oraclePin.tag, commit: oraclePin.commit, packageVersion: oraclePin.packageVersion };
if (manifest.schemaVersion !== SCHEMA_VERSION) note(`manifest schemaVersion is ${manifest.schemaVersion}`);
if (!sameJSON(manifest.actual, pin)) note('manifest actual pin does not match config/parity/oracle-pin.json');
if (!sameJSON(contract.oracle, pin)) note('contract oracle pin does not match config/parity/oracle-pin.json');
if (manifest.generator?.sha256 !== sha256(readFileSync(join(dirname(scriptPath), 'generate.mjs')))) {
  note('generate.mjs changed since the manifest was written');
}
if (!sameJSON(helperPaths, (manifest.helpers ?? []).map(helper => helper.path))) {
  note('manifest helper list does not match verify.mjs helper list');
}
for (const helper of manifest.helpers ?? []) {
  if (sha256(readFileSync(join(repositoryRoot, helper.path))) !== helper.sha256) {
    note(`helper ${helper.path} changed since the manifest was written`);
  }
}
if (manifest.seed !== SEED) note(`manifest seed is ${manifest.seed}, cases.mjs uses ${SEED}`);
if (manifest.timeZone !== TIME_ZONE) note(`manifest timeZone is ${manifest.timeZone}`);
if (!Array.isArray(manifest.sourceFiles) || manifest.sourceFiles.length === 0) note('manifest has no oracle source hashes');
for (const source of manifest.sourceFiles ?? []) {
  if (!/^[0-9a-f]{64}$/.test(source.sha256)) note(`source hash for ${source.path} is malformed`);
}
if (!sameJSON(manifest.oracleOnly, [])) note('manifest oracleOnly must be empty');
if (manifest.privacy?.syntheticOnly !== true
    || manifest.privacy?.containsServerCredentials !== false
    || manifest.privacy?.containsPersonalFinancialData !== false) {
  note('manifest privacy block is not synthetic-only');
}

const fixture = manifest.fixtures?.[0];
const expectedFixturePath = relative(repositoryRoot, join(fixtureDirectory, contractName));
if (manifest.fixtures?.length !== 1 || fixture.path !== expectedFixturePath) note(`manifest fixture entry is not ${expectedFixturePath}`);
if (fixture?.sha256 !== sha256(contractBytes)) note('contract bytes do not match the manifest fixture hash');
if (!sameJSON(fixture?.caseIDs, CASES.map(item => item.id))) note('manifest case IDs do not match cases.mjs in order');
if (new Set(CASES.map(item => item.id)).size !== CASES.length) note('cases.mjs case IDs are not unique');

if (contract.schemaVersion !== SCHEMA_VERSION) note(`contract schemaVersion is ${contract.schemaVersion}`);
if (contract.syntheticData?.only !== true) note('contract is not marked synthetic-only');
if (contract.syntheticData?.seed !== SEED) note('contract seed does not match cases.mjs');

if (!Array.isArray(contract.cases) || contract.cases.length !== CASES.length) {
  note(`contract has ${contract.cases?.length} cases, cases.mjs has ${CASES.length}`);
} else {
  contract.cases.forEach((record, index) => {
    const planned = CASES[index];
    const where = planned.id;
    if (record.id !== planned.id) {
      note(`case ${index} is ${record.id}, cases.mjs says ${planned.id}`);
      return;
    }
    if (record.parent !== planned.parent || !sameJSON(record.children, planned.children)) note(`${where}: input differs from cases.mjs`);
    if (!OUTCOMES.has(record.outcome)) note(`${where}: unknown outcome ${record.outcome}`);
    if (record.outcome === 'nonTerminating') {
      if (record.amounts !== null || record.saves !== null) note(`${where}: a click that never returned has recorded amounts`);
      return;
    }
    if (!Array.isArray(record.amounts) || record.amounts.length !== planned.children.length
        || !record.amounts.every(Number.isInteger)) {
      note(`${where}: amounts are not one integer per split`);
    }
    if (!Array.isArray(record.saves) || record.saves.length === 0) note(`${where}: Distribute saved nothing`);
    for (const save of record.saves ?? []) {
      if (!Number.isInteger(save.index) || save.index < 0 || save.index >= planned.children.length || !Number.isInteger(save.amount)) {
        note(`${where}: malformed save ${JSON.stringify(save)}`);
      }
    }
  });
}

if (failures.length > 0) {
  for (const failure of failures) console.error(`split distribute verify: ${failure}`);
  console.error(`split distribute verify failed: ${failures.length} problem(s).`);
  process.exit(1);
}
const stalled = contract.cases.filter(record => record.outcome === 'nonTerminating').length;
console.log(`Split distribute fixture verified: ${CASES.length} cases (${stalled} never return in Actual).`);
