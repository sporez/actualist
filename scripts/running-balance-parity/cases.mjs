// The running balance plan: pure input, no expectations from Actual. Three kinds of case, each run
// against Actual's real code by runner.template (README.md has the sources):
//
// - BALANCE_CASES: an account's transaction list, as Actual's AQL query returns it (newest first,
//   split children after their parent), the account's balance cell, and the account's
//   `show-balances-<id>` preference. The runner renders the mobile web account page and records the
//   balance each row gets and whether balances are shown at all.
// - PARSE_CASES: a stored column layout, parsed by `parseTransactionTableColumns`.
// - PREFERENCE_CASES: the synced preferences that say whether the running balance is on
//   (`transaction-table-columns-<id>`, `transaction-table-columns`, `show-balances-<id>`). The runner
//   records what the desktop table's hook and the mobile web page read from them, and the
//   preferences each one writes when its running-balance toggle is pressed.
export const TIME_ZONE = 'UTC';
export const SEED = 20261202;
export const ACCOUNT_ID = 'acct-checking';
export const SEEDED_BALANCE_CASE_COUNT = 24;

const DAY = '2026-11-20';

// A transaction row as Actual's `queries.transactions(account).options({ splits: 'all' })` returns it.
// `date` defaults to one day; `cleared`, `reconciled`, `transfer` and `starting` are the flags a row
// can carry. A child names its parent, which must come before it.
const tx = (id, amount, fields = {}) => ({
  id,
  amount,
  date: DAY,
  cleared: false,
  reconciled: false,
  ...fields,
});
const split = (id, amount, children) => [
  { ...tx(id, amount), is_parent: true },
  ...children.map(([childID, childAmount]) => ({
    ...tx(childID, childAmount),
    is_child: true,
    parent_id: id,
  })),
];

const balanceCase = (id, description, fields) => ({
  id,
  description,
  preference: 'true',
  startingBalance: 0,
  transactions: [],
  search: false,
  loadMore: 0,
  ...fields,
});

const sum = rows => rows.filter(row => !row.is_child).reduce((total, row) => total + row.amount, 0);

// A 120-row account, with a split that straddles the first page boundary of 50 flat rows.
const longList = () => {
  const rows = [];
  for (let index = 0; index < 120; index += 1) {
    const id = `long-${String(index).padStart(3, '0')}`;
    const amount = ((index * 7919) % 20000) - 10000;
    if (index === 48) {
      rows.push(...split(id, -900, [[`${id}/a`, -300], [`${id}/b`, -300], [`${id}/c`, -300]]));
    } else {
      rows.push(tx(id, amount, { date: `2026-10-${String(30 - (index % 28)).padStart(2, '0')}` }));
    }
  }
  return rows;
};

