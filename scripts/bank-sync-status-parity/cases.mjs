// The plan for the bank sync status fixture: which provider answers and failures are run through
// Actual's handlers, and which stored statuses are read back. Pure data, no expectations (the
// oracle's records are the expectations). The runner is oracle-runner.template; README.md has the
// shape of a case.

export const TIME_ZONE = 'America/New_York';
export const TODAY = '2026-10-15';
// last_sync every linked account starts with; a record says whether a step kept or replaced it.
export const SEEDED_LAST_SYNC = '1000';

// ------------------------------------------------------------------ world

export const ACCOUNTS = {
  sfinA: { id: 'acct-sfin-a', remoteID: 'remote-sfin-a', source: 'simpleFin' },
  sfinB: { id: 'acct-sfin-b', remoteID: 'remote-sfin-b', source: 'simpleFin' },
  ebA: { id: 'acct-eb-a', remoteID: 'remote-eb-a', source: 'enableBanking' },
  plain: { id: 'acct-plain', remoteID: null, source: null },
  gc: { id: 'acct-gc', remoteID: 'remote-gc', source: 'goCardless' },
  pluggy: { id: 'acct-pluggy', remoteID: 'remote-pluggy', source: 'pluggyai' },
  akahu: { id: 'acct-akahu', remoteID: 'remote-akahu', source: 'akahu' },
};

// An account as a case seeds it. `status` is the stored bank_sync_status (null for never synced).
const account = (key, status = null) => ({ ...ACCOUNTS[key], status, linked: ACCOUNTS[key].source !== null });

// ------------------------------------------------------------------ provider answers

// What a provider answers with nothing new: a download with no rows.
const DOWNLOAD = { transactions: { all: [], booked: [], pending: [] }, balances: [], startingBalance: 0 };
const error = (type, code) => ({ error_type: type, error_code: code });

// SimpleFIN `/simplefin/transactions` for one or two accounts. `perAccount` maps an account key to
// 'ok', 'absent' (no entry, no error), 'no-rows' (an entry without transactions) or
// { errors: [[type, code]...], rows: true|false }.
function simplefin(perAccount) {
  const answer = { errors: {} };
  for (const [key, spec] of Object.entries(perAccount)) {
    const remote = ACCOUNTS[key].remoteID;
    if (spec === 'ok') answer[remote] = DOWNLOAD;
    else if (spec === 'no-rows') answer[remote] = { balances: [], startingBalance: 0 };
    else if (spec !== 'absent') {
      if (spec.rows) answer[remote] = DOWNLOAD;
      answer.errors[remote] = spec.errors.map(([type, code]) => error(type, code));
    }
  }
  return answer;
}

// A request that throws in loot-core's post (the shapes `post` throws for a failed transfer) and the
// failure Actualist's client reports for the same one.
export const FAILURES = {
  timeout: { postError: 'network-failure', actualist: 'timeout' },
  offline: { postError: 'network-failure', actualist: 'offline' },
  'http-500': { postError: 'internal', actualist: 'http500' },
  'http-401': { postError: 'unauthorized', actualist: 'http401' },
  'parse-json': { postError: 'parse-json', actualist: 'decoding' },
  rejected: { postError: 'some-reason', actualist: 'rejected' },
};

const sync = fields => ({ op: 'sync', ...fields });
const sfinSync = perAccount => sync({ response: simplefin(perAccount) });
const sfinWhole = (type, code) => sync({ response: error(type, code) });
const sfinFailure = name => sync({ failure: FAILURES[name] });
const ebSync = response => sync({ answers: { [ACCOUNTS.ebA.id]: { response } } });
const ebOk = () => ebSync(DOWNLOAD);
const ebError = (type, code) => ebSync(error(type, code));
const ebFailure = name => sync({ answers: { [ACCOUNTS.ebA.id]: { failure: FAILURES[name] } } });

// ------------------------------------------------------------------ mapping cases

