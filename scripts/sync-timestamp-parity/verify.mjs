#!/usr/bin/env node

// Checks the committed sync timestamp fixture without an oracle: manifest pins, generator and
// helper hashes, case identity against cases.mjs, and the recorded shape of every case.
// Regeneration is generate.mjs.
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { dirname, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { oraclePin, pinnedFixtureDirectory } from '../parity/lib/oracle-pin.mjs';
import {
  allCaseIDs, CLIENT_IDS, CLOCKS, NON_STRING_PARSE, NOW, ORACLE_ONLY_REASONS, ORDER, PARSE, SERVERS, SINCE,
  TIME_ZONE,
} from './cases.mjs';

const scriptPath = fileURLToPath(import.meta.url);
const repositoryRoot = resolve(dirname(scriptPath), '..', '..');
const fixtureDirectory = pinnedFixtureDirectory('SyncTimestamp');
const SCHEMA_VERSION = 1;
const contractName = 'sync-timestamp-contract.json';
const manifestName = 'sync-timestamp-manifest.json';
const helperPaths = [
  'scripts/sync-timestamp-parity/cases.mjs',
  'scripts/sync-timestamp-parity/crdt-runner.template',
  'scripts/sync-timestamp-parity/server-runner.template',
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
const oracleOnly = [...ORACLE_ONLY_REASONS].map(([id, reason]) => ({ id, reason }));
if (!sameJSON(manifest.oracleOnly, oracleOnly)) note('manifest oracleOnly does not match cases.mjs');
for (const entry of manifest.oracleOnly ?? []) {
  if (typeof entry.reason !== 'string' || entry.reason.trim() === '') note(`oracle-only case ${entry.id} has no reason`);
}
if (manifest.privacy?.syntheticOnly !== true
    || manifest.privacy?.containsServerCredentials !== false
    || manifest.privacy?.containsPersonalFinancialData !== false) {
  note('manifest privacy block is not synthetic-only');
}

const caseIDs = allCaseIDs();
const fixture = manifest.fixtures?.[0];
const expectedFixturePath = relative(repositoryRoot, join(fixtureDirectory, contractName));
if (manifest.fixtures?.length !== 1 || fixture.path !== expectedFixturePath) note(`manifest fixture entry is not ${expectedFixturePath}`);
if (fixture?.sha256 !== sha256(contractBytes)) note('contract bytes do not match the manifest fixture hash');
if (!sameJSON(fixture?.caseIDs, caseIDs)) note('manifest case IDs do not match cases.mjs in order');
if (manifest.caseCount !== caseIDs.length || fixture?.caseCount !== caseIDs.length) note('manifest caseCount does not match cases.mjs');
if (new Set(caseIDs).size !== caseIDs.length) note('cases.mjs ids are not unique');
for (const entry of manifest.oracleOnly ?? []) {
  if (!caseIDs.includes(entry.id)) note(`oracle-only case ${entry.id} is not a case`);
}

if (contract.schemaVersion !== SCHEMA_VERSION) note(`contract schemaVersion is ${contract.schemaVersion}`);
if (contract.environment?.now !== NOW) note('contract environment.now does not match cases.mjs');
const ids = (records, planned) => sameJSON(records?.map(record => record.id), planned.map(entry => entry.id));
if (!ids(contract.parse, PARSE)) note('contract parse cases do not match cases.mjs');
if (!ids(contract.nonString, NON_STRING_PARSE)) note('contract nonString cases do not match cases.mjs');
if (!ids(contract.order, ORDER)) note('contract order cases do not match cases.mjs');
if (!ids(contract.since, SINCE)) note('contract since cases do not match cases.mjs');
if (!ids(contract.clientIDs, CLIENT_IDS)) note('contract clientIDs cases do not match cases.mjs');
if (!ids(contract.clocks, CLOCKS)) note('contract clock cases do not match cases.mjs');
if (!ids(contract.servers, SERVERS)) note('contract server cases do not match cases.mjs');

// The recorded shape of every case, and the plan echoed back unchanged.
for (const [index, record] of (contract.parse ?? []).entries()) {
  const parsed = record.parsed;
  if (record.input !== PARSE[index]?.input) note(`${record.id}: input differs from cases.mjs`);
  if (parsed !== null && !(Number.isInteger(parsed?.millis) && Number.isInteger(parsed?.counter)
      && typeof parsed?.node === 'string' && typeof parsed?.text === 'string' && Number.isInteger(parsed?.hash))) {
    note(`${record.id}: parsed is malformed`);
  }
}
for (const record of contract.nonString ?? []) {
  if (record.parsed !== null && record.isSameInstance !== true) note(`${record.id}: a non-string input parsed`);
}
for (const record of contract.order ?? []) {
  if (!['less', 'equal', 'greater'].includes(record.result)) note(`${record.id}: result is ${record.result}`);
}
for (const [index, record] of (contract.since ?? []).entries()) {
  if (record.result !== `${SINCE[index]?.iso}-0000-0000000000000000`) note(`${record.id}: result is not iso + the zero suffix`);
}
for (const record of contract.clientIDs ?? []) {
  if (!/^[0-9a-f]{16}$/.test(record.result ?? '')) note(`${record.id}: client id is not 16 hex digits`);
}
for (const [index, record] of (contract.clocks ?? []).entries()) {
  const planned = CLOCKS[index];
  if (!sameJSON(record.ops, planned?.ops) || record.node !== planned?.node || record.initial !== planned?.initial) {
    note(`${record.id}: plan differs from cases.mjs`);
  }
  if (record.results?.length !== record.ops?.length) note(`${record.id}: results do not match ops`);
}
for (const [index, record] of (contract.servers ?? []).entries()) {
  if (!sameJSON(record.steps, SERVERS[index]?.steps)) note(`${record.id}: steps differ from cases.mjs`);
  if (record.results?.length !== record.steps?.length) note(`${record.id}: results do not match steps`);
  for (const result of record.results ?? []) {
    if (!(result.ok === true || ['invalid-timestamp', 'clock-drift'].includes(result.error))) {
      note(`${record.id}: unexpected server result ${JSON.stringify(result)}`);
    }
  }
}

if (failures.length > 0) {
  for (const failure of failures) console.error(`sync timestamp verify: ${failure}`);
  console.error(`sync timestamp verify failed: ${failures.length} problem(s).`);
  process.exit(1);
}
console.log(`Sync timestamp parity fixture verified: ${caseIDs.length} cases.`);
