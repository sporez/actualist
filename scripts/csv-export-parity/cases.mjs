// The plan of the CSV export oracle: the synthetic world, every case's rows and the export each case
// asks Actual for. It decides no expected outcome; the CSV text comes only from running Actual's
// real `transactions-export-query` handler (generate.mjs). README.md has the flow.

export const TIME_ZONE = 'UTC';
export const DATE = '2026-01-15';

// Shared by every case. The server runner builds it with upstream's own db functions, in this
// order: groups, categories, accounts, payees, merges, then the deletions.
export const WORLD = {
  accounts: [
    { id: 'acct-a', name: 'Checking' },
    { id: 'acct-b', name: 'Savings' },
    { id: 'acct-off', name: 'Brokerage (Off Budget)', offbudget: true },
    { id: 'acct-closed', name: 'Old Card', closed: true },
    { id: 'acct-fx', name: '=Formula Account' },
    { id: 'acct-uni', name: 'Compte Chèque 💳 東京' },
    { id: 'acct-q', name: 'Joint, "Main"' },
    { id: 'acct-gone', name: 'Deleted Account', deleted: true },
  ],
  categoryGroups: [
    { id: 'g-bills', name: 'Bills' },
    { id: 'g-fun', name: 'Fun, Games' },
    { id: 'g-income', name: 'Income', isIncome: true },
    { id: 'g-gone', name: 'Retired', deleted: true },
    { id: 'g-fx', name: '=Group' },
    { id: 'g-uni', name: 'Café ☕' },
    { id: 'g-hidden', name: 'Hidden Group', hidden: true },
  ],
  categories: [
    { id: 'c-rent', name: 'Rent', group: 'g-bills' },
    { id: 'c-util', name: 'Utilities', group: 'g-bills' },
    { id: 'c-quote', name: 'Say "Hi", ok', group: 'g-bills' },
    { id: 'c-games', name: 'Games', group: 'g-fun' },
    { id: 'c-salary', name: 'Salary', group: 'g-income' },
    { id: 'c-fx', name: '+Plus Category', group: 'g-fx' },
    { id: 'c-uni', name: 'Épicerie', group: 'g-uni' },
    { id: 'c-hidden', name: 'Hidden Category', group: 'g-hidden', hidden: true },
    { id: 'c-orph', name: 'Orphaned', group: 'g-gone' },
    { id: 'c-old', name: 'Old Category', group: 'g-bills', deleted: true, transferTo: 'c-rent' },
    { id: 'c-gone', name: 'Gone Category', group: 'g-bills', deleted: true },
  ],
  payees: [
    { id: 'p-grocer', name: 'Grocer' },
    { id: 'p-landlord', name: 'Landlord' },
    { id: 'p-comma', name: 'Smith, John "JJ"' },
    { id: 'p-eq', name: '=1+1' },
    { id: 'p-plus', name: '+1 Plus' },
    { id: 'p-minus', name: '-Minus' },
    { id: 'p-at', name: '@Handle' },
    { id: 'p-tab', name: '\tTabbed' },
    { id: 'p-cr', name: '\rReturn' },
    { id: 'p-space', name: ' =Spaced' },
    { id: 'p-uni', name: 'Café Münster 東京 🛒' },
    { id: 'p-nl', name: 'Line\nBreak' },
    { id: 'p-empty', name: '' },
    { id: 'p-transfer-a', name: '', transferAccount: 'acct-a' },
    { id: 'p-transfer-b', name: '', transferAccount: 'acct-b' },
    { id: 'p-transfer-off', name: '', transferAccount: 'acct-off' },
    { id: 'p-transfer-gone', name: '', transferAccount: 'acct-gone' },
    { id: 'p-gone', name: 'Deleted Payee', deleted: true },
    { id: 'p-older', name: 'Older Grocer', mergedInto: 'p-old' },
    { id: 'p-old', name: 'Old Grocer', mergedInto: 'p-grocer' },
  ],
};

// A row as db.insertTransaction takes it. `deleted` tombstones it after the insert.
const DEFAULTS = {
  account: 'acct-a',
  date: '2026-01-15',
  amount: -1000,
  payee: null,
  category: null,
  notes: null,
  cleared: false,
  reconciled: false,
};