// Every (error_type, error_code) pair the status mapping has a rule for, a pair that matches only
// by its type or only by its code, and codes with no rule. Slugs name the pair.
export const PAIRS = [
  ['login-required', 'ITEM_ERROR', 'ITEM_LOGIN_REQUIRED'],
  ['login-required-other-type', 'INVALID_INPUT', 'ITEM_LOGIN_REQUIRED'],
  ['invalid-token', 'INVALID_INPUT', 'INVALID_ACCESS_TOKEN'],
  ['invalid-token-other-type', 'ITEM_ERROR', 'INVALID_ACCESS_TOKEN'],
  ['invalid-token-type-and-code', 'INVALID_ACCESS_TOKEN', 'INVALID_ACCESS_TOKEN'],
  ['invalid-token-type-only', 'INVALID_ACCESS_TOKEN', 'SOMETHING_ELSE'],
  ['unauthorized-code', 'INVALID_INPUT', 'UNAUTHORIZED'],
  ['invalid-credentials-code', 'INVALID_INPUT', 'INVALID_CREDENTIALS'],
  ['needs-attention', 'ACCOUNT_NEEDS_ATTENTION', 'ACCOUNT_NEEDS_ATTENTION'],
  ['needs-attention-code-only', 'ITEM_ERROR', 'ACCOUNT_NEEDS_ATTENTION'],
  ['needs-attention-type-only', 'ACCOUNT_NEEDS_ATTENTION', 'SOMETHING_ELSE'],
  ['rate-limit', 'RATE_LIMIT_EXCEEDED', 'RATE_LIMIT_EXCEEDED'],
  ['rate-limit-code-only', 'ITEM_ERROR', 'RATE_LIMIT_EXCEEDED'],
  ['rate-limit-type-only', 'RATE_LIMIT_EXCEEDED', 'TOO_MANY_REQUESTS'],
  ['timed-out', 'TIMED_OUT', 'TIMED_OUT'],
  ['timed-out-code-only', 'ITEM_ERROR', 'TIMED_OUT'],
  ['timed-out-type-only', 'TIMED_OUT', 'SOMETHING_ELSE'],
  ['server-down', 'SERVER_DOWN', 'SERVER_DOWN'],
  ['server-down-code-only', 'ITEM_ERROR', 'SERVER_DOWN'],
  ['account-missing', 'ACCOUNT_MISSING', 'ACCOUNT_MISSING'],
  ['account-missing-code-only', 'ITEM_ERROR', 'ACCOUNT_MISSING'],
  ['account-missing-type-only', 'ACCOUNT_MISSING', 'SOMETHING_ELSE'],
  ['not-configured', 'NOT_CONFIGURED', 'NOT_CONFIGURED'],
  ['not-configured-code-only', 'ITEM_ERROR', 'NOT_CONFIGURED'],
  ['not-configured-type-only', 'NOT_CONFIGURED', 'SOMETHING_ELSE'],
  ['gocardless-not-configured', 'GOCARDLESS_NOT_CONFIGURED', 'GOCARDLESS_NOT_CONFIGURED'],
  ['gocardless-not-configured-code-only', 'ITEM_ERROR', 'GOCARDLESS_NOT_CONFIGURED'],
  ['gocardless-not-configured-type-only', 'GOCARDLESS_NOT_CONFIGURED', 'SOMETHING_ELSE'],
  ['nordigen-error', 'INVALID_INPUT', 'NORDIGEN_ERROR'],
  ['account-locked', 'ITEM_ERROR', 'ACCOUNT_LOCKED'],
  ['internal-error', 'INTERNAL_ERROR', 'INTERNAL_ERROR'],
  ['invalid-input', 'INVALID_INPUT', 'INVALID_INPUT'],
  ['not-found', 'INVALID_INPUT', 'NOT_FOUND'],
  ['unknown', 'WHATEVER', 'WHATEVER_CODE'],
  ['lowercase-timed-out', 'timed_out', 'timed_out'],
  ['lowercase-login-required', 'item_error', 'item_login_required'],
  ['lowercase-rate-limit', 'rate_limit_exceeded', 'rate_limit_exceeded'],
];

// ------------------------------------------------------------------ lifecycle cases

function ledgerDownload(amount, payeeName, transactionId) {
  const row = {
    date: '2026-10-10', transactionAmount: { amount: amount.toFixed(2), currency: 'USD' },
    payeeName, transactionId, booked: true, postedDate: '2026-10-10',
  };
  return {
    transactions: { all: [row], booked: [row], pending: [] }, startingBalance: 10000 + amount * 100,
    balances: [{ balanceType: 'expected', balanceAmount: { amount: (100 + amount).toFixed(2), currency: 'USD' } }],
  };
}

