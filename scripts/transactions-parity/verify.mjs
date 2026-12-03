#!/usr/bin/env node

// Checks the committed Transactions fixtures without an oracle: manifest pins,
// helper hashes, matrix identity, and the recorded message and row shapes.
// Regeneration is generate.mjs.
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { dirname, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { oraclePin, pinnedFixtureDirectory } from '../parity/lib/oracle-pin.mjs';

const scriptPath = fileURLToPath(import.meta.url);
const repositoryRoot = resolve(dirname(scriptPath), '..', '..');
const fixtureDirectory = pinnedFixtureDirectory('Transactions');
const SCHEMA_VERSION = 1;
const contractName = 'transactions-contract.json';
const editContractName = 'transactions-edit-contract.json';
const manifestName = 'transactions-manifest.json';
const helperPaths = [
  'scripts/transactions-parity/matrix.json',
  'scripts/transactions-parity/oracle-runner.template',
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

const matrix = JSON.parse(readFileSync(join(dirname(scriptPath), 'matrix.json'), 'utf8'));
const allCases = [...matrix.cases, ...matrix.editCases];
if (new Set(allCases.map(item => item.id)).size !== allCases.length) note('matrix case IDs are not unique');

const manifest = JSON.parse(readFileSync(join(fixtureDirectory, manifestName), 'utf8'));
const contracts = [
  { name: contractName, planned: matrix.cases, edits: false },
  { name: editContractName, planned: matrix.editCases, edits: true },
].map(item => ({ ...item, bytes: readFileSync(join(fixtureDirectory, item.name)) }));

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
if (manifest.caseCount !== allCases.length) note(`manifest caseCount is ${manifest.caseCount}`);
if (!Array.isArray(manifest.sourceFiles) || manifest.sourceFiles.length === 0) note('manifest has no oracle source hashes');
for (const source of manifest.sourceFiles ?? []) {
  if (!/^[0-9a-f]{64}$/.test(source.sha256)) note(`source hash for ${source.path} is malformed`);
}
if (!sameJSON(manifest.oracleOnly, [])) note('manifest-wide oracleOnly must be empty: reasons belong to a fixture entry');
if (manifest.fixtures?.length !== contracts.length) note(`manifest lists ${manifest.fixtures?.length} fixtures`);

function checkMessages(id, record) {
  if (!Array.isArray(record.expected) || record.expected.length === 0) return note(`${id}: no expected messages`);
  for (const message of record.expected) {
    const complete = ['dataset', 'row', 'column'].every(key => typeof message[key] === 'string' && message[key] !== '')
      && 'value' in message
      && (message.value === null || ['string', 'number'].includes(typeof message.value));
    if (!complete) note(`${id}: malformed message ${JSON.stringify(message)}`);
  }
}

function checkRows(id, record) {
  for (const key of ['seeded', 'rows']) {
    for (const table of ['transactions', 'payees']) {
      const rows = record[key]?.[table];
      if (!Array.isArray(rows) || rows.some(row => typeof row.id !== 'string' || row.id === '')) {
        note(`${id}: ${key}.${table} is not a list of rows`);
      }
    }
  }
}

let oracleOnlyCount = 0;
contracts.forEach(({ name, planned, edits, bytes }, index) => {
  const contract = JSON.parse(bytes.toString('utf8'));
  const fixture = manifest.fixtures?.[index];
  const expectedFixturePath = relative(repositoryRoot, join(fixtureDirectory, name));
  if (fixture?.path !== expectedFixturePath) note(`manifest fixture entry ${index} is not ${expectedFixturePath}`);
  if (fixture?.sha256 !== sha256(bytes)) note(`${name} bytes do not match the manifest fixture hash`);
  if (!sameJSON(fixture?.caseIDs, planned.map(item => item.id))) note(`${name}: manifest caseIDs do not match the matrix in order`);
  const oracleOnly = planned.filter(item => item.oracleOnly).map(item => ({ id: item.id, reason: item.oracleOnly }));
  if (!sameJSON(fixture?.oracleOnly, oracleOnly)) note(`${name}: manifest oracleOnly does not match the matrix`);
  oracleOnlyCount += oracleOnly.length;

  if (!sameJSON(contract.oracle, pin)) note(`${name}: oracle pin does not match config/parity/oracle-pin.json`);
  if (contract.schemaVersion !== SCHEMA_VERSION) note(`${name}: schemaVersion is ${contract.schemaVersion}`);
  if (contract.environment?.timeZone !== 'UTC') note(`${name}: environment is not UTC`);
  if (/"id\d+"/.test(bytes.toString('utf8'))) note(`${name}: un-normalized minted id`);
  if (!Array.isArray(contract.cases) || contract.cases.length !== planned.length) {
    return note(`${name} has ${contract.cases?.length} cases, matrix has ${planned.length}`);
  }
  contract.cases.forEach((record, position) => {
    const plan = planned[position];
    if (record.id !== plan.id) return note(`case ${position} is ${record.id}, matrix says ${plan.id}`);
    if (record.kind !== plan.kind) note(`${plan.id}: kind differs from the matrix`);
    checkMessages(plan.id, record);
    if (edits) {
      if (!sameJSON(record.input, plan)) note(`${plan.id}: input differs from the matrix`);
      checkRows(plan.id, record);
    }
  });
});

if (failures.length > 0) {
  for (const failure of failures) console.error(`transactions verify: ${failure}`);
  console.error(`transactions verify failed: ${failures.length} problem(s).`);
  process.exit(1);
}
console.log(`Transactions parity fixtures verified: ${matrix.cases.length} creation and ${matrix.editCases.length} edit cases, ${oracleOnlyCount} oracle-only.`);