const row = (id, fields = {}) => ({ id, ...DEFAULTS, ...fields });

// A split family: the parent carries the total, the children the shares, with the negative
// sort_order Actual gives new splits.
function family(parentID, parentFields, children) {
  const total = parentFields.amount ?? children.reduce((sum, child) => sum + (child.amount ?? 0), 0);
  const shared = { account: parentFields.account ?? 'acct-a', date: parentFields.date ?? '2026-01-15' };
  return [
    row(parentID, { ...parentFields, amount: total, is_parent: true }),
    ...children.map((child, index) =>
      row(child.id ?? `${parentID}-k${index + 1}`, {
        ...shared,
        cleared: parentFields.cleared ?? false,
        reconciled: parentFields.reconciled ?? false,
        sort_order: -(index + 1),
        ...child,
        is_child: true,
        parent_id: parentID,
      }),
    ),
  ];
}

// A row without its own sort_order takes a descending one in input order.
function withSortOrder(rows) {
  return rows.map((item, index) => ('sort_order' in item ? item : { ...item, sort_order: 1000 - index }));
}

const ACCOUNT_EXPORT = account => ({ kind: 'account', account });

function kase(id, description, rows, extra = {}) {
  return {
    id,
    description,
    rows: withSortOrder(rows),
    prefs: extra.prefs ?? [],
    export: extra.export ?? ACCOUNT_EXPORT(extra.account ?? 'acct-a'),
  };
}

// mulberry32, so the seeded cases are the same on every run.
function random(seed) {
  let state = seed >>> 0;
  return () => {
    state = (state + 0x6d2b79f5) >>> 0;
    let t = state;
    t = Math.imul(t ^ (t >>> 15), t | 1);
    t ^= t + Math.imul(t ^ (t >>> 7), t | 61);
    return ((t ^ (t >>> 14)) >>> 0) / 4294967296;
  };
}

const pick = (next, list) => list[Math.floor(next() * list.length)];

function seededOrdering(index) {
  const next = random(0x5eed + index);
  const dates = ['2026-03-01', '2026-03-02', '2026-03-02', '2026-03-05'];
  const orders = [null, 5, 5, 3, 0, -1, 100, 100.5];
  const payees = [null, 'p-grocer', 'p-landlord', 'p-comma', 'p-uni', 'p-transfer-b', 'p-gone', 'p-old'];
  const categories = [null, 'c-rent', 'c-games', 'c-salary', 'c-old', 'c-gone', 'c-quote'];
  const notes = [null, null, '', 'groceries', 'a,b', '"quoted"', '=1+1', 'two\nlines'];
  const amounts = [-1, 1, 0, -2599, 12000, 7, -100050, 99];
  const used = new Set();
  const nextID = () => {
    let id;
    do {
      id = `r${index}-${Math.floor(next() * 46656).toString(36)}`;
    } while (used.has(id));
    used.add(id);
    return id;
  };
  const rows = [];
  for (let count = 0; count < 12; count += 1) {
    const id = nextID();
    const date = pick(next, dates);
    rows.push(row(id, {
      date,
      amount: pick(next, amounts),
      payee: pick(next, payees),
      category: pick(next, categories),
      notes: pick(next, notes),
      cleared: next() < 0.4,
      reconciled: next() < 0.2,
      sort_order: pick(next, orders),
      ...(next() < 0.12 ? { starting_balance_flag: true } : {}),
    }));
  }
  if (index % 2 === 0) {
    const parent = nextID();
    const date = pick(next, dates);
    rows.push(...family(parent, { date, sort_order: pick(next, orders), notes: pick(next, notes) }, [
      { id: nextID(), amount: -400, payee: 'p-grocer', category: 'c-rent', notes: pick(next, notes) },
      { id: nextID(), amount: -600, payee: 'p-landlord', category: 'c-games' },
    ]));
  }
  return kase(`order-seeded-${String(index).padStart(2, '0')}`, `Twelve rows with tied dates, tied and missing sort orders${index % 2 === 0 ? ' and a split' : ''}`, rows);
}

