#!/usr/bin/env node

// Checks the committed payee display fixture without an oracle: manifest pins, generator and
// helper hashes, case identity against cases.mjs, and the recorded shape of every case.
// Regeneration is generate.mjs.
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { dirname, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { oraclePin, pinnedFixtureDirectory } from '../parity/lib/oracle-pin.mjs';
import { PAYEES, TIME_ZONE, TRANSACTIONS } from './cases.mjs';

const scriptPath = fileURLToPath(import.meta.url);
const repositoryRoot = resolve(dirname(scriptPath), '..', '..');
const fixtureDirectory = pinnedFixtureDirectory('PayeeDisplay');
const SCHEMA_VERSION = 1;
const contractName = 'payee-display-contract.json';
const manifestName = 'payee-display-manifest.json';
const helperPaths = [
  'scripts/payee-display-parity/cases.mjs',
  'scripts/payee-display-parity/data-runner.template',
  'scripts/payee-display-parity/screen-runner.template',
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
if (!sameJSON(manifest.oracleOnly, [])) note('manifest oracleOnly must be empty: every case is replayed');
if (manifest.privacy?.syntheticOnly !== true
    || manifest.privacy?.containsServerCredentials !== false
    || manifest.privacy?.containsPersonalFinancialData !== false) {
  note('manifest privacy block is not synthetic-only');
}

const payeeIDs = [...PAYEES.map(payee => payee.id), 'no-such-payee'];
const caseIDs = [...payeeIDs.map(id => `payee:${id}`), ...TRANSACTIONS.map(t => `transaction:${t.id}`)];
const fixture = manifest.fixtures?.[0];
const expectedFixturePath = relative(repositoryRoot, join(fixtureDirectory, contractName));
if (manifest.fixtures?.length !== 1 || fixture.path !== expectedFixturePath) note(`manifest fixture entry is not ${expectedFixturePath}`);
if (fixture?.sha256 !== sha256(contractBytes)) note('contract bytes do not match the manifest fixture hash');
if (!sameJSON(fixture?.caseIDs, caseIDs)) note('manifest case IDs do not match cases.mjs in order');
if (manifest.caseCount !== caseIDs.length) note('manifest caseCount does not match cases.mjs');
if (new Set(caseIDs).size !== caseIDs.length) note('cases.mjs ids are not unique');

if (contract.schemaVersion !== SCHEMA_VERSION) note(`contract schemaVersion is ${contract.schemaVersion}`);
for (const table of ['accounts', 'payees', 'payee_mapping', 'transactions']) {
  if (!Array.isArray(contract.world?.[table]) || contract.world[table].length === 0) note(`world.${table} is missing`);
}
if (!sameJSON(contract.payees?.map(record => record.id), payeeIDs)) note('contract payees do not match cases.mjs');
for (const record of contract.payees ?? []) {
  if (typeof record.listed !== 'boolean' || typeof record.ruleValue !== 'string' || typeof record.displayID !== 'string') {
    note(`payee ${record.id} is malformed`);
  }
}
if (!sameJSON(contract.transactions?.map(record => record.id), TRANSACTIONS.map(t => t.id))) {
  note('contract transactions do not match cases.mjs');
}
for (const [index, record] of (contract.transactions ?? []).entries()) {
  const isChild = Boolean(TRANSACTIONS[index]?.is_child);
  if (typeof record.table !== 'string' || (typeof record.mobileRow === 'string') === isChild) {
    note(`transaction ${record.id} is malformed`);
  }
}

if (failures.length > 0) {
  for (const failure of failures) console.error(`payee display verify: ${failure}`);
  console.error(`payee display verify failed: ${failures.length} problem(s).`);
  process.exit(1);
}
console.log(`Payee display parity fixture verified: ${caseIDs.length} cases.`);
