import { buildScenarios } from './scenarios.mjs';
// Names, pinned sources and the author's structural expectations shared by
// generate.mjs and verify.mjs. The expectations check what kind of answer a
// scenario produced (a download map, an error envelope, an account list, a
// status); they never state a value the server computes.
export const contractName = 'simplefin-server-contract.json';
export const manifestName = 'simplefin-server-manifest.json';
export const helperPaths = [
  'scripts/simplefin-server-parity/scenarios.mjs',
  'scripts/simplefin-server-parity/shape.mjs',
  'scripts/simplefin-server-parity/oracle-runner.template',
  'scripts/parity/lib/oracle-pin.mjs',
  'scripts/parity/lib/fixture-diff.mjs',
  'scripts/parity/lib/oracle-scratch.mjs',
];

// The upstream files whose behavior the fixture records.
export const sourceHashes = {
  'packages/sync-server/src/util/validate-budget-session.ts':
    'b7e3555788606124a454fbb183991c115cd8ec0bae128459af7ec6809ec5b8ba',
  'packages/sync-server/src/app-gocardless/utils.ts':
    '166d69ed9ae97ecb1ebabb68d3fbf57d15608d3dc935b73c8766354d50675b9c',
  'packages/sync-server/src/app-simplefin/app-simplefin.js':
    'a73ab6f28927afb2bd600e3d785e747ea63d751c073d2e031590e4731255a50e',
  'packages/sync-server/src/app-gocardless/util/handle-error.ts':
    '0f6a6428c65a15244ddc66ab0aac97731871ad5ea7f5e91263ce8a56813391cd',
  'packages/sync-server/src/util/paths.ts':
    '10164db201f27eec01883dd0ddf97eb2991fe2f46c2aa58ee0fa76edb3bf7462',
};

// Scenarios whose whole answer is an error envelope rather than data.
export const ERROR_SCENARIOS = new Set([
  'access-key-missing',
  'bridge-forbidden',
  'bridge-not-json',
  'bridge-payment-required',
  'bridge-unreachable',
  'accounts-claim-forbidden',
  'accounts-no-token',
]);

const plannedErrors = new Set(buildScenarios().filter(scenario => scenario.expectError).map(scenario => scenario.id));
// Account-list scenarios whose answer carries no list at all.
const plannedWithoutAccounts = new Set(buildScenarios().filter(scenario => scenario.expectNoAccounts).map(scenario => scenario.id));

export function expectationFailures(record) {
  const failures = [];
  const { response } = record;
  if (response.status !== 200 || response.contentType !== 'application/json') {
    return [`expected a 200 JSON answer, got ${response.status} ${response.contentType}`];
  }
  const data = response.body?.data;
  if (response.body?.status !== 'ok' || data == null) return ['expected {status: "ok", data}'];
  if (ERROR_SCENARIOS.has(record.id) || plannedErrors.has(record.id)) {
    if (typeof data.error_code !== 'string') failures.push('expected an error envelope');
  } else if (record.route === '/transactions') {
    if (typeof data.error_code === 'string') failures.push(`unexpected error ${data.error_code}`);
  } else if (record.route === '/accounts') {
    if (plannedWithoutAccounts.has(record.id)) {
      if ('accounts' in data) failures.push('expected no account list');
    } else if (!Array.isArray(data.accounts)) failures.push('expected an account list');
  } else if (typeof data.configured !== 'boolean') {
    failures.push('expected a configured flag');
  }
  return failures;
}