export const BALANCE_CASES = [
  balanceCase('simple-list', 'Three rows; the first carries the starting balance.', {
    startingBalance: 500,
    transactions: [tx('a', -300), tx('b', 1000), tx('c', -200)],
  }),
  balanceCase('single-row', 'One row.', { startingBalance: 42, transactions: [tx('a', 42)] }),
  balanceCase('empty-list', 'An account with no transactions.', { startingBalance: 500, transactions: [] }),
  balanceCase('starting-balance-zero', 'Rows that sum to nothing, starting from zero.', {
    startingBalance: 0,
    transactions: [tx('a', 100), tx('b', -100)],
  }),
  balanceCase('starting-balance-unrelated', 'A balance that is not the sum of the listed rows (older rows are not loaded).', {
    startingBalance: 123456,
    transactions: [tx('a', -1000), tx('b', 250), tx('c', -75)],
  }),
  balanceCase('starting-balance-negative', 'An overdrawn account.', {
    startingBalance: -4500,
    transactions: [tx('a', -1500), tx('b', -2000), tx('c', -1000)],
  }),
  balanceCase('balance-cell-missing', "The account's balance cell has no value; Actual starts from zero.", {
    startingBalance: null,
    transactions: [tx('a', -300), tx('b', 1000)],
  }),
  balanceCase('ties-one-date', 'Four rows on one date, in the order the query returns them.', {
    startingBalance: 1000,
    transactions: [
      tx('t1', -100, { date: '2026-11-18' }),
      tx('t2', -200, { date: '2026-11-18' }),
      tx('t3', 400, { date: '2026-11-18' }),
      tx('t4', -50, { date: '2026-11-18' }),
    ],
  }),
  balanceCase('ties-then-older', 'A tied date followed by older dates.', {
    startingBalance: 800,
    transactions: [
      tx('t1', -100, { date: '2026-11-18' }),
      tx('t2', 300, { date: '2026-11-18' }),
      tx('o1', -50, { date: '2026-11-17' }),
      tx('o2', -25, { date: '2026-11-16' }),
    ],
  }),
  balanceCase('oldest-first-input', 'Rows handed over oldest first: the balance still follows list order.', {
    startingBalance: 600,
    transactions: [
      tx('a', -25, { date: '2026-11-10' }),
      tx('b', -50, { date: '2026-11-12' }),
      tx('c', 300, { date: '2026-11-14' }),
      tx('d', -100, { date: '2026-11-18' }),
    ],
  }),
  balanceCase('sorted-by-amount', 'Rows ordered by amount instead of date (a sort the account page does not offer on mobile).', {
    startingBalance: 0,
    transactions: [tx('big', 5000), tx('mid', 100), tx('small', -1), tx('neg', -4000)],
  }),
  balanceCase('split-parent', 'A split parent with two children; children are not in the balance sequence.', {
    startingBalance: 1000,
    transactions: [...split('p', -400, [['p/1', -100], ['p/2', -300]]), tx('n', -10)],
  }),
  balanceCase('split-parent-first-and-last', 'Split parents at the top and the bottom of the list.', {
    startingBalance: 2000,
    transactions: [
      ...split('p1', -600, [['p1/1', -200], ['p1/2', -400]]),
      tx('m', 150),
      ...split('p2', -90, [['p2/1', -30], ['p2/2', -30], ['p2/3', -30]]),
    ],
  }),
  balanceCase('split-children-disagree', "A split whose children do not add up to the parent: only the parent's amount counts.", {
    startingBalance: 500,
    transactions: [...split('p', -400, [['p/1', -100]]), tx('n', 60)],
  }),
  balanceCase('split-consecutive', 'Two split transactions in a row.', {
    startingBalance: 300,
    transactions: [...split('p1', -200, [['p1/1', -50], ['p1/2', -150]]), ...split('p2', 500, [['p2/1', 500]]), tx('n', -5)],
  }),
  balanceCase('transfers', 'Transfers in and out of the account count like any amount.', {
    startingBalance: 5000,
    transactions: [tx('tr-out', -2000, { transfer: true }), tx('tr-in', 1500, { transfer: true }), tx('x', -100)],
  }),
  balanceCase('uncleared-and-pending', 'Cleared and uncleared rows alike.', {
    startingBalance: 900,
    transactions: [tx('u1', -100, { cleared: false }), tx('c1', -200, { cleared: true }), tx('u2', 50, { cleared: false })],
  }),
  balanceCase('reconciled-rows', 'Reconciled rows alike.', {
    startingBalance: 900,
    transactions: [tx('r1', -100, { cleared: true, reconciled: true }), tx('c1', -200, { cleared: true }), tx('r2', 50, { cleared: true, reconciled: true })],
  }),
  balanceCase('future-dated', 'Rows dated in the future.', {
    startingBalance: 300,
    transactions: [tx('f1', -100, { date: '2999-01-01' }), tx('f2', 50, { date: '2999-01-01' }), tx('now', -20)],
  }),
  balanceCase('negative-zero-positive', 'Negative, zero and positive amounts.', {
    startingBalance: 100,
    transactions: [tx('n', -300), tx('z', 0), tx('p', 700), tx('z2', 0)],
  }),
  balanceCase('all-zero-amounts', 'Every amount is zero.', {
    startingBalance: 77,
    transactions: [tx('a', 0), tx('b', 0), tx('c', 0)],
  }),
  balanceCase('large-amounts', "Amounts near Actual's largest safe amount (2^51 - 1).", {
    startingBalance: 2000000000000000,
    transactions: [tx('a', -1234567890123456), tx('b', 687654321098765), tx('c', -1)],
  }),
  balanceCase('one-cent-rows', 'One-cent amounts.', {
    startingBalance: 3,
    transactions: [tx('a', 1), tx('b', -1), tx('c', 1), tx('d', -1)],
  }),
  balanceCase('starting-balance-row', "An account whose oldest row is its Starting Balance row.", {
    startingBalance: 10000 - 1500 - 250,
    transactions: [
      tx('s2', -250, { date: '2026-11-19' }),
      tx('s1', -1500, { date: '2026-11-10' }),
      tx('start', 10000, { date: '2026-10-01', starting: true }),
    ],
  }),
  balanceCase('starting-balance-row-and-split', 'A Starting Balance row and a split.', {
    startingBalance: 10000 - 400 + 100,
    transactions: [
      tx('in', 100, { date: '2026-11-19' }),
      ...split('p', -400, [['p/1', -100], ['p/2', -300]]),
      tx('start', 10000, { date: '2026-10-01', starting: true }),
    ],
  }),
  balanceCase('preference-false', 'The preference is false: no balances.', {
    preference: 'false',
    startingBalance: 500,
    transactions: [tx('a', -300), tx('b', 1000)],
  }),
  balanceCase('preference-unset', 'The preference was never set: no balances.', {
    preference: null,
    startingBalance: 500,
    transactions: [tx('a', -300), tx('b', 1000)],
  }),
  balanceCase('preference-other-text', 'A preference value that is not "true": no balances.', {
    preference: 'yes',
    startingBalance: 500,
    transactions: [tx('a', -300), tx('b', 1000)],
  }),
  balanceCase('preference-capitalised', '"TRUE" is not "true": no balances.', {
    preference: 'TRUE',
    startingBalance: 500,
    transactions: [tx('a', -300), tx('b', 1000)],
  }),
  balanceCase('preference-empty', 'An empty preference value: no balances.', {
    preference: '',
    startingBalance: 500,
    transactions: [tx('a', -300), tx('b', 1000)],
  }),
  balanceCase('search-active', 'A search narrows the list: balances are off while searching.', {
    search: true,
    startingBalance: 500,
    transactions: [tx('a', -300), tx('b', 1000), tx('c', -200)],
  }),
  balanceCase('search-active-with-split', 'A search on a list with a split: balances are off, children are listed.', {
    search: true,
    startingBalance: 500,
    transactions: [...split('p', -400, [['p/1', -100], ['p/2', -300]]), tx('n', -10)],
  }),
  balanceCase('pages-120-rows', 'A 120-row account loaded in pages of 50, with a split across the first page boundary.', {
    startingBalance: 9999,
    loadMore: 2,
    transactions: longList(),
  }),
  balanceCase('pages-first-page-only', 'The same account before any older page is loaded.', {
    startingBalance: 9999,
    loadMore: 0,
    transactions: longList(),
  }),
  balanceCase('pages-exactly-one-page', 'Exactly 50 rows: Actual asks for a second, empty page.', {
    startingBalance: 5000,
    loadMore: 1,
    transactions: Array.from({ length: 50 }, (_, index) => tx(`e-${String(index).padStart(2, '0')}`, (index % 5) * 10 - 20)),
  }),
];

