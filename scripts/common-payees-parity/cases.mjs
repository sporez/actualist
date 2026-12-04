// The common-payees plan: each case is a small world (payees and the transactions that use them,
// dated as day offsets from "today") and the question "which payees does Actual's
// common-payees-get return, in what order?". Pure input, no expectations.
export const TIME_ZONE = 'UTC';
// Actual's own test clock: under IS_TESTING monthUtils.currentDate() is always this day, so the
// 12-week window ends here. The Swift replay dates its rows from the real day by the same offsets.
export const TODAY = '2017-01-01';

const account = { id: 'acct-on', name: 'Checking' };
const payee = (id, name, extra = {}) => ({ id, name, ...extra });

// `uses`: payee id to day offsets (0 is today, -1 yesterday) of that payee's transactions.
const scenario = (id, description, { payees, uses, accounts = [account], extras = [] }) => ({
  id,
  kind: 'common',
  input: { description, accounts, payees, uses, extras },
});

const counts = (_payeeID, count, offset = -5) => Array.from({ length: count }, (_, index) => offset - index % 3);

export const CASES = [
  scenario('single-payee', 'one payee with one recent transaction', {
    payees: [payee('p-a', 'Alpha')],
    uses: { 'p-a': [-1] },
  }),
  scenario('no-transactions', 'payees without any transaction', {
    payees: [payee('p-a', 'Alpha'), payee('p-b', 'Beta')],
    uses: {},
  }),
  scenario('frequency-order', 'more transactions first', {
    payees: [payee('p-a', 'Alpha'), payee('p-b', 'Beta'), payee('p-c', 'Gamma')],
    uses: { 'p-a': counts('p-a', 1), 'p-b': counts('p-b', 3), 'p-c': counts('p-c', 2) },
  }),
  scenario('tie-by-name', 'equal counts fall back to the name', {
    payees: [payee('p-1', 'Zulu'), payee('p-2', 'alpha'), payee('p-3', 'Bravo')],
    uses: { 'p-1': [-1], 'p-2': [-1], 'p-3': [-1] },
  }),
  scenario('tie-id-against-name', 'equal counts where the id order differs from the name order', {
    payees: [payee('p-z-first', 'Alpha'), payee('p-a-last', 'Zulu')],
    uses: { 'p-z-first': [-1, -2], 'p-a-last': [-1, -2] },
  }),
  scenario('tie-case-only', 'names that differ only by case', {
    payees: [payee('p-1', 'apple'), payee('p-2', 'Apple'), payee('p-3', 'APPLE')],
    uses: { 'p-1': [-1], 'p-2': [-1], 'p-3': [-1] },
  }),
  scenario('window-boundary', 'transactions 83, 84 and 85 days ago', {
    // Names sort the other way round from the ids so a window that wrongly ranks the 84th day shows in the order.
    payees: [payee('p-83', 'Inside'), payee('p-84', 'Zed Edge'), payee('p-85', 'Alpha Outside')],
    uses: { 'p-83': [-83], 'p-84': [-84], 'p-85': [-85] },
  }),
  scenario('window-count-only-recent', 'only recent transactions count towards the order', {
    payees: [payee('p-old', 'Mostly Old'), payee('p-new', 'Recent')],
    uses: { 'p-old': [-1, -200, -201, -202, -203], 'p-new': [-1, -2] },
  }),
  scenario('limit-ten', 'twelve payees, ten are returned', {
    payees: Array.from({ length: 12 }, (_, index) => payee(`p-${String(index).padStart(2, '0')}`, `Payee ${String.fromCharCode(65 + index)}`)),
    uses: Object.fromEntries(Array.from({ length: 12 }, (_, index) => [`p-${String(index).padStart(2, '0')}`, counts('', 12 - index)])),
  }),
  scenario('limit-tie-at-edge', 'eleven payees with one transaction each', {
    payees: Array.from({ length: 11 }, (_, index) => payee(`p-${String(10 - index).padStart(2, '0')}`, `Payee ${String.fromCharCode(65 + index)}`)),
    uses: Object.fromEntries(Array.from({ length: 11 }, (_, index) => [`p-${String(10 - index).padStart(2, '0')}`, [-1]])),
  }),
  scenario('transfer-payee', 'a transfer payee used more than an ordinary one', {
    accounts: [account, { id: 'acct-on2', name: 'Savings' }],
    payees: [payee('p-shop', 'Shop'), payee('p-xfer', 'Transfer: Savings', { transferAccount: 'acct-on2' })],
    uses: { 'p-shop': [-1], 'p-xfer': [-1, -2, -3] },
  }),
  scenario('empty-name', 'a payee with a space for a name', {
    payees: [payee('p-space', ' '), payee('p-a', 'Alpha')],
    uses: { 'p-space': [-1, -2], 'p-a': [-1] },
  }),
  scenario('deleted-payee', 'a deleted payee with recent transactions', {
    payees: [payee('p-gone', 'Gone', { deleted: true }), payee('p-a', 'Alpha')],
    uses: { 'p-gone': [-1, -2], 'p-a': [-1] },
  }),
  scenario('deleted-transactions', 'deleted transactions do not count', {
    payees: [payee('p-a', 'Alpha'), payee('p-b', 'Beta')],
    uses: { 'p-a': [-1], 'p-b': [-1, -2, -3] },
    extras: [{ op: 'delete-transactions', payee: 'p-b', count: 2 }],
  }),
  scenario('merged-payee', 'transactions of a merged payee count for its target', {
    payees: [payee('p-target', 'Target'), payee('p-merged', 'Merged', { mergedInto: 'p-target' }), payee('p-other', 'Other')],
    uses: { 'p-target': [-1], 'p-merged': [-1, -2], 'p-other': [-1, -2] },
  }),
  scenario('split-transaction', 'a split parent and its children', {
    payees: [payee('p-parent', 'Parent Payee'), payee('p-child', 'Child Payee'), payee('p-other', 'Other')],
    uses: { 'p-other': [-1] },
    extras: [{ op: 'split', parent: 'p-parent', children: ['p-child', null], offset: -1 }],
  }),
  scenario('offbudget-and-closed', 'transactions in off-budget and closed accounts count', {
    accounts: [account, { id: 'acct-off', name: 'Brokerage', offbudget: true }, { id: 'acct-closed', name: 'Old', closed: true }],
    payees: [payee('p-off', 'Off'), payee('p-closed', 'Closed'), payee('p-on', 'On')],
    uses: {},
    extras: [
      { op: 'transactions', payee: 'p-off', account: 'acct-off', offsets: [-1, -2, -3] },
      { op: 'transactions', payee: 'p-closed', account: 'acct-closed', offsets: [-1, -2] },
      { op: 'transactions', payee: 'p-on', account: 'acct-on', offsets: [-1] },
    ],
  }),
  scenario('future-dated', 'transactions dated after today count', {
    payees: [payee('p-future', 'Future'), payee('p-a', 'Alpha')],
    uses: { 'p-future': [30, 60], 'p-a': [-1] },
  }),
  scenario('favorite-ignored', 'a favorite payee with fewer transactions is not ranked higher', {
    payees: [payee('p-fav', 'Favorite', { favorite: true }), payee('p-a', 'Alpha')],
    uses: { 'p-fav': [-1], 'p-a': [-1, -2] },
  }),
  scenario('no-payee-transactions', 'transactions without a payee are ignored', {
    payees: [payee('p-a', 'Alpha')],
    uses: { 'p-a': [-1] },
    extras: [{ op: 'transactions', payee: null, account: 'acct-on', offsets: [-1, -2, -3] }],
  }),
];
