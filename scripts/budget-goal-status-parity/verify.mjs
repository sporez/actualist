#!/usr/bin/env node

// Checks the committed budget goal status fixture without an oracle: manifest pins, generator and
// helper hashes, case identity against cases.mjs, and the recorded shape of every case.
// Regeneration is generate.mjs.
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { dirname, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { oraclePin, pinnedFixtureDirectory } from '../parity/lib/oracle-pin.mjs';
import { SEQUENCE_CASES, SHEET_MONTHS, STATES, TIME_ZONE, TONE_CASES } from './cases.mjs';

const scriptPath = fileURLToPath(import.meta.url);
const repositoryRoot = resolve(dirname(scriptPath), '..', '..');
const fixtureDirectory = pinnedFixtureDirectory('BudgetGoalStatus');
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
if (manifest.seed !== null) note('manifest seed must be null for this deterministic harness');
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
if (!sameJSON(fixture?.toneCaseIDs, TONE_CASES.map(item => item.id))) note('manifest tone case IDs do not match cases.mjs in order');
if (!sameJSON(fixture?.sequenceCaseIDs, SEQUENCE_CASES.map(item => item.id))) note('manifest sequence case IDs do not match cases.mjs in order');
for (const list of [TONE_CASES, SEQUENCE_CASES]) {
  if (new Set(list.map(item => item.id)).size !== list.length) note('cases.mjs case IDs are not unique');
}

if (contract.schemaVersion !== SCHEMA_VERSION) note(`contract schemaVersion is ${contract.schemaVersion}`);
if (contract.syntheticData?.only !== true) note('contract is not marked synthetic-only');
if (!sameJSON(contract.states, STATES)) note('contract state names do not match cases.mjs');
const stateNames = new Set(Object.values(STATES));

const toneInputKeys = ['id', 'budgetType', 'isIncome', 'flag', 'hideFraction', 'numberFormat', 'currency', 'balance', 'budgeted', 'goal', 'longGoal'];
if (!Array.isArray(contract.toneCases) || contract.toneCases.length !== TONE_CASES.length) {
  note(`contract has ${contract.toneCases?.length} tone cases, cases.mjs has ${TONE_CASES.length}`);
} else {
  contract.toneCases.forEach((record, index) => {
    const planned = TONE_CASES[index];
    for (const key of toneInputKeys) {
      if (!sameJSON(record[key], planned[key])) note(`${planned.id}: ${key} differs from cases.mjs`);
    }
    if (!stateNames.has(record.state)) note(`${planned.id}: unknown state ${record.state}`);
    if (typeof record.passed !== 'object' || record.passed === null) note(`${planned.id}: passed arguments missing`);
  });
}

if (!Array.isArray(contract.sequenceCases) || contract.sequenceCases.length !== SEQUENCE_CASES.length) {
  note(`contract has ${contract.sequenceCases?.length} sequence cases, cases.mjs has ${SEQUENCE_CASES.length}`);
} else {
  contract.sequenceCases.forEach((record, index) => {
    const planned = SEQUENCE_CASES[index];
    const where = planned.id;
    if (record.id !== planned.id) {
      note(`sequence case ${index} is ${record.id}, cases.mjs says ${planned.id}`);
      return;
    }
    if (!Array.isArray(record.steps) || record.steps.length !== planned.steps.length) note(`${where}: step count differs from cases.mjs`);
    (record.steps ?? []).forEach((step, stepIndex) => {
      for (const [key, value] of Object.entries(planned.steps[stepIndex] ?? {})) {
        if (!sameJSON(step[key], value)) note(`${where}: step ${stepIndex} ${key} differs from cases.mjs`);
      }
      if (typeof step.method !== 'string') note(`${where}: step ${stepIndex} has no handler`);
      if (step.error) note(`${where}: step ${stepIndex} recorded an error`);
    });
    if (!Array.isArray(record.states) || record.states.length !== planned.steps.length + 1) note(`${where}: needs one state before and after each step`);
    for (const state of record.states ?? []) {
      for (const month of SHEET_MONTHS) {
        const categories = state[month]?.categories;
        if (!Array.isArray(categories) || categories.length === 0) {
          note(`${where}: ${month} has no categories`);
          continue;
        }
        for (const cell of categories) {
          if (!stateNames.has(cell.state)) note(`${where}: ${month} ${cell.category} has unknown state ${cell.state}`);
        }
      }
    }
    for (const table of ['categories', 'transactions', 'zero_budgets', 'reflect_budgets', 'preferences']) {
      if (!Array.isArray(record.world?.[table])) note(`${where}: world.${table} is missing`);
    }
  });
}

if (failures.length > 0) {
  for (const failure of failures) console.error(`budget goal status verify: ${failure}`);
  console.error(`budget goal status verify failed: ${failures.length} problem(s).`);
  process.exit(1);
}
console.log(`Budget goal status fixture verified: ${TONE_CASES.length} tone and ${SEQUENCE_CASES.length} sequence cases.`);