function lifecycleCases() {
  const cases = [];
  const add = (id, description, accounts, steps, extra = {}) => cases.push({ id, description, accounts, steps, tags: ['lifecycle'], ...extra });
  const sfin = status => [account('sfinA', status)];
  const eb = status => [account('ebA', status)];

  for (const reversed of [false, true]) {
    const accounts = [account('sfinA'), account('sfinB')].map(item => ({ ...item, transfer: true }));
    if (reversed) accounts.reverse();
    const response = Object.fromEntries(accounts.map(item => [item.remoteID, item.id === ACCOUNTS.sfinA.id
      ? ledgerDownload(-25, 'Westbound', 'debit') : ledgerDownload(25, 'Incoming ACH', 'credit')]));
    add(reversed ? 'batch-destination-first' : 'batch-source-first', 'both sides of a transfer',
      accounts, [sync({ response }), sync({ response })]);
  }

  // Only a row dated after today. The replay reads the real clock, so the date stays far ahead of it.
  const ahead = (balance, transactionId, payeeName) => {
    const row = {
      date: '2099-01-05', transactionAmount: { amount: '25.00', currency: 'USD' },
      payeeName, transactionId, booked: true, postedDate: '2099-01-05',
    };
    return {
      transactions: { all: [row], booked: [row], pending: [] }, startingBalance: balance * 100,
      balances: [{ balanceType: 'CLAV', balanceAmount: { amount: balance.toFixed(2), currency: 'USD' } }],
    };
  };
  const repeated = (key, step) => [[{ ...account(key), transfer: true, first: true }], [step, step]];
  add('first-sync-future-only', 'an empty account whose bank sends the same future-dated row twice',
    ...repeated('sfinA', sync({ response: { [ACCOUNTS.sfinA.remoteID]: ahead(125, 'ahead', 'Scheduled Credit') } })));
  add('first-sync-future-only-zero', 'the same with nothing to open, from a server that sends no ID or payee',
    ...repeated('ebA', ebSync(ahead(25, '', ''))));

  for (const state of ['deleted', 'closed']) {
    const response = { [ACCOUNTS.sfinA.remoteID]: ledgerDownload(-25, 'Westbound', 'debit') };
    add('transfer-' + state, 'rule points to a ' + state + ' destination',
      [{ ...account('sfinA'), transfer: true }, { ...account('plain'), id: ACCOUNTS.sfinB.id, state }],
      [sync({ response })]);
  }

  for (const first of [false, true]) {
    const response = { [ACCOUNTS.sfinA.remoteID]: ledgerDownload(-25, 'Purchase', 'purchase') };
    add(first ? 'investment-first' : 'investment-established', 'transaction imports disabled',
      [{ ...account('sfinA', 'failed'), investment: true, first }], [sync({ response })]);
  }

  add('life-sfin-fail-then-ok', 'a SimpleFIN failure is cleared by the next good download, which stamps last_sync',
    sfin(null), [sfinSync({ sfinA: { errors: [['RATE_LIMIT_EXCEEDED', 'RATE_LIMIT_EXCEEDED']] } }), sfinSync({ sfinA: 'ok' })]);
  add('life-eb-fail-then-ok', 'an Enable Banking failure is cleared by the next good download',
    eb(null), [ebError('ITEM_ERROR', 'ITEM_LOGIN_REQUIRED'), ebOk()]);
  add('life-sfin-ok-then-fail', 'a failure after a good download replaces ok and keeps last_sync',
    sfin('ok'), [sfinSync({ sfinA: { errors: [['TIMED_OUT', 'TIMED_OUT']] } })]);
  add('life-sfin-fail-twice-same', 'the same SimpleFIN failure twice stores it once',
    sfin(null), [sfinSync({ sfinA: { errors: [['RATE_LIMIT_EXCEEDED', 'RATE_LIMIT_EXCEEDED']] } }), sfinSync({ sfinA: { errors: [['RATE_LIMIT_EXCEEDED', 'RATE_LIMIT_EXCEEDED']] } })]);
  add('life-sfin-fail-twice-different', 'a second SimpleFIN failure with another code replaces the first',
    sfin(null), [sfinSync({ sfinA: { errors: [['RATE_LIMIT_EXCEEDED', 'RATE_LIMIT_EXCEEDED']] } }), sfinSync({ sfinA: { errors: [['ACCOUNT_NEEDS_ATTENTION', 'ACCOUNT_NEEDS_ATTENTION']] } })]);
  add('life-sfin-fail-ordinary-then-reauth', 'a generic SimpleFIN failure followed by a login failure ends reauth-required',
    sfin(null), [sfinSync({ sfinA: { errors: [['INVALID_INPUT', 'NOT_FOUND']] } }), sfinSync({ sfinA: { errors: [['INVALID_INPUT', 'INVALID_ACCESS_TOKEN']] } })]);
  add('life-eb-fail-twice-different', 'a second Enable Banking failure with another code replaces the first',
    eb(null), [ebError('ITEM_ERROR', 'ITEM_LOGIN_REQUIRED'), ebError('RATE_LIMIT_EXCEEDED', 'RATE_LIMIT_EXCEEDED')]);
  add('life-eb-ok-fail-ok', 'good, failed, good again on Enable Banking',
    eb(null), [ebOk(), ebError('INVALID_INPUT', 'NORDIGEN_ERROR'), ebOk()]);
  for (const status of ['reauth-required', 'attention-required', 'timed-out', 'server-down', 'account-missing', 'not-configured']) {
    add(`life-sfin-stored-${status}-then-ok`, `a stored ${status} is cleared by a good SimpleFIN download`, sfin(status), [sfinSync({ sfinA: 'ok' })]);
  }
  add('life-eb-stored-reauth-then-ok', 'a stored reauth-required is cleared by a good Enable Banking download', eb('reauth-required'), [ebOk()]);
  add('life-sfin-stored-unknown-then-ok', 'a status Actual never writes is replaced by a good download', sfin('quantum-flux'), [sfinSync({ sfinA: 'ok' })]);
  add('life-sfin-stored-unknown-then-fail', 'a status Actual never writes is replaced by a failure', sfin('quantum-flux'), [sfinSync({ sfinA: { errors: [['RATE_LIMIT_EXCEEDED', 'RATE_LIMIT_EXCEEDED']] } })]);
  add('life-sfin-stored-pending-then-ok', 'a stored pending is replaced by a good download', sfin('pending'), [sfinSync({ sfinA: 'ok' })]);
  add('life-sfin-stored-sync-requested-then-fail', 'a stored sync-requested is replaced by a failure', sfin('sync-requested'), [sfinSync({ sfinA: { errors: [['TIMED_OUT', 'TIMED_OUT']] } })]);
  add('life-sfin-stored-empty-then-ok', 'an empty stored status is replaced by a good download', sfin(''), [sfinSync({ sfinA: 'ok' })]);

  add('life-batch-one-fails', 'two SimpleFIN accounts in one request: only the failing one is marked',
    [account('sfinA'), account('sfinB')], [sfinSync({ sfinA: { errors: [['RATE_LIMIT_EXCEEDED', 'RATE_LIMIT_EXCEEDED']] }, sfinB: 'ok' })]);
  add('life-batch-whole-failure', 'a failure of the whole SimpleFIN request marks every SimpleFIN account',
    [account('sfinA', 'ok'), account('sfinB', 'ok')], [sfinWhole('INVALID_ACCESS_TOKEN', 'INVALID_ACCESS_TOKEN')]);
  add('life-batch-whole-failure-then-ok', 'a whole-request failure is cleared on both accounts by the next good request',
    [account('sfinA'), account('sfinB')], [sfinWhole('INVALID_ACCESS_TOKEN', 'INVALID_ACCESS_TOKEN'), sfinSync({ sfinA: 'ok', sfinB: 'ok' })]);
  add('life-batch-both-fail-differently', 'each account keeps the status of its own error',
    [account('sfinA'), account('sfinB')], [sfinSync({ sfinA: { errors: [['ACCOUNT_NEEDS_ATTENTION', 'ACCOUNT_NEEDS_ATTENTION']] }, sfinB: { errors: [['TIMED_OUT', 'TIMED_OUT']] } })]);
  add('life-batch-first-error-wins', 'with two errors listed for an account the first decides',
    sfin(null), [sfinSync({ sfinA: { errors: [['ACCOUNT_NEEDS_ATTENTION', 'ACCOUNT_NEEDS_ATTENTION'], ['TIMED_OUT', 'TIMED_OUT']] } })]);
  add('life-sfin-error-with-rows', 'a per-account error beside a download with rows still fails the account',
    sfin(null), [sfinSync({ sfinA: { rows: true, errors: [['ACCOUNT_NEEDS_ATTENTION', 'ACCOUNT_NEEDS_ATTENTION']] } })]);
  add('life-sfin-account-absent', 'an account the bridge did not answer for is account-missing',
    sfin(null), [sfinSync({ sfinA: 'absent' })]);
  add('life-sfin-account-absent-then-ok', 'account-missing is cleared when the account comes back',
    sfin(null), [sfinSync({ sfinA: 'absent' }), sfinSync({ sfinA: 'ok' })]);
  add('life-sfin-entry-without-rows', 'an entry with no transactions list is account-missing',
    sfin(null), [sfinSync({ sfinA: 'no-rows' })]);
  add('life-sfin-no-data', 'an empty answer stores failed',
    sfin(null), [sync({ response: {} })]);
  add('life-sfin-no-data-then-ok', 'a failed empty answer is cleared by the next good one',
    sfin(null), [sync({ response: {} }), sfinSync({ sfinA: 'ok' })]);
  add('life-sfin-failure-then-ok', 'a request that threw is cleared by the next good request',
    sfin(null), [sfinFailure('timeout'), sfinSync({ sfinA: 'ok' })]);
  add('life-eb-failure-then-ok', 'an Enable Banking request that threw is cleared by the next good one',
    eb(null), [ebFailure('timeout'), ebOk()]);
  add('life-eb-error-type-only', 'an Enable Banking answer with an error type and no code is a download',
    eb('failed'), [ebSync({ ...DOWNLOAD, error_type: 'ITEM_ERROR' })]);
  add('life-eb-empty-error-code', 'an Enable Banking answer with an empty error code is a download',
    eb('failed'), [ebSync({ ...DOWNLOAD, error_code: '', error_type: 'ITEM_ERROR' })]);
  add('life-eb-empty-error-code-without-rows', 'an empty error code does not make an incomplete Enable Banking reply successful',
    eb('ok'), [ebError('ITEM_ERROR', '')]);
  add('life-sfin-error-type-only', 'a SimpleFIN error entry with a type and no code is not an error',
    sfin('failed'), [sync({ response: { ...simplefin({ sfinA: 'ok' }), errors: { [ACCOUNTS.sfinA.remoteID]: [{ error_type: 'ITEM_ERROR' }] } } })]);
  add('life-sfin-empty-error-code', 'a SimpleFIN error entry with an empty code is not an error',
    sfin('failed'), [sync({ response: { ...simplefin({ sfinA: 'ok' }), errors: { [ACCOUNTS.sfinA.remoteID]: [error('ITEM_ERROR', '')] } } })]);
  add('life-sfin-empty-error-code-without-rows', 'an empty per-account error code does not make a missing collection successful',
    sfin('ok'), [sfinSync({ sfinA: { errors: [['ITEM_ERROR', '']] } })]);
  add('life-sfin-null-entry-with-good-peer', 'a null entry is missing; another account can still download',
    [account('sfinA', 'ok'), account('sfinB', 'failed')],
    [sync({ response: { [ACCOUNTS.sfinA.remoteID]: null, [ACCOUNTS.sfinB.remoteID]: DOWNLOAD } })]);

  const booked = { booked: true, date: '2026-10-10', transactionAmount: { amount: '-4.00', currency: 'USD' } };
  const good = { ...booked, transactionId: 'good', payeeName: 'Synthetic Market' };
  const mixed = [good, { ...booked, transactionId: 'missing-payee' }];
  const peer = [{ ...good, transactionId: 'peer' }];
  const unreadable = { ...DOWNLOAD, transactions: { all: mixed, booked: mixed, pending: [] } };
  add('life-sfin-unreadable-row-with-good-peer', 'a missing payee beside a valid row fails only its SimpleFIN account',
    [account('sfinA', 'ok'), account('sfinB', 'failed')],
    [sync({ response: {
      [ACCOUNTS.sfinA.remoteID]: unreadable,
      [ACCOUNTS.sfinB.remoteID]: { ...DOWNLOAD, transactions: { all: peer, booked: peer, pending: [] } },
    } })]);
  add('life-eb-unreadable-row', 'an Enable Banking download with a missing payee beside a valid row',
    eb('ok'), [ebSync(unreadable)]);

  add('life-sfin-unlinked-untouched', 'an account without a link is not synced and keeps its stored status',
    [account('sfinA'), { ...account('plain', 'failed'), linked: false }], [sfinSync({ sfinA: 'ok' })]);
  add('life-eb-unlinked-untouched', 'a sync of an unlinked account changes nothing',
    [account('ebA'), { ...account('plain', 'failed'), linked: false }], [sync({ answers: { [ACCOUNTS.ebA.id]: { response: DOWNLOAD } } })]);
  add('life-sfin-unlink-after-failure', 'unlinking a failed account clears its status',
    sfin('failed'), [{ op: 'unlink', account: ACCOUNTS.sfinA.id }]);
  add('life-sfin-sync-after-unlink', 'an account unlinked after a failure is not synced again',
    sfin('failed'), [{ op: 'unlink', account: ACCOUNTS.sfinA.id }, sfinSync({ sfinA: 'ok' })]);

  const relink = (answerKind) => ({
    op: 'relink',
    account: ACCOUNTS.sfinA.id,
    remote: { account_id: 'remote-sfin-new', name: 'Synthetic Relinked', institution: 'Synthetic Bank', orgDomain: 'bank.example' },
    ...(answerKind === 'ok' ? { response: DOWNLOAD } : { failure: FAILURES.timeout }),
  });
  for (const status of ['failed', 'reauth-required', 'attention-required']) {
    add(`life-sfin-relink-after-${status}`, `relinking an account that stored ${status}`, sfin(status), [relink('ok')]);
  }
  add('life-sfin-relink-download-fails', 'a relink whose first download fails leaves the stored status', sfin('reauth-required'), [relink('fail')]);
  return cases;
}