const TRIGGERS = [
  ['equals', '=1+1'], ['plus', '+1'], ['minus', '-2'], ['at', '@SUM(1)'], ['tab', '\tindented'], ['cr', '\rreturn'],
  ['space-then-equals', ' =1+1'], ['trailing-equals', '1+1='], ['apostrophe', "'=1+1"], ['negative-number', '-25'],
];

export const CASES = [
  // Plain rows
  kase('plain-single', 'One categorized, cleared row', [
    row('t1', { payee: 'p-grocer', category: 'c-rent', notes: 'monthly', cleared: true }),
  ]),
  kase('plain-same-day-sort-order', 'Three rows on one day take their order from sort_order', [
    row('t1', { payee: 'p-grocer', sort_order: 30 }),
    row('t2', { payee: 'p-landlord', sort_order: 20 }),
    row('t3', { payee: 'p-comma', sort_order: 10 }),
  ]),
  kase('plain-dates-descending', 'Rows inserted oldest first come out newest first', [
    row('t1', { date: '2025-12-30', notes: 'old' }),
    row('t2', { date: '2026-01-02', notes: 'middle' }),
    row('t3', { date: '2026-01-20', notes: 'new' }),
    row('t4', { date: '2026-01-02', notes: 'middle two', sort_order: 5 }),
  ]),
  kase('amounts-signs-and-places', 'Negative, positive, zero and every length of fraction', [
    ...[-1, 1, 0, 5, 10, -10, 29, 70, 100, 107, 1050, -123456, 123456789, -99999999].map((amount, index) =>
      row(`t${index + 1}`, { amount, notes: String(amount) })),
  ]),
  kase('amounts-large', 'Amounts of ten to fourteen digits', [
    row('t1', { amount: 99999999999, notes: 'ten digits' }),
    row('t2', { amount: -99999999999 }),
    row('t3', { amount: 123456789012345, notes: 'fifteen digits' }),
    row('t4', { amount: -4503599627370495, notes: 'just under 2^52' }),
  ]),
  kase('amounts-near-js-limit', 'Amounts at the largest integer JavaScript holds exactly', [
    row('t1', { amount: 9007199254740991, notes: '2^53 - 1' }),
    row('t2', { amount: -9007199254740991 }),
    row('t3', { amount: 9007199254740990, notes: 'ends in 0' }),
  ]),
  kase('amounts-null', 'A row whose stored amount is NULL', [
    row('t1', { amount: null, notes: 'null amount' }),
    row('t2', { amount: 0, notes: 'zero amount' }),
  ]),
  kase('cleared-states', 'Not cleared, cleared, reconciled, both, and NULL flags', [
    row('t1', { notes: 'neither' }),
    row('t2', { cleared: true, notes: 'cleared' }),
    row('t3', { reconciled: true, notes: 'reconciled' }),
    row('t4', { cleared: true, reconciled: true, notes: 'both' }),
    row('t5', { cleared: null, reconciled: null, notes: 'null flags' }),
    row('t6', { cleared: true, reconciled: null, notes: 'cleared, null reconciled' }),
  ]),

  // Notes
  kase('notes-null-and-empty', 'NULL, empty and blank notes', [
    row('t1', { notes: null }), row('t2', { notes: '' }), row('t3', { notes: ' ' }), row('t4', { notes: '  padded  ' }),
  ]),
  kase('notes-quoting', 'Commas, quotes, line breaks and their mixes', [
    row('t1', { notes: 'a,b' }),
    row('t2', { notes: 'say "hi"' }),
    row('t3', { notes: '"' }),
    row('t4', { notes: 'line one\nline two' }),
    row('t5', { notes: 'line one\r\nline two' }),
    row('t6', { notes: 'before\rafter' }),
    row('t7', { notes: 'all, of "it"\r\nat once\n' }),
    row('t8', { notes: ',' }),
    row('t9', { notes: '""' }),
  ]),
  kase('notes-formula-triggers', 'Notes that start like a spreadsheet formula', TRIGGERS.map(([name, notes], index) =>
    row(`t${index + 1}`, { notes, payee: null, amount: -(index + 1) * 100 }))),
  kase('notes-unicode', 'Accents, CJK, emoji, right-to-left text and combining marks', [
    row('t1', { notes: 'Café — crème brûlée' }),
    row('t2', { notes: '東京タワー 🗼' }),
    row('t3', { notes: 'שלום עולם مرحبا' }),
    row('t4', { notes: 'é combining and é precomposed' }),
    row('t5', { notes: 'zero​width and nbsp' }),
    row('t6', { notes: '😀👨‍👩‍👧‍👦' }),
  ]),
  kase('notes-long', 'A note of 5,000 characters with commas', [
    row('t1', { notes: Array.from({ length: 500 }, (_, index) => `part ${index}, `).join('') }),
  ]),

  // Payees
  kase('payee-plain', 'A payee, a missing payee, and an empty payee name', [
    row('t1', { payee: 'p-grocer' }), row('t2', { payee: null }), row('t3', { payee: 'p-empty' }),
  ]),
  kase('payee-formula-triggers', 'Payee names that start like a formula', [
    ...['p-eq', 'p-plus', 'p-minus', 'p-at', 'p-tab', 'p-cr', 'p-space'].map((payee, index) =>
      row(`t${index + 1}`, { payee })),
  ]),
  kase('payee-quoting-and-unicode', 'Payee names with commas, quotes, a line break and Unicode', [
    row('t1', { payee: 'p-comma' }), row('t2', { payee: 'p-nl' }), row('t3', { payee: 'p-uni' }),
  ]),
  kase('payee-deleted-and-missing', 'A deleted payee and a payee id that does not exist', [
    row('t1', { payee: 'p-gone' }), row('t2', { payee: 'p-never-existed' }),
  ]),
  kase('payee-merged', 'Merged payees read as the payee they were merged into, also through a chain', [
    row('t1', { payee: 'p-old' }), row('t2', { payee: 'p-older' }), row('t3', { payee: 'p-grocer' }),
  ]),
  kase('payee-imported-only', 'A row with no payee but an imported payee text', [
    row('t1', { payee: null, imported_payee: 'ACME STORE 0042' }),
  ]),

  // Categories
  kase('category-plain', 'Expense, income and uncategorized rows', [
    row('t1', { category: 'c-rent' }), row('t2', { category: 'c-salary', amount: 250000 }), row('t3', { category: null }),
  ]),
  kase('category-formula-triggers', 'A group and a category that start like a formula', [
    row('t1', { category: 'c-fx' }),
  ]),
  kase('category-quoting-and-unicode', 'Commas and quotes in the group and category names, and Unicode', [
    row('t1', { category: 'c-quote' }), row('t2', { category: 'c-games' }), row('t3', { category: 'c-uni' }),
  ]),
  kase('category-deleted-with-transfer', 'A deleted category reads as the one it was transferred to', [
    row('t1', { category: 'c-old' }),
  ]),
  kase('category-deleted-without-transfer', 'A deleted category with no transfer, and a category id that does not exist', [
    row('t1', { category: 'c-gone' }), row('t2', { category: 'c-never-existed' }),
  ]),
  kase('category-in-deleted-group', 'A live category whose group is deleted', [
    row('t1', { category: 'c-orph' }),
  ]),
  kase('category-hidden', 'A hidden category in a hidden group', [
    row('t1', { category: 'c-hidden' }),
  ]),

  // Splits
  kase('split-two-children', 'A parent and two children', family('s1', { payee: 'p-grocer', notes: 'weekly shop' }, [
    { amount: -3000, category: 'c-rent', payee: 'p-grocer' },
    { amount: -2000, category: 'c-games', payee: 'p-landlord', notes: 'game' },
  ])),
  kase('split-three-children', 'Three children with and without notes, payees and categories', family('s1', { payee: 'p-grocer', notes: 'big shop' }, [
    { amount: -1000, category: 'c-rent', notes: 'one' },
    { amount: -2000, category: null },
    { amount: -3000, category: 'c-util', payee: 'p-comma', notes: 'three, with comma' },
  ])),
  kase('split-null-notes', 'Split parent and children with NULL notes', family('s1', { notes: null }, [
    { amount: -500, notes: null }, { amount: -500, notes: '' },
  ])),
  kase('split-formula-notes', 'Notes starting like a formula on a parent and on a child', family('s1', { notes: '=parent' }, [
    { amount: -500, notes: '=child' }, { amount: -500, notes: '+child two' },
  ])),
  kase('split-unbalanced', 'Children that do not add up to the parent', family('s1', { amount: -5000 }, [
    { amount: -1000, category: 'c-rent' }, { amount: -1000, category: 'c-games' },
  ])),
  kase('split-transfer-child', 'A child that is a transfer to another account', [
    ...family('s1', { payee: 'p-grocer' }, [
      { amount: -3000, category: 'c-rent' },
      { amount: -2000, payee: 'p-transfer-b', category: null, transfer_id: 'x1' },
    ]),
    row('x1', { account: 'acct-b', amount: 2000, payee: 'p-transfer-a', transfer_id: 's1-k2', is_child: false }),
  ]),
  kase('split-reconciled-and-cleared', 'A reconciled parent with cleared children, and a cleared parent', [
    ...family('s1', { reconciled: true, cleared: true }, [{ amount: -100 }, { amount: -200, reconciled: true }]),
    ...family('s2', { cleared: true, date: '2026-01-14' }, [{ amount: -100, cleared: true }, { amount: -200, cleared: false }]),
  ]),
  kase('split-single-child', 'A split with one child', family('s1', {}, [{ amount: -1000, category: 'c-rent' }])),
  kase('split-two-families', 'Two splits and a plain row in one account', [
    ...family('s1', { date: '2026-01-15', notes: 'first' }, [{ amount: -100 }, { amount: -200 }, { amount: -300 }]),
    row('t1', { date: '2026-01-15', notes: 'plain', sort_order: 500 }),
    ...family('s2', { date: '2026-01-14', notes: 'second' }, [{ amount: -10 }, { amount: -20 }]),
  ]),
  kase('split-children-order-by-sort-order', 'Children inserted in id order but ordered by sort_order', family('s1', {}, [
    { id: 's1-a', amount: -100, sort_order: -3, notes: 'a' },
    { id: 's1-b', amount: -200, sort_order: -1, notes: 'b' },
    { id: 's1-c', amount: -300, sort_order: -2, notes: 'c' },
  ])),
  kase('split-children-tied-sort-order', 'Children with the same sort_order are ordered by id', family('s1', {}, [
    { id: 's1-z', amount: -100, sort_order: -1, notes: 'z' },
    { id: 's1-a', amount: -200, sort_order: -1, notes: 'a' },
    { id: 's1-m', amount: -300, sort_order: -1, notes: 'm' },
  ])),
  kase('split-child-between-other-rows', 'A plain row whose sort_order lies between the parent and its children', [
    ...family('s1', { sort_order: 1000 }, [{ amount: -100, sort_order: -1 }, { amount: -200, sort_order: -2 }]),
    row('t1', { sort_order: 500, notes: 'between' }),
  ]),
  kase('split-child-before-parent', 'A child whose sort_order is higher than its parent', [
    ...family('s1', { sort_order: 10 }, [{ amount: -100, sort_order: 50 }, { amount: -200, sort_order: 5 }]),
  ]),
  kase('split-parent-stored-category', 'A parent that has a category stored', [
    ...family('s1', { category: 'c-rent' }, [{ amount: -100, category: 'c-games' }, { amount: -200 }]),
  ]),
  kase('split-parent-no-children', 'A split parent whose children are all gone', [
    row('s1', { is_parent: true, amount: -1500, notes: 'empty split' }),
  ]),
  kase('split-deleted-child', 'A deleted child of a live parent', [
    ...family('s1', {}, [{ amount: -100 }, { amount: -200, deleted: true }, { amount: -300 }]),
  ]),
  kase('split-orphan-child-of-deleted-parent', 'A live child whose parent is deleted', [
    ...family('s1', { deleted: true }, [{ amount: -100, notes: 'orphan' }]),
  ]),
  kase('split-child-without-parent-id', 'A child row with no parent id', [
    row('s1', { is_child: true, parent_id: null, amount: -100, notes: 'no parent' }),
  ]),
  kase('split-child-other-date', 'A child dated differently from its parent', [
    ...family('s1', { date: '2026-01-15' }, [{ amount: -100 }, { amount: -200, date: '2026-01-10' }]),
  ]),

  // Transfers
  kase('transfer-between-accounts', 'A transfer: both legs are in the database, one account is exported', [
    row('t1', { amount: -5000, payee: 'p-transfer-b', transfer_id: 't2', notes: 'to savings' }),
    row('t2', { account: 'acct-b', amount: 5000, payee: 'p-transfer-a', transfer_id: 't1' }),
  ]),
  kase('transfer-from-other-account', 'The receiving leg of a transfer', [
    row('t1', { account: 'acct-b', amount: -5000, payee: 'p-transfer-a', transfer_id: 't2' }),
    row('t2', { amount: 5000, payee: 'p-transfer-b', transfer_id: 't1' }),
  ], { account: 'acct-a' }),
  kase('transfer-to-off-budget', 'A transfer to an off-budget account that keeps a category', [
    row('t1', { amount: -5000, payee: 'p-transfer-off', category: 'c-rent', transfer_id: 't2' }),
    row('t2', { account: 'acct-off', amount: 5000, payee: 'p-transfer-a', transfer_id: 't1' }),
  ]),
  kase('transfer-to-deleted-account', 'A transfer payee whose account is deleted', [
    row('t1', { amount: -5000, payee: 'p-transfer-gone' }),
  ]),
  kase('transfer-leg-with-category', 'A transfer leg that also has a category stored', [
    row('t1', { amount: -5000, payee: 'p-transfer-b', category: 'c-games', transfer_id: 't2' }),
    row('t2', { account: 'acct-b', amount: 5000, payee: 'p-transfer-a', transfer_id: 't1' }),
  ]),

  // Accounts
  kase('account-off-budget', 'An off-budget account, with and without categories', [
    row('t1', { account: 'acct-off', amount: 12345, payee: 'p-grocer', category: 'c-salary' }),
    row('t2', { account: 'acct-off', amount: -2345, payee: null, category: null }),
  ], { account: 'acct-off' }),
  kase('account-closed', 'A closed account', [
    row('t1', { account: 'acct-closed', amount: -2000, payee: 'p-grocer' }),
  ], { account: 'acct-closed' }),
  kase('account-formula-name', 'An account named like a formula', [
    row('t1', { account: 'acct-fx', payee: 'p-grocer' }),
  ], { account: 'acct-fx' }),
  kase('account-unicode-name', 'An account name with accents, CJK and an emoji', [
    row('t1', { account: 'acct-uni', payee: 'p-uni' }),
  ], { account: 'acct-uni' }),
  kase('account-quoting-name', 'An account name with a comma and quotes', [
    row('t1', { account: 'acct-q', payee: 'p-grocer' }),
  ], { account: 'acct-q' }),
  kase('account-other-rows-excluded', 'Rows of other accounts are not exported', [
    row('t1', { notes: 'in account' }),
    row('t2', { account: 'acct-b', notes: 'other account' }),
    row('t3', { account: 'acct-off', notes: 'off budget' }),
  ]),
  kase('account-empty', 'An account with no transactions', []),
  kase('account-only-deleted-rows', 'An account whose transactions are all deleted', [
    row('t1', { deleted: true }), row('t2', { deleted: true }),
  ]),
  kase('account-deleted-rows-excluded', 'Deleted rows next to live ones', [
    row('t1', { notes: 'live' }), row('t2', { notes: 'deleted', deleted: true }), row('t3', { notes: 'live two' }),
  ]),

  // Dates
  kase('dates-edge-days', 'Year ends, a leap day and far dates', [
    ...['2026-12-31', '2026-01-01', '2024-02-29', '1999-12-31', '2099-12-31', '2026-02-28', '2026-03-01', '1995-01-01'].map(
      (date, index) => row(`t${index + 1}`, { date, notes: date })),
  ]),

  // Ordering
  kase('order-starting-balance-flag', 'A starting balance row sorts after the others of its day', [
    row('t1', { starting_balance_flag: true, amount: 100000, payee: 'p-grocer', sort_order: 900, notes: 'Starting Balance' }),
    row('t2', { sort_order: 100, notes: 'ordinary' }),
    row('t3', { date: '2026-01-14', notes: 'earlier' }),
  ]),
  kase('order-null-and-fractional-sort-order', 'NULL, fractional and negative sort_order on one day', [
    row('t1', { sort_order: null, notes: 'null a' }),
    row('t2', { sort_order: 1.5, notes: 'one and a half' }),
    row('t3', { sort_order: -0.5, notes: 'minus half' }),
    row('t4', { sort_order: null, notes: 'null b' }),
    row('t5', { sort_order: 0, notes: 'zero' }),
    row('t6', { sort_order: 1.25, notes: 'one and a quarter' }),
  ]),
  kase('order-id-ties', 'Equal sort_order on one day: ids decide', [
    ...['b', 'B', 'a10', 'a2', 'a1', '10', '9', 'Z', '_x'].map(id => row(id, { sort_order: 7, notes: id })),
  ]),
  ...Array.from({ length: 10 }, (_, index) => seededOrdering(index)),

  // Schedules
  kase('schedule-linked', 'Transactions linked to a schedule', [
    row('t1', { schedule: 'sched-1', payee: 'p-landlord', amount: -120000, notes: 'rent' }),
    row('t2', { schedule: 'sched-gone', notes: 'link to a schedule that does not exist' }),
  ]),

  // Currency and preferences
  kase('currency-zero-decimal', 'A budget set to a zero-decimal currency: Actual still writes two places', [
    row('t1', { amount: 150000, notes: '1,500 yen as 150000' }),
    row('t2', { amount: -1000 }),
    row('t3', { amount: 5 }),
  ], { prefs: [{ id: 'defaultCurrencyCode', value: 'JPY' }] }),
  kase('preferences-format-ignored', 'Number format and hide-fraction preferences do not change the file', [
    row('t1', { amount: -123456 }), row('t2', { amount: 1050 }),
  ], { prefs: [{ id: 'numberFormat', value: 'dot-comma' }, { id: 'hideFraction', value: 'true' }, { id: 'dateFormat', value: 'dd/MM/yyyy' }] }),

  // A month of realistic rows
  kase('realistic-month', 'A month with a split, transfer, income, formula-looking and quoted rows', [
    row('t1', { date: '2026-01-31', amount: 450000, payee: 'p-landlord', category: 'c-salary', notes: 'pay, january', cleared: true }),
    row('t2', { date: '2026-01-30', amount: -9999, payee: 'p-uni', category: 'c-uni', notes: 'week ending 30th', cleared: true }),
    row('t3', { date: '2026-01-29', amount: -120000, payee: 'p-landlord', category: 'c-rent', notes: '=rent', reconciled: true }),
    ...family('s1', { date: '2026-01-29', payee: 'p-grocer', notes: 'costco', cleared: true }, [
      { amount: -8000, category: 'c-rent', notes: 'bulk' }, { amount: -2000, category: 'c-games', notes: 'toy' },
    ]),
    row('t4', { date: '2026-01-28', amount: -5000, payee: 'p-transfer-b', transfer_id: 't5', cleared: true }),
    row('t5', { date: '2026-01-28', account: 'acct-b', amount: 5000, payee: 'p-transfer-a', transfer_id: 't4' }),
    row('t6', { date: '2026-01-15', amount: -2599, payee: 'p-comma', category: 'c-quote', notes: 'line\nbreak' }),
    row('t7', { date: '2026-01-02', amount: 0, payee: null, notes: null }),
  ]),
];

