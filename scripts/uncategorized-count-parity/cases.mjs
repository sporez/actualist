// The uncategorized-count plan: one synthetic world and, per transaction in it, the question
// "does Actual count this as uncategorized?". Pure input, no expectations; the runners record what
// Actual's own queries answer. Sources are listed in README.md.
export const TIME_ZONE = 'UTC';

export const WORLD = {
  accounts: [
    { id: 'acct-on', name: 'Checking' },
    { id: 'acct-on2', name: 'Savings' },
    { id: 'acct-off', name: 'Brokerage', offbudget: true },
    { id: 'acct-closed', name: 'Old Checking', closed: true },
    { id: 'acct-deleted', name: 'Gone Savings', deleted: true },
  ],
  payees: [
    { id: 'payee-shop', name: 'Shop' },
    { id: 'payee-to-on2', name: 'Transfer to Savings', transferAccount: 'acct-on2' },
    { id: 'payee-to-off', name: 'Transfer to Brokerage', transferAccount: 'acct-off' },
    { id: 'payee-to-closed', name: 'Transfer to Old Checking', transferAccount: 'acct-closed' },
    { id: 'payee-to-deleted', name: 'Transfer to Gone Savings', transferAccount: 'acct-deleted' },
    { id: 'payee-to-missing', name: 'Transfer to Never Synced', transferAccount: 'acct-missing' },
    { id: 'payee-merged', name: 'Merged Transfer', mergedInto: 'payee-to-on2' },
  ],
  categoryGroups: [{ id: 'grp-food', name: 'Food' }],
  categories: [
    { id: 'cat-food', name: 'Groceries', group: 'grp-food' },
    { id: 'cat-retired', name: 'Retired', group: 'grp-food', deleted: true, transferTo: 'cat-food' },
    { id: 'cat-lost', name: 'Lost', group: 'grp-food', deleted: true },
  ],
};

const row = (id, account, extra = {}) => ({
  id, account, date: '2026-09-10', amount: -1000, category: null, payee: null, ...extra,
});

// Each entry is one transaction row (Actual's schema fields) and the situation it stands for.
export const TRANSACTIONS = [
  ['uncategorized-plain', 'on-budget account, no category, no payee', row('t-plain', 'acct-on')],
  ['uncategorized-with-payee', 'on-budget account, ordinary payee', row('t-payee', 'acct-on', { payee: 'payee-shop' })],
  ['categorized', 'on-budget account with a live category', row('t-cat', 'acct-on', { category: 'cat-food' })],
  ['category-deleted-with-transfer', 'category deleted with a transfer category', row('t-cat-mapped', 'acct-on', { category: 'cat-retired' })],
  ['category-deleted-no-transfer', 'category deleted without a transfer category', row('t-cat-lost', 'acct-on', { category: 'cat-lost' })],
  ['category-empty-text', 'category stored as empty text', { ...row('t-cat-empty', 'acct-on'), forceCategory: '' }],
  ['offbudget-account', 'off-budget account, no category', row('t-off', 'acct-off')],
  ['transfer-to-onbudget', 'transfer to another on-budget account', row('t-xfer-on', 'acct-on', { payee: 'payee-to-on2' })],
  ['transfer-to-offbudget', 'transfer to an off-budget account', row('t-xfer-off', 'acct-on', { payee: 'payee-to-off' })],
  ['transfer-to-closed-account', 'transfer to a closed on-budget account', row('t-xfer-closed', 'acct-on', { payee: 'payee-to-closed' })],
  ['transfer-to-deleted-account', 'transfer payee whose account is deleted', row('t-xfer-deleted', 'acct-on', { payee: 'payee-to-deleted' })],
  ['transfer-to-missing-account', 'transfer payee whose account has no row', row('t-xfer-missing', 'acct-on', { payee: 'payee-to-missing' })],
  ['transfer-via-merged-payee', 'payee merged into an on-budget transfer payee', row('t-xfer-merged', 'acct-on', { payee: 'payee-merged' })],
  ['offbudget-to-onbudget-transfer', 'off-budget account, transfer to an on-budget account', row('t-off-xfer-on', 'acct-off', { payee: 'payee-to-on2' })],
  ['closed-account', 'closed on-budget account, no category', row('t-closed', 'acct-closed')],
  ['deleted-transaction', 'deleted transaction', { ...row('t-dead', 'acct-on'), deleted: true }],
  ['future-dated', 'dated far in the future', row('t-future', 'acct-on', { date: '2099-01-15' })],
  ['starting-balance', 'starting balance flag, no category', row('t-start', 'acct-on', { starting_balance_flag: 1 })],
  ['reconciled', 'reconciled, no category', row('t-recon', 'acct-on', { cleared: 1, reconciled: 1 })],
  ['zero-amount', 'zero amount, no category', row('t-zero', 'acct-on', { amount: 0 })],
  ['split-parent', 'split parent', row('t-split', 'acct-on', { is_parent: 1, amount: -3000 })],
  ['split-child-uncategorized', 'split child without a category', row('t-split-a', 'acct-on', { is_child: 1, parent_id: 't-split', amount: -1000 })],
  ['split-child-categorized', 'split child with a category', row('t-split-b', 'acct-on', { is_child: 1, parent_id: 't-split', amount: -2000, category: 'cat-food' })],
  ['split-child-deleted', 'deleted split child', { ...row('t-split-c', 'acct-on', { is_child: 1, parent_id: 't-split', amount: 0 }), deleted: true }],
  ['split-parent-deleted', 'deleted split parent', { ...row('t-split-dead', 'acct-on', { is_parent: 1, amount: -500 }), deleted: true }],
  ['split-child-of-deleted-parent', 'live child of a deleted split parent', row('t-split-dead-a', 'acct-on', { is_child: 1, parent_id: 't-split-dead', amount: -500 })],
  ['offbudget-split-child', 'uncategorized child of an off-budget split', row('t-off-split-a', 'acct-off', { is_child: 1, parent_id: 't-off-split', amount: -400 })],
  ['offbudget-split-parent', 'off-budget split parent', row('t-off-split', 'acct-off', { is_parent: 1, amount: -400 })],
];

export const CASES = [
  ...TRANSACTIONS.map(([id, description, row]) => ({
    id, kind: 'transaction', input: { description, row },
  })),
  { id: 'total-count', kind: 'total', input: { what: 'count' } },
  { id: 'total-balance', kind: 'total', input: { what: 'balance' } },
];