// ------------------------------------------------------------------ display cases

// A stored status read by the desktop client (isAccountFailedSync, getFailedSyncError) and by
// Actualist's account row and Bank Sync screen.
export const DISPLAY_STATUSES = [
  null, 'ok', 'pending', 'sync-requested', 'failed', 'reauth-required', 'attention-required', 'rate-limit-exceeded',
  'timed-out', 'server-down', 'account-missing', 'not-configured', 'quantum-flux', '',
];
const DISPLAY_SOURCES = {
  'reauth-required': ['simpleFin', 'enableBanking', 'goCardless'],
  'not-configured': ['simpleFin', 'enableBanking', 'goCardless'],
};

function displayCases() {
  const cases = [];
  for (const status of DISPLAY_STATUSES) {
    for (const source of DISPLAY_SOURCES[status] ?? ['simpleFin']) {
      const name = status === null ? 'null' : status === '' ? 'empty' : status;
      const suffix = DISPLAY_SOURCES[status] ? `-${source}` : '';
      cases.push({
        id: `display-${name}${suffix}`,
        description: `the stored status ${JSON.stringify(status)} on a ${source} account`,
        kind: 'display', status, source, linked: true, tags: ['display'],
      });
    }
  }
  cases.push({
    id: 'display-failed-unlinked',
    description: 'a stored failure on an account without a link',
    kind: 'display', status: 'failed', source: null, linked: false, tags: ['display'],
  });
  return cases;
}