// Exports Actual offers that Actualist cannot make. They run through the same real handler
// and are recorded, not replayed.
const SEEDED_OPTIONS = {
  rows: [
    ...family('s1', { date: '2026-01-15', payee: 'p-grocer', notes: 'shop' }, [
      { amount: -3000, category: 'c-rent', payee: 'p-grocer' },
      { amount: -2000, category: 'c-games', payee: 'p-landlord' },
    ]),
    row('t1', { date: '2026-01-14', amount: -1500, payee: 'p-grocer', category: 'c-rent', notes: 'milk, eggs', sort_order: 900 }),
    row('t2', { date: '2026-01-13', amount: 250000, payee: 'p-landlord', category: 'c-salary', notes: 'pay', cleared: true }),
    row('t3', { date: '2026-01-12', account: 'acct-b', amount: -700, payee: 'p-uni', category: 'c-uni', notes: 'savings row', reconciled: true }),
    row('t4', { date: '2026-01-11', account: 'acct-off', amount: 1200, payee: null, notes: 'off budget row' }),
    row('t5', { date: '2026-01-10', account: 'acct-closed', amount: -300, payee: 'p-grocer', notes: 'closed account row' }),
    row('t6', { date: '2026-01-09', account: 'acct-gone', amount: -100, payee: 'p-grocer', notes: 'deleted account row' }),
    row('t7', { date: '2026-01-08', amount: -4200, payee: 'p-transfer-b', transfer_id: 't8', notes: 'transfer' }),
    row('t8', { date: '2026-01-08', account: 'acct-b', amount: 4200, payee: 'p-transfer-a', transfer_id: 't7' }),
  ],
};

