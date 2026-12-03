#!/usr/bin/env node

// Checks the committed CategoryLearning fixture without an oracle: manifest pins, helper hashes,
// case identity with cases.mjs, and the recorded message and row shapes. Regeneration is
// generate.mjs.
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { dirname, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { oraclePin, pinnedFixtureDirectory } from '../parity/lib/oracle-pin.mjs';
import { cases } from './cases.mjs';

const scriptPath = fileURLToPath(import.meta.url);
const repositoryRoot = resolve(dirname(scriptPath), '..', '..');
const fixtureDirectory = pinnedFixtureDirectory('CategoryLearning');
const SCHEMA_VERSION = 1;
const contractName = 'category-learning-contract.json';
const manifestName = 'category-learning-manifest.json';
const helperPaths = [
  'scripts/category-learning-parity/cases.mjs',
  'scripts/category-learning-parity/oracle-runner.template',
  'scripts/parity/lib/oracle-pin.mjs',
  'scripts/parity/lib/fixture-diff.mjs',
];
const failures = [];
const note = message => failures.push(message);

function sha256(data) {
  return createHash('sha256').update(data).digest('hex');
}

function sameJSON(left, right) {
  return JSON.stringify(left) === JSON.stringify(right);
}

if (new Set(cases.map(item => item.id)).size !== cases.length) note('case IDs are not unique');

const manifest = JSON.parse(readFileSync(join(fixtureDirectory, manifestName), 'utf8'));
const bytes = readFileSync(join(fixtureDirectory, contractName));
const contract = JSON.parse(bytes.toString('utf8'));

if (manifest.schemaVersion !== SCHEMA_VERSION) note(`manifest schemaVersion is ${manifest.schemaVersion}`);
const pin = { tag: oraclePin.tag, commit: oraclePin.commit, packageVersion: oraclePin.packageVersion };
if (!sameJSON(manifest.actual, pin)) note('manifest actual pin does not match config/parity/oracle-pin.json');
if (manifest.generator?.sha256 !== sha256(readFileSync(join(dirname(scriptPath), 'generate.mjs')))) {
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
if (manifest.amountUnits !== 'integer minor units') note('amount units are not explicit');
if (manifest.caseCount !== cases.length) note(`manifest caseCount is ${manifest.caseCount}`);
if (!Array.isArray(manifest.sourceFiles) || manifest.sourceFiles.length === 0) note('manifest has no oracle source hashes');
for (const source of manifest.sourceFiles ?? []) {
  if (!/^[0-9a-f]{64}$/.test(source.sha256)) note(`source hash for ${source.path} is malformed`);
}
if (!sameJSON(manifest.oracleOnly, [])) note('manifest-wide oracleOnly must be empty: reasons belong to a fixture entry');
if (manifest.fixtures?.length !== 1) note(`manifest lists ${manifest.fixtures?.length} fixtures`);

const fixture = manifest.fixtures?.[0];
const expectedPath = relative(repositoryRoot, join(fixtureDirectory, contractName));
if (fixture?.path !== expectedPath) note(`manifest fixture entry is not ${expectedPath}`);
if (fixture?.sha256 !== sha256(bytes)) note(`${contractName} bytes do not match the manifest fixture hash`);
if (!sameJSON(fixture?.caseIDs, cases.map(item => item.id))) note('manifest caseIDs do not match cases.mjs in order');
const oracleOnly = cases.filter(item => item.oracleOnly).map(item => ({ id: item.id, reason: item.oracleOnly }));
if (!sameJSON(fixture?.oracleOnly, oracleOnly)) note('manifest oracleOnly does not match cases.mjs');

if (!sameJSON(contract.oracle, pin)) note(`${contractName}: oracle pin does not match config/parity/oracle-pin.json`);
if (contract.schemaVersion !== SCHEMA_VERSION) note(`${contractName}: schemaVersion is ${contract.schemaVersion}`);
if (contract.environment?.timeZone !== 'UTC') note(`${contractName}: environment is not UTC`);
if (/"id\d+"/.test(bytes.toString('utf8'))) note(`${contractName}: un-normalized minted id`);

function checkRows(id, record, key) {
  for (const table of ['transactions', 'rules']) {
    const rows = record[key]?.[table];
    if (!Array.isArray(rows) || rows.some(row => typeof row.id !== 'string' || row.id === '')) {
      note(`${id}: ${key}.${table} is not a list of rows`);
    }
  }
}

if (!Array.isArray(contract.cases) || contract.cases.length !== cases.length) {
  note(`${contractName} has ${contract.cases?.length} cases, cases.mjs has ${cases.length}`);
} else {
  contract.cases.forEach((record, position) => {
    const plan = cases[position];
    if (record.id !== plan.id) return note(`case ${position} is ${record.id}, cases.mjs says ${plan.id}`);
    if (record.kind !== plan.call.kind) note(`${plan.id}: kind differs from cases.mjs`);
    if (!sameJSON(record.input, plan)) note(`${plan.id}: input differs from cases.mjs`);
    if (!Array.isArray(record.expected)) return note(`${plan.id}: no expected message list`);
    for (const message of record.expected) {
      const complete = message.dataset === 'rules'
        && ['row', 'column'].every(key => typeof message[key] === 'string' && message[key] !== '')
        && 'value' in message
        && (message.value === null || ['string', 'number'].includes(typeof message.value));
      if (!complete) note(`${plan.id}: malformed message ${JSON.stringify(message)}`);
    }
    checkRows(plan.id, record, 'seeded');
    checkRows(plan.id, record, 'rows');
  });
}

if (failures.length > 0) {
  for (const failure of failures) console.error(`category-learning verify: ${failure}`);
  console.error(`category-learning verify failed: ${failures.length} problem(s).`);
  process.exit(1);
}
console.log(`Category learning parity fixture verified: ${cases.length} cases, ${oracleOnly.length} oracle-only.`);
