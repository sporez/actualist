#!/usr/bin/env node

// Checks the committed BankSyncStatus fixture without an oracle: manifest pins, generator and helper
// hashes, case identity against cases.mjs, and the recorded shape of every case. Regeneration is
// generate.mjs.
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { dirname, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { oraclePin, pinnedFixtureDirectory } from '../parity/lib/oracle-pin.mjs';
import { buildPlan, expectationFailures, oracleOnlyEntries, TIME_ZONE, TODAY } from './cases.mjs';

const scriptPath = fileURLToPath(import.meta.url);
const repositoryRoot = resolve(dirname(scriptPath), '..', '..');
const fixtureDirectory = pinnedFixtureDirectory('BankSyncStatus');
const SCHEMA_VERSION = 1;
const contractName = 'bank-sync-status-contract.json';
const manifestName = 'bank-sync-status-manifest.json';
const helperPaths = [
  'scripts/bank-sync-status-parity/cases.mjs',
  'scripts/bank-sync-status-parity/oracle-runner.template',
  'scripts/parity/lib/oracle-pin.mjs',
  'scripts/parity/lib/fixture-diff.mjs',
  'scripts/parity/lib/oracle-scratch.mjs',
];
const failures = [];
const note = message => failures.push(message);
const sha256 = data => createHash('sha256').update(data).digest('hex');
const sameJSON = (left, right) => JSON.stringify(left) === JSON.stringify(right);

const plan = buildPlan();
if (!sameJSON(plan, buildPlan())) note('buildPlan() is not deterministic');
const caseIDs = plan.cases.map(planned => planned.id);
if (new Set(caseIDs).size !== caseIDs.length) note('cases.mjs ids are not unique');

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
if (contract.environment?.today !== TODAY) note('contract environment.today does not match cases.mjs');
if (!Array.isArray(manifest.sourceFiles) || manifest.sourceFiles.length === 0) note('manifest has no oracle source hashes');
for (const source of manifest.sourceFiles ?? []) {
  if (!/^[0-9a-f]{64}$/.test(source.sha256)) note(`source hash for ${source.path} is malformed`);
}
const oracleOnly = oracleOnlyEntries(plan);
if (!sameJSON(manifest.oracleOnly, oracleOnly)) note('manifest oracleOnly does not match cases.mjs');
for (const entry of manifest.oracleOnly ?? []) {
  if (typeof entry.reason !== 'string' || entry.reason.trim() === '') note(`oracle-only case ${entry.id} has no reason`);
  if (!caseIDs.includes(entry.id)) note(`oracle-only case ${entry.id} is not a case`);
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
if (!sameJSON(fixture?.caseIDs, caseIDs)) note('manifest case IDs do not match cases.mjs in order');
if (manifest.caseCount !== caseIDs.length || fixture?.caseCount !== caseIDs.length) note('manifest caseCount does not match cases.mjs');
if (manifest.syncCaseCount !== plan.cases.filter(planned => planned.kind === 'sync').length) note('manifest syncCaseCount does not match cases.mjs');
if (manifest.displayCaseCount !== plan.cases.filter(planned => planned.kind === 'display').length) note('manifest displayCaseCount does not match cases.mjs');

// The recorded shape of every case, and the plan echoed back unchanged.
if (!sameJSON(contract.cases?.map(record => record.id), caseIDs)) note('contract cases do not match cases.mjs in order');
for (const [index, record] of (contract.cases ?? []).entries()) {
  const planned = plan.cases[index];
  if (!planned) continue;
  for (const failure of expectationFailures(record, planned)) note(`${record.id}: ${failure}`);
  const { results, failed, reason, ...echoed } = record;
  if (!sameJSON(echoed, planned)) note(`${record.id}: the recorded plan differs from cases.mjs`);
}

if (failures.length > 0) {
  for (const failure of failures) console.error(`bank sync status verify: ${failure}`);
  console.error(`bank sync status verify failed: ${failures.length} problem(s).`);
  process.exit(1);
}
console.log(`Bank sync status parity fixture verified: ${caseIDs.length} cases.`);