// ------------------------------------------------------------------ oracle-only

// Providers Actualist cannot sync: only Actual's own writes are recorded.
export const ORACLE_ONLY = {
  'oo-gocardless-login-required': 'Actualist has no GoCardless download path',
  'oo-gocardless-not-configured': 'Actualist has no GoCardless download path',
  'oo-pluggyai-rate-limit': 'Actualist has no Pluggy.ai download path',
  'oo-pluggyai-connection-error': 'Actualist has no Pluggy.ai download path',
  'oo-akahu-needs-attention': 'Actualist has no Akahu download path',
  'oo-gocardless-ok-after-failure': 'Actualist has no GoCardless download path',
};

function oracleOnlyCases() {
  const oo = (id, description, key, steps) => ({
    id, description, accounts: [account(key)], steps, tags: ['oracle-only'], oracleOnly: ORACLE_ONLY[id],
  });
  const other = (key, response) => sync({ answers: { [ACCOUNTS[key].id]: { response } } });
  return [
    oo('oo-gocardless-login-required', 'GoCardless login required', 'gc', [other('gc', error('ITEM_ERROR', 'ITEM_LOGIN_REQUIRED'))]),
    oo('oo-gocardless-not-configured', 'GoCardless not configured on the server', 'gc', [other('gc', error('GOCARDLESS_NOT_CONFIGURED', 'GOCARDLESS_NOT_CONFIGURED'))]),
    oo('oo-pluggyai-rate-limit', 'Pluggy.ai rate limit', 'pluggy', [other('pluggy', error('RATE_LIMIT_EXCEEDED', 'RATE_LIMIT_EXCEEDED'))]),
    oo('oo-pluggyai-connection-error', 'Pluggy.ai answers with an error string', 'pluggy', [other('pluggy', { error: 'connection refused' })]),
    oo('oo-akahu-needs-attention', 'Akahu account needs attention', 'akahu', [other('akahu', error('ACCOUNT_NEEDS_ATTENTION', 'ACCOUNT_NEEDS_ATTENTION'))]),
    oo('oo-gocardless-ok-after-failure', 'a GoCardless failure cleared by a download', 'gc', [
      other('gc', error('ITEM_ERROR', 'ITEM_LOGIN_REQUIRED')),
      other('gc', { transactions: { all: [] }, balances: [], startingBalance: 0 }),
    ]),
  ];
}