const only = (id, description, exportSpec) => ({
  id, description, rows: withSortOrder(SEEDED_OPTIONS.rows), prefs: [], export: exportSpec,
});

export const ORACLE_ONLY_CASES = [
  only('all-accounts', "Actual's All Accounts page: every account in one file", { kind: 'view' }),
  only('on-budget-accounts', "Actual's On Budget page", { kind: 'view', view: 'onbudget' }),
  only('off-budget-accounts', "Actual's Off Budget page", { kind: 'view', view: 'offbudget' }),
  only('closed-accounts', "Actual's Closed Accounts page", { kind: 'view', view: 'closed' }),
  only('search-payee', 'The account page with a search for a payee name', { kind: 'account', account: 'acct-a', search: 'Grocer' }),
  only('search-notes', 'The account page with a search for note text', { kind: 'account', account: 'acct-a', search: 'milk' }),
  only('search-amount', 'The account page with a search for an amount', { kind: 'account', account: 'acct-a', search: '15' }),
  only('search-no-match', 'A search that matches nothing', { kind: 'account', account: 'acct-a', search: 'no such text anywhere' }),
  only('filter-category', 'The account page filtered by category', {
    kind: 'account', account: 'acct-a', conditions: [{ field: 'category', op: 'is', value: 'c-rent' }],
  }),
  only('filter-date-range', 'The account page filtered to a date range', {
    kind: 'account', account: 'acct-a',
    conditions: [{ field: 'date', op: 'gte', value: '2026-01-13' }, { field: 'date', op: 'lte', value: '2026-01-14' }],
  }),
  only('filter-either', 'The account page filtered with Any of the conditions', {
    kind: 'account', account: 'acct-a', conditionsOp: 'or',
    conditions: [{ field: 'payee', op: 'is', value: 'p-landlord' }, { field: 'notes', op: 'contains', value: 'milk' }],
  }),
  only('sorted-by-amount', 'The account page sorted by amount', { kind: 'account', account: 'acct-a', sort: { field: 'amount', dir: 'asc' } }),
  only('sorted-by-date-ascending', 'The account page sorted by date, oldest first', { kind: 'account', account: 'acct-a', sort: { field: 'date', dir: 'asc' } }),
  only('api-export-account-rows', "The public API's transactions-export, handed the account's rows", { kind: 'api', account: 'acct-a' }),
];

