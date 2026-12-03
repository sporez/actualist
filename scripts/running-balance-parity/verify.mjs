#!/usr/bin/env node

// Checks the committed running balance fixture without an oracle: manifest pins, generator and
// helper hashes, case identity and input against cases.mjs, the recorded shape of every case, and
// the author's intended states. Regeneration is generate.mjs.
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { dirname, join, relative, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { oraclePin, pinnedFixtureDirectory } from '../parity/lib/oracle-pin.mjs';
import { ACCOUNT_ID, BALANCE_CASES, PARSE_CASES, PREFERENCE_CASES, TIME_ZONE } from './cases.mjs';

const scriptPath = fileURLToPath(import.meta.url);
const repositoryRoot = resolve(dirname(scriptPath), '..', '..');
const fixtureDirectory = pinnedFixtureDirectory('RunningBalances');
const SCHEMA_VERSION = 1;
const contractName = 'running-balance-contract.json';
const manifestName = 'running-balance-manifest.json';
const helperPaths = [
  'scripts/running-balance-parity/cases.mjs',
  'scripts/running-balance-parity/runner.template',
  'scripts/parity/lib/oracle-pin.mjs',
  'scripts/parity/lib/fixture-diff.mjs',
  'scripts/parity/lib/oracle-scratch.mjs',
];
const COLUMN_IDS = ['date', 'account', 'payee', 'notes', 'group', 'category', 'payment', 'deposit', 'balance', 'cleared'];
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

const planned = [
  ...BALANCE_CASES.map(item => ({ ...item, kind: 'balance', id: `balance-${item.id}` })),
  ...PARSE_CASES.map(item => ({ ...item, kind: 'parse', id: `parse-${item.id}` })),
  ...PREFERENCE_CASES.map(item => ({ ...item, kind: 'preference', id: `preference-${item.id}` })),
];
const fixture = manifest.fixtures?.[0];
const expectedFixturePath = relative(repositoryRoot, join(fixtureDirectory, contractName));
if (manifest.fixtures?.length !== 1 || fixture.path !== expectedFixturePath) note(`manifest fixture entry is not ${expectedFixturePath}`);
if (fixture?.sha256 !== sha256(contractBytes)) note('contract bytes do not match the manifest fixture hash');
if (!sameJSON(fixture?.caseIDs, planned.map(item => item.id))) note('manifest case IDs do not match cases.mjs in order');
if (new Set(planned.map(item => item.id)).size !== planned.length) note('cases.mjs case IDs are not unique');

if (contract.schemaVersion !== SCHEMA_VERSION) note(`contract schemaVersion is ${contract.schemaVersion}`);
if (contract.syntheticData?.only !== true || contract.syntheticData?.accountID !== ACCOUNT_ID) {
  note('contract is not marked synthetic-only for the planned account');
}

const isInteger = value => Number.isSafeInteger(value);
const savedIDs = saves => (saves ?? []).map(pair => pair[0]);
const viewKey = `transaction-table-columns-${ACCOUNT_ID}`;
const legacyKey = `show-balances-${ACCOUNT_ID}`;

function checkBalance(record, item, where) {
  for (const field of ['preference', 'startingBalance', 'search', 'loadMore', 'description']) {
    if (!sameJSON(record[field], item[field])) note(`${where}: ${field} differs from cases.mjs`);
  }
  if (!sameJSON(record.transactions, item.transactions)) note(`${where}: transactions differ from cases.mjs`);
  const ids = new Set(item.transactions.map(row => row.id));
  const children = new Set(item.transactions.filter(row => row.is_child).map(row => row.id));
  if (!Array.isArray(record.displayed) || !record.displayed.every(id => ids.has(id))) note(`${where}: displayed rows are not from the case`);
  if (!Array.isArray(record.balances) || !record.balances.every(pair => ids.has(pair[0]) && isInteger(pair[1]))) {
    note(`${where}: balances are not id and integer pairs`);
  }
  if (!Array.isArray(record.requests) || record.requests.length === 0) note(`${where}: no page was requested`);
  // The author's intent: balances exist exactly when the preference is "true" and nothing is searched.
  const wantsShown = item.preference === 'true' && !item.search;
  if (record.shown !== wantsShown) note(`${where}: page shows balances ${record.shown}, expected ${wantsShown}`);
  if (!wantsShown && record.balances.length > 0) note(`${where}: balances recorded while hidden`);
  if (wantsShown) {
    const shown = new Set(record.displayed.filter(id => !children.has(id)));
    if (!sameJSON(record.balances.map(pair => pair[0]), record.displayed.filter(id => shown.has(id)))) {
      note(`${where}: balances do not follow the listed top-level rows`);
    }
    const first = record.balances[0];
    if (first && first[1] !== (item.startingBalance ?? 0)) note(`${where}: the first row does not carry the starting balance`);
  }
}

function checkParse(record, item, where) {
  const raw = record.byteOrderMark ? `\uFEFF${record.raw}` : record.raw;
  if ((raw ?? null) !== (item.raw ?? null)) note(`${where}: raw differs from cases.mjs`);
  if (record.description !== item.description) note(`${where}: description differs from cases.mjs`);
  const ids = (record.columns ?? []).map(column => column.id);
  if (!sameJSON([...ids].sort(), [...COLUMN_IDS].sort())) note(`${where}: the parsed layout does not hold every column once`);
  if (!(record.columns ?? []).every(column => typeof column.hidden === 'boolean')) note(`${where}: a hidden flag is not a boolean`);
  if (record.columns?.find(column => column.id === 'date')?.hidden !== false) note(`${where}: the date column is hidden`);
  const payment = record.columns?.find(column => column.id === 'payment');
  const deposit = record.columns?.find(column => column.id === 'deposit');
  if (payment?.hidden && deposit?.hidden) note(`${where}: both amount columns are hidden`);
}

function checkPreference(record, item, where) {
  if (!sameJSON(record.stored, item.stored)) note(`${where}: stored preferences differ from cases.mjs`);
  if (record.description !== item.description) note(`${where}: description differs from cases.mjs`);
  for (const client of ['desktop', 'mobile']) {
    const side = record[client];
    if (typeof side?.showBalances !== 'boolean' || typeof side?.toggledToShown !== 'boolean') note(`${where}: ${client} flags are not booleans`);
    if (!Array.isArray(side?.saves) || side.saves.length !== 1) note(`${where}: ${client} did not save exactly one preference`);
    if (side?.toggledToShown !== !side?.showBalances) note(`${where}: ${client} toggle did not flip what it read`);
  }
  if (!sameJSON(savedIDs(record.desktop?.saves), [viewKey])) note(`${where}: desktop did not save its view layout`);
  if (!sameJSON(savedIDs(record.mobile?.saves), [legacyKey])) note(`${where}: mobile did not save show-balances`);
  const mobileSaved = record.mobile?.saves?.[0]?.[1];
  if (mobileSaved !== (record.mobile?.toggledToShown ? 'true' : 'false')) note(`${where}: mobile saved ${mobileSaved}`);
  const layout = JSON.parse(record.desktop?.saves?.[0]?.[1] ?? 'null');
  if (layout?.find(column => column.id === 'balance')?.hidden === record.desktop?.toggledToShown) {
    note(`${where}: desktop saved a layout whose balance column is not ${record.desktop?.toggledToShown ? 'shown' : 'hidden'}`);
  }
}

if (!Array.isArray(contract.cases) || contract.cases.length !== planned.length) {
  note(`contract has ${contract.cases?.length} cases, cases.mjs has ${planned.length}`);
} else {
  contract.cases.forEach((record, index) => {
    const item = planned[index];
    if (record.id !== item.id || record.kind !== item.kind) {
      note(`case ${index} is ${record.id}, cases.mjs says ${item.id}`);
      return;
    }
    ({ balance: checkBalance, parse: checkParse, preference: checkPreference })[item.kind](record, item, item.id);
  });
}

if (failures.length > 0) {
  for (const failure of failures) console.error(`running balance verify: ${failure}`);
  console.error(`running balance verify failed: ${failures.length} problem(s).`);
  process.exit(1);
}
const counts = kind => contract.cases.filter(record => record.kind === kind).length;
console.log(`Running balance fixture verified: ${contract.cases.length} cases (${counts('balance')} balance, ${counts('parse')} parse, ${counts('preference')} preference).`);
