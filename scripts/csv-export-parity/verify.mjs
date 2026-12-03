#!/usr/bin/env node

// Checks the committed CSV export fixture without an oracle: manifest pins, generator and helper
// hashes, case identity and input against cases.mjs, and the recorded shape of every case.
// Regeneration is generate.mjs.
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { dirname, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { oraclePin, pinnedFixtureDirectory } from '../parity/lib/oracle-pin.mjs';
import { ALL_CASES, DATE, ORACLE_ONLY, TIME_ZONE, WORLD } from './cases.mjs';

const scriptPath = fileURLToPath(import.meta.url);
const repositoryRoot = resolve(dirname(scriptPath), '..', '..');
const fixtureDirectory = pinnedFixtureDirectory('CSVExport');
const SCHEMA_VERSION = 1;
const contractName = 'csv-export-contract.json';
const manifestName = 'csv-export-manifest.json';
const HEADER = 'Account,Date,Payee,Notes,Category_Group,Category,Amount,Split_Amount,Cleared';
const helperPaths = [
  'scripts/csv-export-parity/cases.mjs',
  'scripts/csv-export-parity/server.template',
  'scripts/csv-export-parity/client.template',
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
if (!Array.isArray(manifest.sourceFiles) || manifest.sourceFiles.length < 8) note('manifest has no oracle source hashes');
for (const source of manifest.sourceFiles ?? []) {
  if (!/^[0-9a-f]{64}$/.test(source.sha256)) note(`source hash for ${source.path} is malformed`);
}
if (!sameJSON(manifest.oracleOnly, ORACLE_ONLY)) note('manifest oracleOnly does not match cases.mjs');
for (const entry of ORACLE_ONLY) {
  if (!ALL_CASES.some(item => item.id === entry.id) || !entry.reason) note(`oracle-only entry ${entry.id} is invalid`);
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
if (!sameJSON(fixture?.caseIDs, ALL_CASES.map(item => item.id))) note('manifest case IDs do not match cases.mjs in order');
if (new Set(ALL_CASES.map(item => item.id)).size !== ALL_CASES.length) note('cases.mjs case IDs are not unique');
if (!sameJSON({ only: contract.syntheticData?.only, date: contract.syntheticData?.date, world: contract.syntheticData?.world }, { only: true, date: DATE, world: WORLD })) {
  note('contract synthetic world differs from cases.mjs');
}
for (const table of ['accounts', 'category_groups', 'categories', 'category_mapping', 'payees', 'payee_mapping']) {
  if (!Array.isArray(contract.syntheticData?.tables?.[table]) || contract.syntheticData.tables[table].length === 0) {
    note(`the stored ${table} table is missing from the contract`);
  }
}

if (!Array.isArray(contract.cases) || contract.cases.length !== ALL_CASES.length) {
  note(`contract has ${contract.cases?.length} cases, cases.mjs has ${ALL_CASES.length}`);
} else {
  contract.cases.forEach((record, index) => {
    const item = ALL_CASES[index];
    if (record.id !== item.id) return note(`case ${index} is ${record.id}, cases.mjs says ${item.id}`);
    const storedIDs = (record.seeded?.transactions ?? []).map(stored => stored.id).sort();
    if (!sameJSON(storedIDs, item.rows.map(stored => stored.id).sort())) note(`${item.id}: seeded rows differ from cases.mjs`);
    for (const key of ['kind', 'account', 'view', 'search', 'sort', 'conditions', 'conditionsOp']) {
      if (!sameJSON(record.export?.[key], item.export[key])) note(`${item.id}: export ${key} differs from cases.mjs`);
    }
    if ((item.export.kind === 'api') !== (record.export?.query === null)) note(`${item.id}: the recorded query does not follow the export kind`);
    const { bom, csv, records, sha256: digest } = record.expected ?? {};
    if (typeof csv !== 'string' || typeof bom !== 'boolean' || !Array.isArray(records)) return note(`${item.id}: expected is incomplete`);
    if (digest !== sha256(Buffer.from((bom ? '﻿' : '') + csv, 'utf8'))) note(`${item.id}: expected sha256 does not match its CSV`);
    if ((item.export.kind === 'api') === bom) note(`${item.id}: the byte order mark does not follow the export kind`);
    if (csv !== '' && !csv.startsWith(`${HEADER}\n`) && item.export.kind !== 'api') note(`${item.id}: CSV does not start with the header`);
    if (csv === '' && records.length !== 0) note(`${item.id}: empty CSV with records`);
    if (!records.every(cells => cells && typeof cells === 'object' && Object.values(cells).every(value => typeof value === 'string'))) {
      note(`${item.id}: a record cell is not text`);
    }
  });
}

if (failures.length > 0) {
  for (const failure of failures) console.error(`csv export verify: ${failure}`);
  console.error(`csv export verify failed: ${failures.length} problem(s).`);
  process.exit(1);
}
console.log(`CSV export fixture verified: ${contract.cases.length} cases, ${ORACLE_ONLY.length} oracle-only.`);
