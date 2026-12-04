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

function baseScenarios() {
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

// A raw bridge row: posted at noon UTC on `day` unless the fields say otherwise.
function tx(id, day, amount, payee, fields = {}) {
  return {
    ...(id === undefined ? {} : { id }),
    posted: at(`${day}T12:00:00Z`),
    amount,
    description: (payee ?? 'ROW').toUpperCase(),
    ...(payee === undefined ? {} : { payee }),
    memo: '',
    pending: false,
    ...fields,
  };
}

// Without a key: the account as the bridge sent it minus that key.
const without = (object, ...keys) => Object.fromEntries(Object.entries(object).filter(([key]) => !keys.includes(key)));
const failing = scenario => ({ ...scenario, expectError: true });

// Scenarios added for the per-account, balance, error, edge-value and field coverage the
// SimpleFIN converter is checked against.
function extendedScenarios() {
  const plain = account('acct-1', { transactions: [tx('tx-1', '2026-10-10', '-2.00', 'Shop')] });
  return [
    // --- Several accounts, per-account start dates, request parameters.
    transactions('multi-account-start-dates', 'Three accounts at two banks with different start dates; rows on both sides of each.', [
      account('acct-a', { transactions: [
        tx('a-before', '2026-09-30', '-1.00', 'A Before'),
        tx('a-after', '2026-10-01', '-2.00', 'A After', { posted: at('2026-10-01T00:00:00Z') }),
        tx('a-pending', '2026-10-14', '-3.00', 'A Pending', { posted: 0, pending: true, transacted_at: at('2026-10-14T09:00:00Z') }),
      ] }),
      account('acct-b', { orgName: 'Second Bank', balance: '-75.10', transactions: [
        tx('b-before', '2026-10-07', '-4.00', 'B Before', { posted: at('2026-10-07T23:59:59Z') }),
        tx('b-after', '2026-10-08', '-5.00', 'B After', { posted: at('2026-10-08T00:00:00Z') }),
      ] }),
      account('acct-c', { transactions: [
        tx('c-old', '2026-09-20', '60.00', 'C Old'),
        tx('c-older', '2026-09-19', '70.00', 'C Older'),
      ] }),
    ], { startDates: ['2026-10-01', '2026-10-08', '2026-09-20'] }),
    transactions('multi-account-mixed-outcomes', 'One account fine, one whose bank needs attention, one the bridge does not list.', [
      account('acct-ok', { transactions: [tx('ok-1', '2026-10-10', '-8.00', 'Fine Shop')] }),
      account('acct-attn', { orgName: 'Attention Bank', transactions: [tx('attn-1', '2026-10-10', '-9.00', 'Held Shop')] }),
    ], {
      accountIds: ['acct-ok', 'acct-attn', 'acct-gone'],
      extra: { errors: ['A general notice from the bridge.', 'Connection to Attention Bank may need attention: log in again.'] },
    }),
    transactions('multi-account-request-order', 'The request lists the accounts in another order than the bridge answers them.', [
      account('acct-a', { transactions: [tx('a-1', '2026-10-10', '-1.00', 'A')] }),
      account('acct-b', { transactions: [tx('b-1', '2026-10-11', '-2.00', 'B')] }),
      account('acct-c', { transactions: [tx('c-1', '2026-10-12', '-3.00', 'C')] }),
    ], { accountIds: ['acct-c', 'acct-a', 'acct-b'] }),
    transactions('same-account-twice', 'One account requested twice with different start dates.', [
      account('acct-1', { transactions: [
        tx('early', '2026-10-03', '-1.00', 'Early'),
        tx('late', '2026-10-09', '-2.00', 'Late'),
      ] }),
    ], { accountIds: ['acct-1', 'acct-1'], startDates: ['2026-10-01', '2026-10-08'] }),
    transactions('all-accounts-missing', 'The bridge lists no account at all.', [], { accountIds: ['acct-x', 'acct-y'], bridge: bridge([]) }),
    // Shaped like SimpleFIN's demo answer: range warnings in errors, rows without a pending key,
    // string amounts, a payee and transacted_at on every row.
    transactions('range-warnings-demo-shape', 'Range warnings in errors, and rows shaped like the SimpleFIN demo answer.', [
      account('acct-1', { orgName: 'SimpleFIN Demo', transactions: [
        without(tx('demo-1', '2026-10-03', '-14.20', 'Corner Bakery', { transacted_at: at('2026-10-02T18:10:00Z') }), 'pending'),
        without(tx('demo-2', '2026-10-07', '-63.18', 'Fuel Stop', { transacted_at: at('2026-10-06T21:40:00Z') }), 'pending'),
        without(tx('demo-3', '2026-10-12', '1850.00', 'Payroll Inc', { transacted_at: at('2026-10-12T04:00:00Z') }), 'pending'),
      ] }),
    ], {
      extra: { errors: [
        'Requested date range exceeds limit of 90 days and was capped.',
        'Requested date range exceeds recommended range of 45 days.',
      ] },
    }),
    transactions('errors-unrelated-only', 'A bridge notice that is not about a connection needing attention.', [plain], {
      extra: { errors: ['Some data may be delayed.'] },
    }),

    // --- Balances: Actual's startingBalance is parseInt(balance.replace('.', '')).
    transactions('balance-formats', 'One account per balance format, each with a row.', [
      ['bal-negative', '-250.75'], ['bal-one-decimal', '1234.5'], ['bal-three-decimals', '10.125'],
      ['bal-zero', '0.00'], ['bal-large', '1234567.89'], ['bal-plus', '+50.00'], ['bal-minus-half', '-0.5'],
      ['bal-empty', ''], ['bal-thousands', '1,234.56'], ['bal-integer', '100'],
    ].map(([id, balance], index) => account(id, {
      balance,
      balanceDate: at(`2026-10-${String(10 + (index % 5)).padStart(2, '0')}T23:30:00Z`),
      transactions: [tx(`${id}-tx`, '2026-10-10', '-1.00', 'Shop')],
    }))),
    transactions('available-balance-differs', 'available-balance differs from balance.', [
      { ...account('acct-1', { balance: '500.00', transactions: [tx('tx-1', '2026-10-10', '-1.00', 'Shop')] }), 'available-balance': '450.00' },
    ]),
    transactions('string-balance-numeric-amounts', 'A string balance with amounts as JSON numbers.', [
      account('acct-1', { balance: '10.00', transactions: [tx('tx-1', '2026-10-10', -3.5, 'Shop'), tx('tx-2', '2026-10-11', 12, 'Payroll')] }),
    ]),

    // --- Rows: JS edge values, amounts, order, and fields a custom mapping reads.
    transactions('pending-edge-values', 'pending as "false", 0, null, 1 and "true"; posted as "0"; transacted_at as 0 and "0".', [
      account('acct-1', { transactions: [
        tx('p-string-false', '2026-10-10', '-1.00', 'String False', { pending: 'false', transacted_at: at('2026-10-09T12:00:00Z') }),
        tx('p-zero', '2026-10-10', '-2.00', 'Zero', { pending: 0 }),
        tx('p-null', '2026-10-10', '-3.00', 'Null', { pending: null }),
        tx('p-null-posted-zero', '2026-10-10', '-4.00', 'Null Posted Zero', { pending: null, posted: 0, transacted_at: at('2026-10-11T12:00:00Z') }),
        tx('p-one', '2026-10-10', '-5.00', 'One', { pending: 1, transacted_at: at('2026-10-12T12:00:00Z') }),
        tx('p-string-true', '2026-10-10', '-6.00', 'String True', { pending: 'true', transacted_at: at('2026-10-13T12:00:00Z') }),
        tx('posted-string-zero', '2026-10-10', '-7.00', 'Posted String Zero', { pending: undefined, posted: '0', transacted_at: at('2026-10-10T12:00:00Z') }),
        tx('transacted-zero', '2026-10-10', '-8.00', 'Transacted Zero', { pending: true, posted: 0, transacted_at: 0 }),
        tx('transacted-string-zero', '2026-10-10', '-9.00', 'Transacted String Zero', { pending: true, posted: 0, transacted_at: '0' }),
        tx('pending-true-posted', '2026-10-10', '-10.00', 'Pending With Posted', { pending: true, transacted_at: at('2026-10-08T12:00:00Z') }),
        tx('pending-false-posted-zero', '2026-10-10', '-11.00', 'Pending False Posted Zero', { pending: false, posted: 0, transacted_at: at('2026-10-10T12:00:00Z') }),
      ] }),
    ]),
    transactions('amount-formats', 'Amounts with a plus sign, spaces, many decimals, no decimals, negative zero and a thousands separator.', [
      account('acct-1', { transactions: [
        tx('amt-plus', '2026-10-10', '+5.00', 'Plus'),
        tx('amt-spaces', '2026-10-10', ' -3.00 ', 'Spaces'),
        tx('amt-many-decimals', '2026-10-10', '-12.345678', 'Many Decimals'),
        tx('amt-integer', '2026-10-10', '12', 'Integer'),
        tx('amt-negative-zero', '2026-10-10', '-0.00', 'Negative Zero'),
        tx('amt-thousands', '2026-10-10', '-1,234.56', 'Thousands'),
      ] }),
    ]),
    transactions('row-order', 'Rows out of date order, rows on the same second, and pending rows between them.', [
      account('acct-1', { transactions: [
        tx('o-mid', '2026-10-08', '-1.00', 'Mid'),
        tx('o-new', '2026-10-12', '-2.00', 'New'),
        tx('o-same-1', '2026-10-10', '-3.00', 'Same One'),
        tx('o-old', '2026-10-02', '-4.00', 'Old'),
        tx('o-same-2', '2026-10-10', '-5.00', 'Same Two'),
        tx('o-pending', '2026-10-09', '-6.00', 'Pending', { posted: 0, pending: true, transacted_at: at('2026-10-10T12:00:00Z') }),
        tx('o-same-3', '2026-10-10', '-7.00', 'Same Three'),
      ] }),
    ]),
    transactions('server-download-fields', 'transacted_at, posted, payee, description and memo all differ, for custom field mappings.', [
      account('acct-1', { transactions: [
        tx('f-1', '2026-10-10', '-15.00', 'Payee Field', { description: 'DESCRIPTION FIELD', memo: 'Memo field', transacted_at: at('2026-10-08T15:00:00Z'), extra: { category: 'Food' } }),
        tx('f-2', '2026-10-11', '2500.00', 'Employer', { description: 'PAYROLL DEPOSIT', transacted_at: at('2026-10-11T03:00:00Z') }),
        tx('f-3', '2026-10-13', '-4.00', 'Pending Payee', { posted: 0, pending: true, description: 'PENDING DESCRIPTION', transacted_at: at('2026-10-13T20:00:00Z') }),
      ] }),
    ]),
    transactions('non-usd-accounts', 'EUR, GBP, JPY and CAD accounts in one request.', [
      account('acct-eur', { currency: 'EUR', balance: '987.65', transactions: [tx('eur-1', '2026-10-10', '-19.90', 'Cafe')] }),
      account('acct-gbp', { currency: 'GBP', balance: '-42.00', orgName: 'Second Bank', transactions: [tx('gbp-1', '2026-10-10', '-7.25', 'Pub')] }),
      account('acct-jpy', { currency: 'JPY', balance: '12345', transactions: [tx('jpy-1', '2026-10-10', '-500', 'Konbini')] }),
      account('acct-cad', { currency: 'CAD', balance: '10.50', transactions: [tx('cad-1', '2026-10-10', '-3.10', 'Coffee')] }),
    ]),

    transactions('numeric-balance-string-amounts', 'A numeric balance with string amounts.', [{ ...plain, balance: 25.5 }]),

    // --- Answers outside the SimpleFIN spec that Actual's server fails on.
    failing(transactions('booked-row-without-posted', 'A booked row with no posted time.', [
      account('acct-1', { transactions: [without(tx('tx-1', '2026-10-10', '-2.00', 'Shop'), 'posted')] }),
    ])),
    failing(transactions('pending-row-without-transacted-at', 'A pending row with no transacted_at.', [
      account('acct-1', { transactions: [tx('tx-1', '2026-10-10', '-2.00', 'Shop', { posted: 0, pending: true })] }),
    ])),
    failing(transactions('bridge-without-errors', 'A bridge answer with no errors key.', [], {
      bridge: { accounts: { status: 200, body: { accounts: [plain] } } }, accountIds: ['acct-1'],
    })),
    transactions('account-without-org-no-notice', 'An account with no org, and no bridge notice to compare it with.', [without(plain, 'org')]),
    failing(transactions('account-without-org', 'An account with no org while the bridge sends a notice.', [without(plain, 'org')], {
      extra: { errors: ['Some data may be delayed.'] },
    })),
    failing(transactions('bridge-without-accounts', 'A bridge answer with errors and no accounts key.', [], {
      bridge: { accounts: { status: 200, body: { errors: [] } } }, accountIds: ['acct-1'],
    })),
    failing(transactions('account-without-transactions', 'An account with no transactions key (a balances-only answer).', [without(plain, 'transactions')])),
    failing(transactions('account-transactions-null', 'An account whose transactions is null.', [{ ...plain, transactions: null }])),
    failing(transactions('account-without-balance-date', 'An account with no balance-date.', [without(plain, 'balance-date')])),

    // --- Bridge HTTP answers and credentials.
    failing(transactions('bridge-500-json', 'The bridge answers 500 with a JSON body.', [], {
      accountIds: ['acct-1'], bridge: { accounts: { status: 500, body: { error: 'internal' } } },
    })),
    failing(transactions('bridge-402-json', 'The bridge answers 402 with a JSON body.', [], {
      accountIds: ['acct-1'], bridge: { accounts: { status: 402, body: { errors: ['Payment required'] } } },
    })),
    failing(transactions('bridge-500-text', 'The bridge answers 500 with a text body.', [], {
      accountIds: ['acct-1'], bridge: { accounts: { status: 500, text: 'Internal Server Error' } },
    })),
    failing({ ...transactions('access-key-malformed', 'The stored access key is not a URL with credentials.', [plain]), secrets: { accessKey: 'not-an-access-key', token: SETUP_TOKEN } }),
    failing({ ...transactions('access-key-forbidden', 'The stored access key is a Forbidden message.', [plain]), secrets: { accessKey: 'Forbidden (was it already claimed?)', token: SETUP_TOKEN } }),
    transactions('redirect-same-origin', 'The bridge redirects within its own origin, then answers.', [], {
      accountIds: ['acct-1'],
      bridge: { accounts: [
        { status: 302, location: '/simplefin/accounts-v2?pending=1', text: '' },
        { status: 200, body: { errors: [], accounts: [plain] } },
      ] },
    }),
    transactions('redirect-cross-origin', 'The bridge redirects to another origin, then answers.', [], {
      accountIds: ['acct-1'],
      bridge: { accounts: [
        { status: 302, location: 'https://mirror.example.net/simplefin/accounts', text: '' },
        { status: 200, body: { errors: [], accounts: [plain] } },
      ] },
    }),

    // Actual follows at most five redirects (MAX_REDIRECTS), re-checks every hop's origin and,
    // once a hop leaves the first origin, never sends the Authorization header again.
    transactions('redirect-five-hops', 'The bridge redirects five times within its own origin, then answers.', [], {
      accountIds: ['acct-1'],
      bridge: { accounts: [
        ...[1, 2, 3, 4, 5].map(hop => ({ status: 302, location: `/simplefin/accounts-hop-${hop}`, text: '' })),
        { status: 200, body: { errors: [], accounts: [plain] } },
      ] },
    }),
    failing(transactions('redirect-six-hops', 'The bridge redirects six times; the sixth redirect is one too many.', [], {
      accountIds: ['acct-1'],
      bridge: { accounts: [
        ...[1, 2, 3, 4, 5, 6].map(hop => ({ status: 302, location: `/simplefin/accounts-hop-${hop}`, text: '' })),
        { status: 200, body: { errors: [], accounts: [plain] } },
      ] },
    })),
    transactions('redirect-back-to-origin', 'The bridge redirects to another origin, which redirects back; the sign-in stays dropped.', [], {
      accountIds: ['acct-1'],
      bridge: { accounts: [
        { status: 302, location: 'https://mirror.example.net/simplefin/accounts', text: '' },
        { status: 307, location: 'https://bridge.example.com/simplefin/accounts-back', text: '' },
        { status: 200, body: { errors: [], accounts: [plain] } },
      ] },
    }),
    transactions('redirect-default-port-same-origin', 'The bridge redirects to its own address written with the default port.', [], {
      accountIds: ['acct-1'],
      bridge: { accounts: [
        { status: 302, location: 'https://bridge.example.com:443/simplefin/accounts-v3', text: '' },
        { status: 200, body: { errors: [], accounts: [plain] } },
      ] },
    }),
    failing(transactions('redirect-without-location', 'The bridge answers a 302 with no Location, which is the final answer.', [], {
      accountIds: ['acct-1'],
      bridge: { accounts: { status: 302, text: '' } },
    })),

    // --- Account list and claims.
    {
      id: 'accounts-numeric-balance-no-org',
      description: 'Account list with a numeric balance and an account without org.',
      route: '/accounts',
      secrets: { accessKey: ACCESS_KEY, token: SETUP_TOKEN },
      body: {},
      bridge: bridge([{ ...account('acct-1', { name: 'Checking' }), balance: 321.5 }, without(account('acct-2', { name: 'No Org' }), 'org')]),
    },
    failing({
      id: 'accounts-bridge-unreachable',
      description: 'Account list while the bridge connection fails.',
      route: '/accounts',
      secrets: { accessKey: ACCESS_KEY, token: SETUP_TOKEN },
      body: {},
      bridge: { accounts: { throws: 'connect ECONNREFUSED' } },
    }),
    failing({
      id: 'accounts-claim-unreachable',
      description: 'The setup-token claim cannot reach the bridge.',
      route: '/accounts',
      secrets: { accessKey: null, token: SETUP_TOKEN },
      body: {},
      bridge: { claim: { throws: 'connect ECONNREFUSED' } },
    }),
    failing({
      id: 'accounts-claim-not-a-url',
      description: 'The setup token does not decode to a URL.',
      route: '/accounts',
      secrets: { accessKey: null, token: Buffer.from('not a url').toString('base64') },
      body: {},
      bridge: {},
    }),
    failing({
      id: 'accounts-claim-returns-garbage',
      description: 'The claim answers 200 with text that is not an access key.',
      route: '/accounts',
      secrets: { accessKey: null, token: SETUP_TOKEN },
      body: {},
      bridge: { claim: { status: 200, text: 'unexpected reply' } },
    }),
  ];
}

// Scenarios for the JavaScript behaviour of the route body that the converter ports: types and
// shapes outside the SimpleFIN spec, and the /accounts route's bridge failures.
function conversionScenarios() {
  const plain = account('acct-1', { transactions: [tx('tx-1', '2026-10-10', '-2.00', 'Shop')] });
  return [
    failing(transactions('missing-account-beside-account-without-org', 'A requested account is missing while a listed account has no org, which the log line reads.', [without(plain, 'org')], {
      accountIds: ['acct-1', 'acct-gone'],
    })),
    transactions('balance-missing-null-and-text', 'Accounts with no balance, a null balance and a balance that is not a number.', [
      without(account('acct-none', { transactions: [tx('none-1', '2026-10-10', '-1.00', 'None')] }), 'balance'),
      { ...account('acct-null', { transactions: [tx('null-1', '2026-10-10', '-2.00', 'Null')] }), balance: null },
      account('acct-text', { balance: 'n/a', transactions: [tx('text-1', '2026-10-10', '-3.00', 'Text')] }),
    ]),
    transactions('field-types', 'A numeric account id, a posted time as a string beside transacted_at "0", null payee and description, a null amount and a numeric id.', [
      account('acct-1', { transactions: [
        tx('t-string-posted', '2026-10-10', '-1.00', 'String Posted', { posted: String(at('2026-10-10T12:00:00Z')), transacted_at: '0' }),
        tx('t-nulls', '2026-10-11', '-2.00', 'Nulls', { payee: null, description: null }),
        tx(7, '2026-10-12', null, 'Numeric Id'),
      ] }),
      { ...plain, id: 42 },
    ], { accountIds: ['acct-1', '42'] }),
    transactions('transactions-empty-string', 'An account whose transactions is an empty string.', [{ ...plain, transactions: '' }]),
    failing(transactions('transactions-string', 'An account whose transactions is a string.', [{ ...plain, transactions: 'abc' }])),
    failing(transactions('errors-not-strings', 'A bridge notice that is not a string.', [plain], { extra: { errors: [5] } })),
    transactions('attention-before-non-string-notice', 'A notice that is not a string after the matching attention notice.', [plain], {
      extra: { errors: ['Connection to Example Bank may need attention.', 5] },
    }),
    failing(transactions('bridge-answer-array', 'The bridge answers with a JSON array.', [], { accountIds: ['acct-1'], bridge: { accounts: { status: 200, text: '[]' } } })),
    failing(transactions('bridge-answer-null', 'The bridge answers with the JSON value null.', [], { accountIds: ['acct-1'], bridge: { accounts: { status: 200, text: 'null' } } })),
    failing({ ...transactions('start-date-unreadable', 'The earliest start date is not a date.', [plain]), body: transactionsRequest(['acct-1'], ['not-a-date']) }),
    failing({
      id: 'accounts-bridge-forbidden',
      description: 'Account list while the bridge answers 403.',
      route: '/accounts',
      secrets: { accessKey: ACCESS_KEY, token: SETUP_TOKEN },
      body: {},
      bridge: { accounts: { status: 403, text: 'Forbidden' } },
    }),
    {
      id: 'accounts-bridge-without-accounts',
      description: 'Account list while the bridge answer lists no accounts key.',
      expectNoAccounts: true,
      route: '/accounts',
      secrets: { accessKey: ACCESS_KEY, token: SETUP_TOKEN },
      body: {},
      bridge: { accounts: { status: 200, body: { errors: [] } } },
    },
  ];
}

export function buildScenarios() {
  return [...baseScenarios(), ...extendedScenarios(), ...conversionScenarios()];
}