// Deterministic pseudo-random lists (mulberry32), so the generator and verify.mjs build the same ones.
function mulberry32(seed) {
  let state = seed >>> 0;
  return () => {
    state = (state + 0x6d2b79f5) >>> 0;
    let t = state;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

function seededBalanceCases() {
  const random = mulberry32(SEED);
  const integer = (low, high) => low + Math.floor(random() * (high - low + 1));
  const cases = [];
  for (let index = 0; index < SEEDED_BALANCE_CASE_COUNT; index += 1) {
    const rows = [];
    const length = integer(1, 14);
    for (let position = 0; position < length; position += 1) {
      const id = `s${String(position).padStart(2, '0')}`;
      const date = `2026-11-${String(integer(1, 28)).padStart(2, '0')}`;
      const flags = { date, cleared: random() < 0.5, reconciled: random() < 0.2 };
      if (random() < 0.2) {
        const childCount = integer(1, 3);
        const children = Array.from({ length: childCount }, (_, child) => [`${id}/${child}`, integer(-5000, 5000)]);
        const parent = split(id, children.reduce((total, [, amount]) => total + amount, 0), children);
        parent[0] = { ...parent[0], ...flags };
        rows.push(...parent);
      } else {
        rows.push(tx(id, integer(-100000, 100000), flags));
      }
    }
    const listed = random() < 0.5 ? sum(rows) : integer(-500000, 500000);
    cases.push(balanceCase(`seeded-${String(index).padStart(3, '0')}`, 'A seeded random list with splits.', {
      startingBalance: listed,
      transactions: rows,
    }));
  }
  return cases;
}

BALANCE_CASES.push(...seededBalanceCases());

// A stored layout: the text of `transaction-table-columns-<id>` (or the budget-wide key). `raw` is
// handed to `parseTransactionTableColumns` as it is.
const layout = entries => JSON.stringify(entries);
const column = (id, hidden = false) => ({ id, hidden });
export const DEFAULT_LAYOUT = [
  column('date'), column('account'), column('payee'), column('notes'), column('group', true),
  column('category'), column('payment'), column('deposit'), column('balance', true), column('cleared'),
];
const withBalance = hidden => DEFAULT_LAYOUT.map(entry => (entry.id === 'balance' ? column('balance', hidden) : entry));
const without = (...ids) => DEFAULT_LAYOUT.filter(entry => !ids.includes(entry.id));

export const PARSE_CASES = [
  ['undefined', 'No stored layout.', undefined],
  ['empty-string', 'An empty stored value.', ''],
  ['default-layout', "Actual's own default layout, written back.", layout(DEFAULT_LAYOUT)],
  ['balance-shown', 'The balance column shown.', layout(withBalance(false))],
  ['balance-hidden', 'The balance column hidden.', layout(withBalance(true))],
  ['balance-missing', 'A layout without the balance column.', layout(without('balance'))],
  ['balance-and-cleared-missing', 'A layout missing two columns.', layout(without('balance', 'cleared'))],
  ['only-balance', 'A layout holding only the balance column.', layout([column('balance')])],
  ['only-date', 'A layout holding only the date column.', layout([column('date')])],
  ['empty-array', 'An empty array.', '[]'],
  ['empty-object', 'An empty object.', '{}'],
  ['null-text', 'The text null.', 'null'],
  ['garbage-text', 'Text that is not JSON.', 'garbage'],
  ['truncated-json', 'A truncated JSON array.', '[{"id":"balance","hidden":false}'],
  ['trailing-text', 'A JSON array followed by text.', '[{"id":"balance","hidden":false}]x'],
  ['leading-space', 'A JSON array with surrounding whitespace.', ' \n[{"id":"balance","hidden":false}]\t '],
  ['string-json', 'A JSON string.', '"balance"'],
  ['number-json', 'A JSON number.', '42'],
  ['array-of-numbers', 'An array of numbers.', '[1,2]'],
  ['array-with-null', 'An array holding null.', '[null,{"id":"balance","hidden":false}]'],
  ['array-of-arrays', 'An array of arrays.', '[["id","balance"]]'],
  ['entry-without-id', 'An entry with no id.', '[{"hidden":false},{"id":"balance","hidden":false}]'],
  ['id-not-a-string', 'An id that is not text.', '[{"id":7,"hidden":false},{"id":null},{"id":["balance"]}]'],
  ['unknown-id', 'An unknown column id.', '[{"id":"colour","hidden":false},{"id":"balance","hidden":false}]'],
  ['id-wrong-case', 'A known id in the wrong case.', '[{"id":"Balance","hidden":false}]'],
  ['id-padded', 'A known id with spaces around it.', '[{"id":" balance ","hidden":false}]'],
  ['hidden-missing', 'An entry with no hidden field.', '[{"id":"balance"},{"id":"cleared"}]'],
  ['hidden-text-true', 'hidden given as the text "true".', '[{"id":"balance","hidden":"true"},{"id":"cleared","hidden":"true"}]'],
  ['hidden-one', 'hidden given as 1.', '[{"id":"balance","hidden":1},{"id":"cleared","hidden":1}]'],
  ['hidden-null', 'hidden given as null.', '[{"id":"balance","hidden":null},{"id":"cleared","hidden":null}]'],
  ['hidden-true-on-date', 'A hidden date column is shown again.', '[{"id":"date","hidden":true},{"id":"payee","hidden":true}]'],
  ['payment-and-deposit-hidden', 'Both amount columns hidden: both come back.', '[{"id":"payment","hidden":true},{"id":"deposit","hidden":true}]'],
  ['payment-hidden-only', 'Only payment hidden.', '[{"id":"payment","hidden":true},{"id":"deposit","hidden":false}]'],
  ['payment-hidden-deposit-missing', 'Payment hidden, deposit absent.', '[{"id":"payment","hidden":true}]'],
  ['deposit-hidden-payment-missing', 'Deposit hidden, payment absent.', '[{"id":"deposit","hidden":true}]'],
  ['amounts-hidden-reordered', 'Both amount columns hidden, deposit first.', '[{"id":"deposit","hidden":true},{"id":"balance","hidden":false},{"id":"payment","hidden":true}]'],
  ['duplicate-first-wins', 'A column listed twice: the first entry wins.', '[{"id":"balance","hidden":false},{"id":"balance","hidden":true}]'],
  ['duplicate-hidden-first', 'A column listed twice, hidden first.', '[{"id":"balance","hidden":true},{"id":"balance","hidden":false}]'],
  ['duplicate-key-in-entry', 'An entry whose JSON repeats a key: the last value wins.', '[{"id":"date","id":"balance","hidden":false}]'],
  ['duplicate-hidden-key', 'An entry whose JSON repeats hidden: the last value wins.', '[{"id":"balance","hidden":true,"hidden":false}]'],
  ['proto-key', 'A __proto__ key holding an id.', '[{"__proto__":{"id":"balance"},"hidden":false}]'],
  ['extra-fields', 'Entries with extra fields.', '[{"id":"balance","hidden":false,"width":120,"label":"Bal"}]'],
  ['reordered', 'Columns in a custom order.', layout([column('balance'), column('cleared'), column('date'), column('payee')])],
  ['reversed-defaults', 'Every column, reversed.', layout([...DEFAULT_LAYOUT].reverse())],
  ['missing-inserted-by-default-position', 'Missing columns go before the first later default column.', layout([column('payee'), column('cleared')])],
  ['missing-all-before-last', 'Only the last column saved.', layout([column('cleared')])],
  ['missing-all-after-first', 'Only the first column saved.', layout([column('date')])],
  ['group-shown', 'The category group column shown.', layout(DEFAULT_LAYOUT.map(entry => (entry.id === 'group' ? column('group') : entry)))],
  ['everything-hidden', 'Every column hidden.', layout(DEFAULT_LAYOUT.map(entry => column(entry.id, true)))],
  ['everything-shown', 'Every column shown.', layout(DEFAULT_LAYOUT.map(entry => column(entry.id)))],
  ['unicode-escape-id', 'An id written with a JSON escape.', '[{"id":"bal\\u0061nce","hidden":false}]'],
  ['bom-prefix', 'A byte order mark before the JSON.', '\uFEFF[{"id":"balance","hidden":false}]'],
  ['nan-literal', 'JSON with a NaN literal.', '[{"id":"balance","hidden":NaN}]'],
  ['single-quotes', 'JSON written with single quotes.', "[{'id':'balance','hidden':false}]"],
  ['trailing-comma', 'A trailing comma.', '[{"id":"balance","hidden":false},]'],
  ['deeply-nested', 'An array nested deeply.', `${'['.repeat(200)}${']'.repeat(200)}`],
  ['large-number-hidden', 'hidden given as a huge number.', '[{"id":"balance","hidden":1e400}]'],
  ['long-list', 'A thousand duplicate entries.', layout(Array.from({ length: 1000 }, () => column('balance')))],
].map(([id, description, raw]) => ({ id, description, raw }));

// Synced preferences: `view` is `transaction-table-columns-<id>`, `global` is
// `transaction-table-columns`, `legacy` is `show-balances-<id>`. Absent means the key is not stored.
const prefs = (fields = {}) => fields;
const shown = layout(withBalance(false));
const hidden = layout(withBalance(true));
export const PREFERENCE_CASES = [
  ['nothing-stored', 'No preference is stored.', prefs()],
  ['legacy-true', 'Only show-balances is true.', prefs({ legacy: 'true' })],
  ['legacy-false', 'Only show-balances is false.', prefs({ legacy: 'false' })],
  ['legacy-other-text', 'show-balances holds text other than true.', prefs({ legacy: 'yes' })],
  ['legacy-capitalised', 'show-balances is "TRUE".', prefs({ legacy: 'TRUE' })],
  ['legacy-empty', 'show-balances is empty.', prefs({ legacy: '' })],
  ['view-shown', 'The view layout shows the balance column.', prefs({ view: shown })],
  ['view-hidden', 'The view layout hides the balance column.', prefs({ view: hidden })],
  ['view-shown-legacy-false', 'The view layout shows the balance column; show-balances is false.', prefs({ view: shown, legacy: 'false' })],
  ['view-hidden-legacy-true', 'The view layout hides the balance column; show-balances is true.', prefs({ view: hidden, legacy: 'true' })],
  ['view-shown-legacy-true', 'The view layout and show-balances agree: on.', prefs({ view: shown, legacy: 'true' })],
  ['view-hidden-legacy-false', 'The view layout and show-balances agree: off.', prefs({ view: hidden, legacy: 'false' })],
  ['global-shown', 'Only the budget-wide layout shows the balance column.', prefs({ global: shown })],
  ['global-hidden', 'Only the budget-wide layout hides the balance column.', prefs({ global: hidden })],
  ['global-shown-legacy-false', 'The budget-wide layout shows the balance column; show-balances is false.', prefs({ global: shown, legacy: 'false' })],
  ['global-hidden-legacy-true', 'The budget-wide layout hides the balance column; show-balances is true.', prefs({ global: hidden, legacy: 'true' })],
  ['view-hidden-global-shown', 'The view layout (hidden) beats the budget-wide one (shown).', prefs({ view: hidden, global: shown })],
  ['view-shown-global-hidden', 'The view layout (shown) beats the budget-wide one (hidden).', prefs({ view: shown, global: hidden })],
  ['view-empty-global-shown', 'An empty view layout falls back to the budget-wide one.', prefs({ view: '', global: shown })],
  ['view-empty-global-hidden-legacy-true', 'An empty view layout, a hiding budget-wide one, show-balances true.', prefs({ view: '', global: hidden, legacy: 'true' })],
  ['both-empty-legacy-true', 'Both layouts empty: show-balances decides.', prefs({ view: '', global: '', legacy: 'true' })],
  ['view-garbage-legacy-true', 'A view layout that is not JSON still counts as a saved layout.', prefs({ view: 'garbage', legacy: 'true' })],
  ['view-empty-array-legacy-true', 'A view layout of [] still counts as a saved layout.', prefs({ view: '[]', legacy: 'true' })],
  ['global-garbage-legacy-true', 'A budget-wide layout that is not JSON still counts as a saved layout.', prefs({ global: 'garbage', legacy: 'true' })],
  ['view-without-balance-legacy-true', 'A view layout with no balance column, show-balances true.', prefs({ view: layout(without('balance')), legacy: 'true' })],
  ['view-only-balance-shown', 'A view layout listing only the balance column, shown.', prefs({ view: layout([column('balance')]) })],
  ['view-balance-hidden-by-string', 'A view layout whose balance hidden flag is the text "true".', prefs({ view: '[{"id":"balance","hidden":"true"}]', legacy: 'true' })],
  ['view-and-global-and-legacy', 'All three set: view shown, global hidden, show-balances false.', prefs({ view: shown, global: hidden, legacy: 'false' })],
].map(([id, description, stored]) => ({ id, description, stored }));