export const ORACLE_ONLY = [
  ...ORACLE_ONLY_CASES.filter(item => item.export.kind === 'view').map(item => ({
    id: item.id,
    reason: 'Actualist exports one account at a time; it has no all-accounts, on-budget, off-budget or closed export.',
  })),
  ...ORACLE_ONLY_CASES.filter(item => item.export.search !== undefined).map(item => ({
    id: item.id,
    reason: "Actualist's export sheet always exports the whole account; it passes no search text.",
  })),
  ...ORACLE_ONLY_CASES.filter(item => item.export.conditions !== undefined).map(item => ({
    id: item.id,
    reason: "Actualist's export sheet always exports the whole account; it passes no filter conditions.",
  })),
  ...ORACLE_ONLY_CASES.filter(item => item.export.sort !== undefined).map(item => ({
    id: item.id,
    reason: "Actualist's export has no sort; the file always follows the default order.",
  })),
  ...ORACLE_ONLY_CASES.filter(item => item.export.kind === 'api').map(item => ({
    id: item.id,
    reason: "The API's transactions-export takes rows from its caller and writes a different layout (Category as \"Group: Category\", Reconciled column, no splits); the desktop app never calls it and Actualist has no counterpart.",
  })),
];

export const ALL_CASES = [...CASES, ...ORACLE_ONLY_CASES];
