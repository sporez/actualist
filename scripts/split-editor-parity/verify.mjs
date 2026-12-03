#!/usr/bin/env node

// Checks the committed split editor fixture without an oracle: manifest pins, generator and helper
// hashes, case identity and input against cases.mjs, and the recorded shape of every case.
// Regeneration is generate.mjs.
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { dirname, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { oraclePin, pinnedFixtureDirectory } from '../parity/lib/oracle-pin.mjs';
import { CASES, DATE, ORACLE_ONLY, SAVE_NOT_OFFERED, TIME_ZONE, WORLD } from './cases.mjs';

const scriptPath = fileURLToPath(import.meta.url);
const repositoryRoot = resolve(dirname(scriptPath), '..', '..');
const fixtureDirectory = pinnedFixtureDirectory('SplitEditor');
const SCHEMA_VERSION = 1;
const contractName = 'split-editor-contract.json';
const manifestName = 'split-editor-manifest.json';
const helperPaths = [
  'scripts/split-editor-parity/cases.mjs',
  'scripts/split-editor-parity/normalize.mjs',
  'scripts/split-editor-parity/server.template',
  'scripts/split-editor-parity/client.template',
  'scripts/parity/lib/oracle-pin.mjs',
  'scripts/parity/lib/fixture-diff.mjs',
  'scripts/parity/lib/oracle-scratch.mjs',
];
const PERSISTING = new Set(['save', 'deleteTransaction', 'batchDelete']);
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
for (const entry of ORACLE_ONLY) {
  if (!CASES.some(item => item.id === entry.id) || !entry.reason) note(`oracle-only entry ${entry.id} is invalid`);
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
if (!sameJSON(fixture?.caseIDs, CASES.map(item => item.id))) note('manifest case IDs do not match cases.mjs in order');
if (new Set(CASES.map(item => item.id)).size !== CASES.length) note('cases.mjs case IDs are not unique');
if (!sameJSON(contract.syntheticData, { only: true, date: DATE, world: WORLD })) note('contract synthetic world differs from cases.mjs');
if (/"temp[0-9a-f-]{8,}"|"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}"|"id\d+"/.test(contractBytes.toString('utf8'))) {
  note('contract holds an un-normalized minted id');
}

if (!Array.isArray(contract.cases) || contract.cases.length !== CASES.length) {
  note(`contract has ${contract.cases?.length} cases, cases.mjs has ${CASES.length}`);
} else {
  contract.cases.forEach((record, index) => {
    const item = CASES[index];
    if (record.id !== item.id || record.client !== item.client) return note(`case ${index} is ${record.id}, cases.mjs says ${item.id}`);
    if (!sameJSON(record.steps, item.steps)) note(`${item.id}: steps differ from cases.mjs`);
    if (!sameJSON(record.newTransaction, item.newTransaction)) note(`${item.id}: new transaction differs from cases.mjs`);
    const seededIDs = (record.seeded ?? []).map(row => row.id).sort();
    if (!sameJSON(seededIDs, item.rows.map(row => row.id).sort())) note(`${item.id}: seeded rows differ from cases.mjs`);
    const { states, sent, rows, saveOffered } = record.expected ?? {};
    if (item.client === 'mobile') {
      if (!Array.isArray(states) || states.length !== item.steps.length + 1) note(`${item.id}: states do not cover every step`);
      for (const state of states ?? []) {
        if (state.closed) continue;
        if (!Array.isArray(state.splits) || !Number.isSafeInteger(state.remaining)) note(`${item.id}: a state is incomplete`);
        if (!(state.splits ?? []).every(split => Number.isSafeInteger(split.amount))) note(`${item.id}: a split amount is not an integer`);
      }
    }
    const last = item.steps.at(-1);
    const persists = last !== undefined && PERSISTING.has(last.op);
    if (persists !== (rows !== null) || persists !== (sent !== null)) note(`${item.id}: stored rows do not follow its last step`);
    if ((last?.op === 'save') !== (saveOffered !== null)) note(`${item.id}: saveOffered does not follow its last step`);
    if (last?.op === 'save' && saveOffered !== !SAVE_NOT_OFFERED.includes(item.id)) {
      note(`${item.id}: the page ${saveOffered ? 'offered' : 'did not offer'} the planned save`);
    }
  });
}

if (failures.length > 0) {
  for (const failure of failures) console.error(`split editor verify: ${failure}`);
  console.error(`split editor verify failed: ${failures.length} problem(s).`);
  process.exit(1);
}
console.log(`Split editor fixture verified: ${contract.cases.length} cases, ${ORACLE_ONLY.length} oracle-only.`);