// ------------------------------------------------------------------ plan

function mappingCases() {
  const cases = [];
  for (const [slug, type, code] of PAIRS) {
    cases.push({
      id: `map-sfin-account-${slug}`, description: `SimpleFIN per-account error ${type}/${code}`,
      accounts: [account('sfinA')], steps: [sfinSync({ sfinA: { errors: [[type, code]] } })], tags: ['mapping', 'simplefin'],
    });
    cases.push({
      id: `map-sfin-whole-${slug}`, description: `SimpleFIN whole-request error ${type}/${code}`,
      accounts: [account('sfinA')], steps: [sfinWhole(type, code)], tags: ['mapping', 'simplefin'],
    });
    cases.push({
      id: `map-eb-${slug}`, description: `Enable Banking error ${type}/${code}`,
      accounts: [account('ebA')], steps: [ebError(type, code)], tags: ['mapping', 'enablebanking'],
    });
  }
  for (const name of Object.keys(FAILURES)) {
    cases.push({
      id: `map-sfin-throw-${name}`, description: `SimpleFIN request fails (${name})`,
      accounts: [account('sfinA')], steps: [sfinFailure(name)], tags: ['mapping', 'simplefin'],
    });
    cases.push({
      id: `map-eb-throw-${name}`, description: `Enable Banking request fails (${name})`,
      accounts: [account('ebA')], steps: [ebFailure(name)], tags: ['mapping', 'enablebanking'],
    });
  }
  return cases;
}

