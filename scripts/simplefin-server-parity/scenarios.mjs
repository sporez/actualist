// The SimpleFIN server plan: requests an Actual client sends to the server's
// /simplefin routes, the stored credentials, and the raw SimpleFIN Bridge
// answers (protocol shapes from simplefin.org). Pure data with synthetic
// values; nothing here is an expected value.
export const SCHEMA_VERSION = 1;
export const TODAY = '2026-10-15';
export const ACCESS_KEY = 'https://synthetic-user:synthetic-pass@bridge.example.com/simplefin';
export const FILE_ID = 'budget-file-1';
const SETUP_TOKEN = Buffer.from('https://bridge.example.com/simplefin/claim/synthetic').toString('base64');

const at = iso => Math.floor(Date.parse(iso) / 1000);
const org = name => ({ domain: `${name.toLowerCase().replace(/\s+/g, '-')}.example.com`, name, 'sfin-url': 'https://bridge.example.com/simplefin', id: `org-${name.toLowerCase().replace(/\s+/g, '-')}` });

function account(id, fields = {}) {
  return {
    org: org(fields.orgName ?? 'Example Bank'),
    id,
    name: fields.name ?? `Account ${id}`,
    currency: fields.currency ?? 'USD',
    balance: fields.balance ?? '1234.56',
    'available-balance': fields.balance ?? '1234.56',
    'balance-date': fields.balanceDate ?? at('2026-10-15T06:00:00Z'),
    transactions: fields.transactions ?? [],
    ...(fields.pending ? { pending: fields.pending } : {}),
    holdings: [],
  };
}

const bridge = (accounts, extra = {}) => ({ accounts: { status: 200, body: { errors: [], ...extra, accounts } } });
const transactionsRequest = (accountIds, startDates) => ({ accountId: accountIds, startDate: startDates });

// Each transactions scenario asks for every account it lists, from 2026-10-01 unless it says.
function transactions(id, description, accounts, options = {}) {
  const ids = options.accountIds ?? accounts.map(item => item.id);
  return {
    id,
    description,
    route: '/transactions',
    secrets: { accessKey: ACCESS_KEY, token: SETUP_TOKEN },
    body: transactionsRequest(ids, options.startDates ?? ids.map(() => '2026-10-01')),
    bridge: options.bridge ?? bridge(accounts, options.extra),
  };
}

