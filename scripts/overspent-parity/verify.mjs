#!/usr/bin/env node

// Checks the committed overspent categories fixture without an oracle: manifest pins, generator and
// helper hashes, case identity and input against cases.mjs, the recorded shape of every case, and
// the author's intended states. Regeneration is generate.mjs.
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { dirname, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { oraclePin, pinnedFixtureDirectory } from '../parity/lib/oracle-pin.mjs';
import { CASES, CURRENT_MONTH, SHEET_MONTHS, TIME_ZONE, TODAY } from './cases.mjs';

const scriptPath = fileURLToPath(import.meta.url);
const repositoryRoot = resolve(dirname(scriptPath), '..', '..');
const fixtureDirectory = pinnedFixtureDirectory('Overspent');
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
if (!sameJSON(fixture?.caseIDs, CASES.map(item => item.id))) note('manifest case IDs do not match cases.mjs in order');
if (new Set(CASES.map(item => item.id)).size !== CASES.length) note('cases.mjs case IDs are not unique');

if (contract.schemaVersion !== SCHEMA_VERSION) note(`contract schemaVersion is ${contract.schemaVersion}`);
if (contract.syntheticData?.only !== true) note('contract is not marked synthetic-only');
if (contract.syntheticData?.today !== TODAY || contract.syntheticData?.currentMonth !== CURRENT_MONTH
    || !sameJSON(contract.syntheticData?.sheetMonths, SHEET_MONTHS)) {
  note('contract clock or sheet months do not match cases.mjs');
}

const WORLD_TABLES = ['accounts', 'category_groups', 'categories', 'category_mapping', 'transactions', 'zero_budgets', 'reflect_budgets', 'preferences'];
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
    if (record.budgetType !== planned.budgetType) note(`${where}: budgetType differs from cases.mjs`);
    if (record.description !== planned.description) note(`${where}: description differs from cases.mjs`);
    for (const table of WORLD_TABLES) {
      if (!Array.isArray(record.world?.[table])) note(`${where}: world.${table} is missing`);
    }
    const trackingPreference = (record.world?.preferences ?? []).some(row => row.id === 'budgetType' && row.value === 'tracking');
    if (trackingPreference !== (planned.budgetType === 'tracking')) note(`${where}: the world's budgetType preference does not match`);
    const incomeIDs = new Set((record.world?.categories ?? []).filter(row => row.is_income === 1).map(row => row.id));
    if (!sameJSON((record.steps ?? []).map(step => step.month), planned.steps)) {
      note(`${where}: asked months differ from cases.mjs`);
      return;
    }
    for (const step of record.steps) {
      const ids = step.categories;
      if (!Array.isArray(ids) || new Set(ids).size !== ids.length) note(`${where} ${step.month}: categories are not a list of distinct ids`);
      if (!sameJSON(step.amounts?.map(pair => pair[0]), ids)) note(`${where} ${step.month}: amounts do not follow the categories`);
      if (!step.amounts?.every(pair => Number.isInteger(pair[1]) && pair[1] < 0)) note(`${where} ${step.month}: an amount is not a negative integer`);
      if (step.total !== (step.amounts ?? []).reduce((sum, pair) => sum + pair[1], 0)) note(`${where} ${step.month}: total is not the sum of the amounts`);
      for (const id of ids ?? []) {
        if (!step.listed?.includes(id)) note(`${where} ${step.month}: ${id} is listed but not in the categories payload`);
        if (incomeIDs.has(id)) note(`${where} ${step.month}: ${id} is an income category`);
        if (step.cells?.[id]?.carryover === true) note(`${where} ${step.month}: ${id} has carryover on`);
      }
      for (const [id, cell] of Object.entries(step.cells ?? {})) {
        if (cell.leftover !== null && typeof cell.leftover !== 'number') note(`${where} ${step.month}: ${id} leftover is not a number or null`);
        if (cell.carryover !== null && typeof cell.carryover !== 'boolean') note(`${where} ${step.month}: ${id} carryover is not a boolean or null`);
      }
    }
    // The author's intent: the scenario reaches the state it names.
    for (const [stepIndex, categoryID, state] of planned.reaches ?? []) {
      const cells = record.steps[stepIndex]?.cells[categoryID];
      const ok = {
        negative: typeof cells?.leftover === 'number' && cells.leftover < 0,
        zero: cells?.leftover === 0,
        positive: typeof cells?.leftover === 'number' && cells.leftover > 0,
        carryover: cells?.carryover === true,
        'no-carryover': cells?.carryover === false,
        'no-cell': cells?.leftover === null,
      }[state];
      if (!ok) note(`${where}: step ${stepIndex} ${categoryID} is not ${state} (${JSON.stringify(cells)})`);
    }
  });
}

if (failures.length > 0) {
  for (const failure of failures) console.error(`overspent verify: ${failure}`);
  console.error(`overspent verify failed: ${failures.length} problem(s).`);
  process.exit(1);
}
const listed = contract.cases.reduce((count, record) => count + record.steps.filter(step => step.categories.length > 0).length, 0);
console.log(`Overspent fixture verified: ${CASES.length} cases (${listed} month readings list at least one category).`);