export function buildPlan() {
  const syncCases = [...mappingCases(), ...lifecycleCases(), ...oracleOnlyCases()].map(planned => ({
    kind: 'sync', oracleOnly: null, source: 'named', ...planned,
  }));
  const cases = [...syncCases, ...displayCases().map(planned => ({ oracleOnly: null, source: 'named', ...planned }))];
  return { today: TODAY, seededLastSync: SEEDED_LAST_SYNC, cases };
}

export function allCaseIDs() {
  return buildPlan().cases.map(planned => planned.id);
}

export function oracleOnlyEntries(plan) {
  return plan.cases.filter(planned => planned.oracleOnly).map(planned => ({ id: planned.id, reason: planned.oracleOnly }));
}

// Structural checks the generator and verify.mjs run on a record: the oracle answered what was planned.
export function expectationFailures(record, planned) {
  const failures = [];
  if (record.kind !== planned.kind) failures.push(`kind ${record.kind}, planned ${planned.kind}`);
  if (planned.kind === 'display') {
    if (typeof record.failed !== 'boolean') failures.push('display record has no failed flag');
    if (typeof record.reason?.type !== 'string' || typeof record.reason?.code !== 'string') failures.push('display record has no reason');
    return failures;
  }
  if (!Array.isArray(record.results) || record.results.length !== planned.steps.length) {
    failures.push('results do not match steps');
    return failures;
  }
  for (const [index, result] of record.results.entries()) {
    for (const item of planned.accounts) {
      if (!(item.id in (result.status ?? {}))) failures.push(`step ${index}: no status for ${item.id}`);
      if (!['stamped', 'kept'].includes(result.lastSync?.[item.id])) failures.push(`step ${index}: no last_sync for ${item.id}`);
    }
    if (result.threw !== null && typeof result.threw !== 'string') failures.push(`step ${index}: threw is malformed`);
  }
  return failures;
}
