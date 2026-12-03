#!/usr/bin/env node

// Checks the committed rule editor fixture without an oracle: manifest pins, generator and helper
// hashes, case identity and input against cases.mjs, and the recorded shape of every case.
// Regeneration is generate.mjs.
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { dirname, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { oraclePin, pinnedFixtureDirectory } from '../parity/lib/oracle-pin.mjs';
import { CASES, DATE, ORACLE_ONLY, SHARED_CASES, TIME_ZONE } from './cases.mjs';

const scriptPath = fileURLToPath(import.meta.url);
const repositoryRoot = resolve(dirname(scriptPath), '..', '..');
const fixtureDirectory = pinnedFixtureDirectory('RuleEditor');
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
const failures = [];
const note = message => failures.push(message);
const sha256 = data => createHash('sha256').update(data).digest('hex');
const sameJSON = (left, right) => JSON.stringify(left) === JSON.stringify(right);

const contractBytes = readFileSync(join(fixtureDirectory, contractName));
const contract = JSON.parse(contractBytes.toString('utf8'));
const manifest = JSON.parse(readFileSync(join(fixtureDirectory, manifestName), 'utf8'));

const pin = { tag: oraclePin.tag, commit: oraclePin.commit, packageVersion: oraclePin.packageVersion };
if (manifest.schemaVersion !== SCHEMA_VERSION) note(`manifest schemaVersion is ${manifest.schemaVersion}`);
if (contract.schemaVersion !== SCHEMA_VERSION) note(`contract schemaVersion is ${contract.schemaVersion}`);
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
if (manifest.seed !== null) note('manifest seed must be null for this deterministic harness');
if (manifest.timeZone !== TIME_ZONE) note(`manifest timeZone is ${manifest.timeZone}`);
if (!Array.isArray(manifest.sourceFiles) || manifest.sourceFiles.length < 10) note('manifest has no oracle source hashes');
for (const source of manifest.sourceFiles ?? []) {
  if (!/^[0-9a-f]{64}$/.test(source.sha256)) note(`source hash for ${source.path} is malformed`);
}
if (!sameJSON(manifest.oracleOnly, ORACLE_ONLY)) note('manifest oracleOnly does not match cases.mjs');
const allIDs = [...CASES.map(item => item.id), ...SHARED_CASES.map(item => item.id)];
for (const entry of ORACLE_ONLY) {
  if (!allIDs.includes(entry.id) || !entry.reason) note(`oracle-only entry ${entry.id} is invalid`);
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
if (!sameJSON(fixture?.caseIDs, allIDs)) note('manifest case IDs do not match cases.mjs in order');
if (new Set(allIDs).size !== allIDs.length) note('cases.mjs case IDs are not unique');
if (!sameJSON(contract.syntheticData, { only: true, date: DATE })) note('contract synthetic data differs from cases.mjs');
if (/"temp[0-9a-f-]{8,}"|"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"/.test(contractBytes.toString('utf8'))) {
  note('contract holds an un-normalized minted id');
}

if (!Array.isArray(contract.cases) || contract.cases.length !== allIDs.length) {
  note(`contract has ${contract.cases?.length} cases, cases.mjs has ${allIDs.length}`);
} else {
  contract.cases.forEach((record, index) => {
    if (record.id !== allIDs[index]) return note(`case ${index} is ${record.id}, cases.mjs says ${allIDs[index]}`);
    const item = CASES[index];
    if (!item) {
      if (record.family !== 'shared' || record.expected === undefined || record.expected === null) note(`${record.id}: a shared record is incomplete`);
      return;
    }
    if (!sameJSON(record.steps, item.steps)) note(`${item.id}: steps differ from cases.mjs`);
    if (record.input?.stage !== item.rule.stage || record.input?.conditionsOp !== item.rule.conditionsOp
        || record.input?.conditions !== JSON.stringify(item.rule.conditions)
        || record.input?.actions !== JSON.stringify(item.rule.actions)) {
      note(`${item.id}: stored rule differs from cases.mjs`);
    }
    const expected = record.expected ?? {};
    if (typeof expected.editable !== 'boolean') return note(`${item.id}: expected.editable is missing`);
    if (!expected.editable) return;
    if (!Array.isArray(expected.states) || expected.states.length !== 1 + item.steps.filter(step => step.op !== 'save').length) {
      note(`${item.id}: states do not cover every step`);
    }
    const saveSteps = item.steps.map((step, position) => [step, position]).filter(([step]) => step.op === 'save');
    if (!Array.isArray(expected.saves) || expected.saves.length !== saveSteps.length) {
      note(`${item.id}: saves do not follow the plan`);
    } else {
      expected.saves.forEach((save, position) => {
        if (save.step !== saveSteps[position][1]) note(`${item.id}: save ${position} is at step ${save.step}`);
        if (save.blocked !== (save.stored === null)) note(`${item.id}: save ${position} blocked flag does not follow its stored rule`);
      });
    }
  });
}

if (failures.length > 0) {
  for (const failure of failures) console.error(`rule editor verify: ${failure}`);
  console.error(`rule editor verify failed: ${failures.length} problem(s).`);
  process.exit(1);
}
console.log(`Rule editor fixture verified: ${contract.cases.length} cases, ${ORACLE_ONLY.length} oracle-only.`);