export function buildScenarios() {
  return [
    transactions('booked-and-pending', 'A posted row (pending false) and a pending row (pending true, posted 0).', [
      account('acct-1', {
        transactions: [
          { id: 'tx-1', posted: at('2026-10-10T15:00:00Z'), amount: '-12.34', description: 'COFFEE SHOP 123', payee: 'Coffee Shop', memo: '', transacted_at: at('2026-10-09T20:00:00Z'), pending: false },
          { id: 'tx-2', posted: 0, amount: '-45.00', description: 'GROCERY STORE', payee: 'Grocery Store', memo: '', transacted_at: at('2026-10-14T18:30:00Z'), pending: true },
        ],
      }),
    ]),
    transactions('pending-key-absent', 'Posted rows without a pending key, as many bridges send them.', [
      account('acct-1', {
        transactions: [
          { id: 'tx-1', posted: at('2026-10-11T12:00:00Z'), amount: '-20.00', description: 'BOOKSTORE', payee: 'Bookstore', memo: '', transacted_at: at('2026-10-11T09:00:00Z') },
          { id: 'tx-2', posted: at('2026-10-12T12:00:00Z'), amount: '1500.00', description: 'PAYROLL', payee: 'Employer', memo: '' },
        ],
      }),
    ]),
    transactions('posted-zero-without-pending-key', 'A row with posted 0 and no pending key.', [
      account('acct-1', {
        transactions: [
          { id: 'tx-1', posted: 0, amount: '-7.50', description: 'BAKERY', payee: 'Bakery', memo: '', transacted_at: at('2026-10-13T08:00:00Z') },
        ],
      }),
    ]),
    transactions('payee-missing', 'A row without a payee field, only a description.', [
      account('acct-1', {
        transactions: [
          { id: 'tx-1', posted: at('2026-10-10T12:00:00Z'), amount: '-9.99', description: 'STREAMING SERVICE', memo: '', pending: false },
          { id: 'tx-2', posted: at('2026-10-10T13:00:00Z'), amount: '-3.00', description: 'PARKING', payee: '', memo: '', pending: false },
        ],
      }),
    ]),
    transactions('payee-with-spaces', 'A payee with surrounding spaces.', [
      account('acct-1', {
        transactions: [
          { id: 'tx-1', posted: at('2026-10-10T12:00:00Z'), amount: '-15.00', description: 'GAS STATION', payee: '  Gas Station  ', memo: '', pending: false },
        ],
      }),
    ]),
    transactions('extra-fields', 'A row with an extra object carrying payee and notes.', [
      account('acct-1', {
        transactions: [
          { id: 'tx-1', posted: at('2026-10-10T12:00:00Z'), amount: '-25.00', description: 'HARDWARE 0042', payee: 'Hardware', memo: '', pending: false, extra: { payee: 'Hardware Store', notes: 'Paint and brushes', category: 'Home' } },
        ],
      }),
    ]),
    transactions('start-date-filter', 'Rows before each account\'s start date, posted and pending.', [
      account('acct-1', {
        transactions: [
          { id: 'tx-old', posted: at('2026-09-28T12:00:00Z'), amount: '-1.00', description: 'OLD', payee: 'Old', memo: '', pending: false },
          { id: 'tx-edge', posted: at('2026-10-05T00:00:00Z'), amount: '-2.00', description: 'EDGE', payee: 'Edge', memo: '', pending: false },
          { id: 'tx-new', posted: at('2026-10-06T12:00:00Z'), amount: '-3.00', description: 'NEW', payee: 'New', memo: '', pending: false },
          { id: 'tx-pending-old', posted: 0, amount: '-4.00', description: 'PENDING OLD', payee: 'Pending Old', memo: '', transacted_at: at('2026-10-04T23:00:00Z'), pending: true },
        ],
      }),
      account('acct-2', {
        orgName: 'Second Bank',
        transactions: [
          { id: 'tx-a', posted: at('2026-10-02T12:00:00Z'), amount: '-5.00', description: 'A', payee: 'A', memo: '', pending: false },
          { id: 'tx-b', posted: at('2026-10-08T12:00:00Z'), amount: '-6.00', description: 'B', payee: 'B', memo: '', pending: false },
        ],
      }),
    ], { startDates: ['2026-10-05', '2026-10-01'] }),
    transactions('late-utc-hour', 'A row posted at 23:30 UTC, the day before in American time zones.', [
      account('acct-1', {
        transactions: [
          { id: 'tx-1', posted: at('2026-10-10T23:30:00Z'), amount: '-11.00', description: 'LATE', payee: 'Late Shop', memo: '', pending: false },
        ],
      }),
    ]),
    transactions('missing-account', 'One of two requested accounts is not in the bridge answer.', [
      account('acct-1', {
        transactions: [
          { id: 'tx-1', posted: at('2026-10-10T12:00:00Z'), amount: '-1.23', description: 'SHOP', payee: 'Shop', memo: '', pending: false },
        ],
      }),
    ], { accountIds: ['acct-1', 'acct-gone'] }),
    transactions('needs-attention', 'The bridge reports that a connection needs attention.', [
      account('acct-1', {
        orgName: 'Attention Bank',
        transactions: [
          { id: 'tx-1', posted: at('2026-10-10T12:00:00Z'), amount: '-2.00', description: 'SHOP', payee: 'Shop', memo: '', pending: false },
        ],
      }),
    ], { extra: { errors: ['Connection to Attention Bank may need attention: please log in again.'] } }),
    transactions('errlist-entry', 'A SimpleFIN 2.0 errlist entry for the account, with no errors string.', [
      account('acct-1', {
        transactions: [
          { id: 'tx-1', posted: at('2026-10-10T12:00:00Z'), amount: '-2.50', description: 'SHOP', payee: 'Shop', memo: '', pending: false },
        ],
      }),
    ], { extra: { errlist: [{ code: 'con.auth', msg: 'Authentication needed', account_id: 'acct-1' }] } }),
    transactions('non-usd-account', 'A EUR account.', [
      account('acct-eur', {
        currency: 'EUR',
        balance: '987.65',
        transactions: [
          { id: 'tx-1', posted: at('2026-10-10T12:00:00Z'), amount: '-19.90', description: 'CAFE', payee: 'Cafe', memo: '', pending: false },
        ],
      }),
    ]),
    transactions('numeric-amounts', 'Amounts and the balance sent as JSON numbers.', [
      account('acct-1', {
        balance: 250.5,
        transactions: [
          { id: 'tx-1', posted: at('2026-10-10T12:00:00Z'), amount: -12.5, description: 'SHOP', payee: 'Shop', memo: '', pending: false },
        ],
      }),
    ]),
    transactions('balance-without-fraction', 'A balance with no decimal point.', [
      account('acct-1', { balance: '100', transactions: [] }),
    ]),
    transactions('separate-pending-array', 'Pending rows in a separate pending array beside transactions.', [
      account('acct-1', {
        transactions: [
          { id: 'tx-1', posted: at('2026-10-10T12:00:00Z'), amount: '-1.00', description: 'BOOKED', payee: 'Booked', memo: '', pending: false },
        ],
        pending: [
          { id: 'tx-p', posted: 0, amount: '-2.00', description: 'HELD', payee: 'Held', memo: '', transacted_at: at('2026-10-14T12:00:00Z'), pending: true },
        ],
      }),
    ]),
    transactions('duplicate-ids', 'The same transaction id twice in one answer.', [
      account('acct-1', {
        transactions: [
          { id: 'tx-dup', posted: at('2026-10-10T12:00:00Z'), amount: '-4.00', description: 'FIRST', payee: 'First', memo: '', pending: false },
          { id: 'tx-dup', posted: at('2026-10-11T12:00:00Z'), amount: '-4.00', description: 'SECOND', payee: 'Second', memo: '', pending: false },
        ],
      }),
    ]),
    transactions('row-without-id', 'A row with no id.', [
      account('acct-1', {
        transactions: [
          { posted: at('2026-10-10T12:00:00Z'), amount: '-6.00', description: 'NO ID', payee: 'No Id', memo: '', pending: false },
        ],
      }),
    ]),
    transactions('empty-download', 'An account with no transactions in the window.', [account('acct-1', { transactions: [] })]),
    {
      ...transactions('access-key-missing', 'No access key stored.', [account('acct-1')]),
      secrets: { accessKey: null, token: SETUP_TOKEN },
    },
    transactions('bridge-forbidden', 'The bridge answers 403.', [], { accountIds: ['acct-1'], bridge: { accounts: { status: 403, text: 'Forbidden' } } }),
    transactions('bridge-not-json', 'The bridge answers 200 with text that is not JSON.', [], { accountIds: ['acct-1'], bridge: { accounts: { status: 200, text: '<html>Maintenance</html>' } } }),
    transactions('bridge-payment-required', 'The bridge answers 402 (subscription lapsed) with a text body.', [], { accountIds: ['acct-1'], bridge: { accounts: { status: 402, text: 'Payment Required' } } }),
    transactions('bridge-unreachable', 'The bridge connection fails.', [], { accountIds: ['acct-1'], bridge: { accounts: { throws: 'connect ECONNREFUSED' } } }),
    {
      id: 'accounts-with-access-key',
      description: 'Account list with a stored access key (balances only).',
      route: '/accounts',
      secrets: { accessKey: ACCESS_KEY, token: SETUP_TOKEN },
      body: {},
      bridge: bridge([
        account('acct-1', { name: 'Checking', balance: '1234.56' }),
        account('acct-2', { name: 'Card', orgName: 'Second Bank', balance: '-250.00', currency: 'USD' }),
      ]),
    },
    {
      id: 'accounts-claims-token',
      description: 'Account list with only a setup token: the server claims it first.',
      route: '/accounts',
      secrets: { accessKey: null, token: SETUP_TOKEN },
      body: {},
      bridge: { claim: { status: 200, text: `${ACCESS_KEY}\n` }, ...bridge([account('acct-1', { name: 'Savings', balance: '5000.00' })]) },
    },
    {
      id: 'accounts-claim-forbidden',
      description: 'The setup token was already claimed.',
      route: '/accounts',
      secrets: { accessKey: null, token: SETUP_TOKEN },
      body: {},
      bridge: { claim: { status: 403, text: 'Forbidden' } },
    },
    {
      id: 'accounts-no-token',
      description: 'No access key and no setup token.',
      route: '/accounts',
      secrets: { accessKey: null, token: null },
      body: {},
      bridge: {},
    },
    { id: 'status-configured', description: 'A setup token is stored.', route: '/status', secrets: { accessKey: null, token: SETUP_TOKEN }, body: {}, bridge: {} },
    { id: 'status-not-configured', description: 'No setup token.', route: '/status', secrets: { accessKey: null, token: null }, body: {}, bridge: {} },
    { id: 'status-forbidden-token', description: 'The stored token is a Forbidden message.', route: '/status', secrets: { accessKey: null, token: 'Forbidden (was it already claimed?)' }, body: {}, bridge: {} },
    { id: 'status-per-budget', description: 'A setup token stored for this budget file only.', route: '/status', secrets: { accessKey: null, token: SETUP_TOKEN, perFile: true }, body: {}, bridge: {} },
  ];
}
