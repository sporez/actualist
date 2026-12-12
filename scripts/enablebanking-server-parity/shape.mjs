// Names, pinned sources and the author's structural expectations shared by
// generate.mjs and verify.mjs. The expectations check what kind of answer a
// scenario produced (an envelope with transactions, an error envelope, a
// non-JSON 404); they never state a value the server computes.
import { buildScenarios } from './scenarios.mjs';

export const contractName = 'enablebanking-server-contract.json';
export const manifestName = 'enablebanking-server-manifest.json';
export const helperPaths = [
  'scripts/enablebanking-server-parity/scenarios.mjs',
  'scripts/enablebanking-server-parity/shape.mjs',
  'scripts/enablebanking-server-parity/oracle-runner.template',
  'scripts/parity/lib/oracle-pin.mjs',
  'scripts/parity/lib/fixture-diff.mjs',
];

// The upstream files whose behavior the fixture records.
export const sourceHashes = {
  'packages/sync-server/src/util/validate-budget-session.ts':
    'b7e3555788606124a454fbb183991c115cd8ec0bae128459af7ec6809ec5b8ba',
  'packages/sync-server/src/app-enablebanking/app-enablebanking.ts':
    '6fd7f94b7130624d01b990535bcfbd53ad55bba7c1334934f19fff8f12b050fa',
  'packages/sync-server/src/app-enablebanking/services/enablebanking-service.ts':
    '99fe7b74ae60ecc9d1cb03925431fbe01356da0b9efbd5f0569edab26242c5a5',
  'packages/sync-server/src/app-enablebanking/utils/errors.ts':
    '943edb7aba6446b3bd7abb6b8ec4713ed952426f364db686b498b4ed0e211914',
  'packages/sync-server/src/app-gocardless/util/handle-error.ts':
    '0f6a6428c65a15244ddc66ab0aac97731871ad5ea7f5e91263ce8a56813391cd',
  'packages/sync-server/src/util/ssrf.ts':
    '0e88269ff122bcbde01b16778fcb36752482b06add77813d58d0f0f34712f6e6',
};

const ERROR_SCENARIOS = new Set([
  'expired-session-unauthorized',
  'expired-session-closed',
  'expired-session-on-transactions',
  'rate-limited',
  'account-not-found',
  'wrong-period',
  'sandbox-revoked-session',
  'provider-error',
  'provider-timeout',
  'not-configured',
  'missing-start-date',
]);

export function expectationFailures(record) {
  const failures = [];
  const scenario = buildScenarios().find(candidate => candidate.id === record.id);
  if (!scenario) return [`no scenario ${record.id}`];
  const { status, body } = record.response ?? {};
  if (record.id === 'routes-missing') {
    if (status !== 404) failures.push(`expected Express's 404, got ${status}`);
    if (body !== null) failures.push('expected a non-JSON body');
    return failures;
  }
  if (status !== 200) failures.push(`expected HTTP 200, got ${status}`);
  if (body?.status !== 'ok') failures.push('expected status ok');
  const data = body?.data ?? {};
  if (scenario.request.path === '/status') {
    if (typeof data.configured !== 'boolean') failures.push('expected data.configured');
    return failures;
  }
  const bookedOnly = scenario.request.body.importPending === false;
  for (const call of record.providerCalls ?? []) {
    if (!/\/transactions\?/.test(call.path)) continue;
    if (call.path.includes('transaction_status=BOOK') !== bookedOnly) {
      failures.push(`expected a ${bookedOnly ? 'booked-only' : 'unfiltered'} provider query`);
    }
  }
  if (record.id.startsWith('import-pending-')) {
    const unlabelled = (data.transactions?.all ?? []).some(row => row.status === undefined);
    if (unlabelled === bookedOnly) failures.push('expected the row without a status only from an unfiltered query');
  }
  if (ERROR_SCENARIOS.has(record.id)) {
    if (typeof data.error_code !== 'string') failures.push('expected data.error_code');
    if (typeof data.error_type !== 'string') failures.push('expected data.error_type');
    if ('transactions' in data) failures.push('an error envelope carries no transactions');
  } else {
    if (!Array.isArray(data.transactions?.all)) failures.push('expected data.transactions.all');
    if (!Array.isArray(data.balances)) failures.push('expected data.balances');
    const noBalance = record.id === 'balances-empty' || record.id === 'balances-failed';
    if (noBalance && data.startingBalance !== null) failures.push('expected a null data.startingBalance');
    if (!noBalance && typeof data.startingBalance !== 'number') failures.push('expected a numeric data.startingBalance');
    if ('error_code' in data) failures.push('a download carries no error_code');
  }
  return failures;
}
