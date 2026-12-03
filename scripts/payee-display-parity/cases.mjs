// The synthetic budget both runners see. Every transaction is one case.
export const TIME_ZONE = 'UTC';

export const ACCOUNTS = [
  { id: 'checking', name: 'Checking' },
  { id: 'savings', name: 'Savings' },
  { id: 'vacation', name: 'Vacation', closed: 1 },
  { id: 'gone', name: 'Gone', tombstone: 1 },
];

export const PAYEES = [
  { id: 'grocer', name: 'Grocer' },
  { id: 'padded', name: '  Market  ' },
  { id: 'nameless', name: '' },
  { id: 'spaces', name: '   ' },
  { id: 'null-name', name: null },
  { id: 'xfer-savings', name: '', transfer_acct: 'savings' },
  { id: 'xfer-savings-named', name: 'Old nickname', transfer_acct: 'savings' },
  { id: 'xfer-savings-spaces', name: '   ', transfer_acct: 'savings' },
  { id: 'xfer-vacation', name: '', transfer_acct: 'vacation' },
  { id: 'xfer-gone', name: '', transfer_acct: 'gone' },
  { id: 'xfer-gone-named', name: 'Ghost', transfer_acct: 'gone' },
  { id: 'xfer-missing', name: 'Nowhere', transfer_acct: 'no-such-account' },
  { id: 'xfer-blank-link', name: 'Blank link', transfer_acct: '' },
  { id: 'deleted', name: 'Retired', tombstone: 1 },
  { id: 'merged', name: 'Old Shop', tombstone: 1, mapsTo: 'grocer' },
];

const single = (id, payee, extra = {}) => ({ id, payee, ...extra });
const split = (id, childPayees, parentPayee = null) => [
  { id, payee: parentPayee, is_parent: 1 },
  ...childPayees.map((payee, index) => ({ id: `${id}.${index + 1}`, payee, is_child: 1, parent_id: id })),
];

export const TRANSACTIONS = [
  ...PAYEES.map(payee => single(`t-${payee.id}`, payee.id)),
  single('t-none', null),
  single('t-none-imported', null, { imported_payee: 'BANK TEXT' }),
  single('t-unknown', 'no-such-payee'),
  single('t-gone-imported', 'xfer-gone', { imported_payee: 'BANK TEXT' }),
  ...split('s-no-payee', [null, null]),
  ...split('s-parent-payee-only', [null, null], 'grocer'),
  ...split('s-one-payee', ['grocer', 'grocer']),
  ...split('s-two-payees', ['grocer', 'grocer', 'padded']),
  ...split('s-tie', ['padded', 'grocer']),
  ...split('s-gone-most', ['xfer-gone', 'xfer-gone', 'grocer']),
  ...split('s-gone-fewest', ['grocer', 'grocer', 'xfer-gone']),
  ...split('s-deleted-only', ['deleted', 'deleted']),
  ...split('s-nameless-only', ['nameless', 'nameless']),
  ...split('s-nameless-most', ['nameless', 'nameless', 'grocer']),
  ...split('s-transfer-most', ['xfer-savings', 'grocer', 'xfer-savings']),
];
