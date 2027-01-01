// The transaction-query case plan.
//
// Pure data. generate.mjs runs every case through Actual's own filter handlers,
// condition compiler and transaction query executor; verify.mjs rebuilds this
// plan without an oracle and compares it with the committed fixture. Amounts
// are integer minor units. Dates are integer YYYYMMDD in seeded rows and ISO
// strings in conditions. Expected outputs are never written here; they come
// only from the oracle.

export const TIME_ZONE = 'UTC';
export const SEED = null;
export const SPLIT_MODES = ['all', 'inline', 'none', 'grouped'];
// Query order the desktop client uses for the account transaction list.
export const SPLITMODE_ORDER = [{ date: 'desc' }, { starting_balance_flag: 'asc' }, { sort_order: 'desc' }, { id: 'desc' }];

// ---------------------------------------------------------------- worlds

function row(id, fields) {
  return {
    amount: -100,
    category: null,
    isChild: false,
    isParent: false,
    parentID: null,
    payee: null,
    startingBalance: false,
    tombstone: false,
    ...fields,
    id,
  };
}

// Shared reference data of the Q1 and Q3 worlds.
function referenceData() {
  return {
    accounts: [
      { id: 'acct-on-1', name: 'Primary Checking', offbudget: false },
      { id: 'acct-on-2', name: 'Secondary Savings', offbudget: false },
      { id: 'acct-off', name: 'Off Budget Asset', offbudget: true },
      { id: 'acct-family', name: 'Family Account', offbudget: false },
    ],
    payees: [
      { id: 'payee-target', name: 'Mapped Merchant' },
      { id: 'payee-parent', name: 'Parent Merchant' },
      { id: 'payee-context', name: 'Sibling Cafe' },
      { id: 'payee-before', name: 'Before Shop' },
      { id: 'payee-exact', name: 'Exact Shop' },
      { id: 'payee-after', name: 'After Shop' },
    ],
    payeeMappings: [{ id: 'payee-source', targetID: 'payee-target' }],
    categories: [
      { id: 'category-target', name: 'Mapped Category' },
      { id: 'category-context', name: 'Sibling Category' },
      { id: 'category-before', name: 'Before Category' },
      { id: 'category-exact', name: 'Exact Category' },
      { id: 'category-after', name: 'After Category' },
    ],
    categoryMappings: [{ id: 'category-source', targetID: 'category-target' }],
  };
}

const QUERY_WORLD = {
  ...referenceData(),
  transactions: [
    row('tx-parent', { account: 'acct-on-1', amount: -3000, category: 'category-context', date: 20260920, isParent: true, notes: 'Family root', payee: 'payee-parent', sortOrder: 700 }),
    row('tx-child-target', { account: 'acct-on-1', amount: -1000, category: 'category-source', date: 20260920, isChild: true, notes: 'Needle child', parentID: 'tx-parent', payee: 'payee-source', sortOrder: 690 }),
    row('tx-child-context', { account: 'acct-on-1', amount: -2000, category: 'category-context', date: 20260920, isChild: true, notes: 'Sibling context', parentID: 'tx-parent', payee: 'payee-context', sortOrder: 680 }),
    row('tx-before', { account: 'acct-on-2', category: 'category-before', date: 20260919, notes: 'Before', payee: 'payee-before', sortOrder: 600 }),
    row('tx-exact', { account: 'acct-on-2', category: 'category-exact', date: 20260920, notes: 'Exact', payee: 'payee-exact', sortOrder: 500 }),
    row('tx-after', { account: 'acct-off', category: 'category-after', date: 20260921, notes: 'After', payee: 'payee-after', sortOrder: 400 }),
    row('tx-null', { account: 'acct-on-2', category: null, date: 20260925, notes: 'Null references', payee: null, sortOrder: 300 }),
    row('tx-tombstone', { account: 'acct-on-1', category: 'category-source', date: 20260920, notes: 'Deleted target', payee: 'payee-source', sortOrder: 200, tombstone: true }),
  ],
};

const FAMILY_WORLD = {
  ...referenceData(),
  transactions: [
    row('family-parent', { account: 'acct-family', amount: -3000, category: 'category-context', date: 20260920, isParent: true, notes: 'Family root', payee: 'payee-parent', sortOrder: 400 }),
    row('family-target', { account: 'acct-family', amount: -1000, category: 'category-source', date: 20260920, isChild: true, notes: 'needle child', parentID: 'family-parent', payee: 'payee-source', sortOrder: 390 }),
    row('family-context', { account: 'acct-family', amount: -2000, category: 'category-context', date: 20260920, isChild: true, notes: 'sibling context', parentID: 'family-parent', payee: 'payee-context', sortOrder: 380 }),
    row('family-decoy', { account: 'acct-on-2', category: 'category-before', date: 20260919, notes: 'ordinary standalone', payee: 'payee-before', sortOrder: 100 }),
  ],
};

// Payees whose rows are deleted (tombstone) or merged away, read through Actual's v_transactions
// view, which joins payees only where tombstone = 0.
const DELETED_PAYEE_WORLD = {
  accounts: [{ id: 'acct-dp', name: 'Deleted Payee Account', offbudget: false }],
  payees: [
    { id: 'payee-dp-live', name: 'Live Payee' },
    { id: 'payee-dp-deleted', name: 'Deleted Payee', tombstone: true },
    { id: 'payee-dp-merged', name: 'Merged Away', tombstone: true, mapsTo: 'payee-dp-live' },
  ],
  payeeMappings: [],
  categories: [],
  categoryMappings: [],
  transactions: [
    row('t-dp-live', { account: 'acct-dp', date: 20260901, notes: 'Live payee', payee: 'payee-dp-live', sortOrder: 400 }),
    row('t-dp-deleted', { account: 'acct-dp', date: 20260902, notes: 'Deleted payee', payee: 'payee-dp-deleted', sortOrder: 300 }),
    row('t-dp-merged', { account: 'acct-dp', date: 20260903, notes: 'Merged-away payee', payee: 'payee-dp-merged', sortOrder: 200 }),
    row('t-dp-none', { account: 'acct-dp', date: 20260904, notes: 'No payee', payee: null, sortOrder: 100 }),
  ],
};

// One account whose amounts sit on, beside and either side of zero around +/-500, for isbetween.
const AMOUNT_RANGE_WORLD = {
  accounts: [{ id: 'acct-range', name: 'Range Account', offbudget: false }],
  payees: [],
  payeeMappings: [],
  categories: [],
  categoryMappings: [],
  transactions: [-501, -500, -1, 0, 1, 500, 501].map((amount, index) =>
    row(`t-range-${amount}`, { account: 'acct-range', amount, date: 20260901, notes: `Amount ${amount}`, sortOrder: 700 - index * 100 })),
};

// Names that only match after Actual's normalisation, a transfer payee whose stored name is blank,
// and rows with no payee, for contains, doesNotContain and matches.
const NAMES_WORLD = {
  accounts: [
    { id: 'acct-names', name: 'Everyday Checking', offbudget: false },
    { id: 'acct-names-savings', name: 'Café Savings', offbudget: true },
  ],
  payees: [
    { id: 'payee-names-cafe', name: 'CAFÉ Łódź' },
    { id: 'payee-names-percent', name: '50% Off' },
    { id: 'payee-names-transfer', name: '', transferAccount: 'acct-names-savings' },
    { id: 'payee-names-deleted', name: 'Cafe Closed', tombstone: true },
  ],
  payeeMappings: [],
  categories: [{ id: 'category-names-dining', name: 'Dining (Out)' }],
  categoryMappings: [],
  transactions: [
    row('t-names-cafe', { account: 'acct-names', category: 'category-names-dining', date: 20260901, payee: 'payee-names-cafe', sortOrder: 500 }),
    row('t-names-percent', { account: 'acct-names', date: 20260902, payee: 'payee-names-percent', sortOrder: 400 }),
    row('t-names-transfer', { account: 'acct-names', date: 20260903, payee: 'payee-names-transfer', sortOrder: 300 }),
    row('t-names-deleted', { account: 'acct-names', date: 20260904, payee: 'payee-names-deleted', sortOrder: 200 }),
    row('t-names-none', { account: 'acct-names-savings', date: 20260905, sortOrder: 100 }),
  ],
};

// Every pairing of the two flags, a missing value in each column, a split family whose rows differ,
// both legs of a transfer and a deleted row.
const CLEARANCE_WORLD = {
  accounts: [
    { id: 'acct-clearance', name: 'Clearance Account', offbudget: false },
    { id: 'acct-clearance-other', name: 'Other Account', offbudget: false },
  ],
  payees: [{ id: 'payee-clearance-transfer', name: '', transferAccount: 'acct-clearance-other' }],
  payeeMappings: [],
  categories: [],
  categoryMappings: [],
  transactions: [
    ['t-flags-neither', { cleared: 0, reconciled: 0 }],
    ['t-flags-cleared', { cleared: 1, reconciled: 0 }],
    ['t-flags-both', { cleared: 1, reconciled: 1 }],
    ['t-flags-reconciled-only', { cleared: 0, reconciled: 1 }],
    ['t-flags-null-cleared', { cleared: null, reconciled: 0 }],
    ['t-flags-null-reconciled', { cleared: 1, reconciled: null }],
    ['t-flags-null-both', { cleared: null, reconciled: null }],
    ['t-flags-parent', { amount: -300, isParent: true, cleared: 1, reconciled: 0 }],
    ['t-flags-child-uncleared', { isChild: true, parentID: 't-flags-parent', cleared: 0, reconciled: 0 }],
    ['t-flags-child-reconciled', { amount: -200, isChild: true, parentID: 't-flags-parent', cleared: 1, reconciled: 1 }],
    ['t-flags-transfer-out', { payee: 'payee-clearance-transfer', transferID: 't-flags-transfer-in', cleared: 1, reconciled: 0 }],
    ['t-flags-transfer-in', { account: 'acct-clearance-other', amount: 100, transferID: 't-flags-transfer-out', cleared: 0, reconciled: 0 }],
    ['t-flags-later', { date: 20260910, cleared: 1, reconciled: 0 }],
    ['t-flags-deleted', { cleared: 1, reconciled: 1, tombstone: true }],
  ].map(([id, fields], index) => row(id, { account: 'acct-clearance', date: 20260901, notes: id, sortOrder: 1400 - index * 100, ...fields })),
};

// The rows on which the Uncategorized list and `category is` (nothing) disagree, and split families
// whose lines match different sides of a filter.
const UNCATEGORIZED_WORLD = {
  accounts: [
    { id: 'acct-un-on', name: 'Checking', offbudget: false },
    { id: 'acct-un-on-2', name: 'Savings', offbudget: false },
    { id: 'acct-un-off', name: 'Brokerage', offbudget: true },
  ],
  payees: [
    { id: 'payee-un-shop', name: 'Shop' },
    { id: 'payee-un-to-on', name: '', transferAccount: 'acct-un-on-2' },
    { id: 'payee-un-to-off', name: '', transferAccount: 'acct-un-off' },
  ],
  payeeMappings: [],
  categories: [{ id: 'category-un-food', name: 'Food' }],
  categoryMappings: [],
  transactions: [
    ['t-un-cleared', { payee: 'payee-un-shop', cleared: 1 }],
    ['t-un-uncleared', { payee: 'payee-un-shop' }],
    ['t-un-large', { amount: -900 }],
    ['t-un-other-account', { account: 'acct-un-on-2', cleared: 1 }],
    ['t-un-categorized', { category: 'category-un-food', payee: 'payee-un-shop', cleared: 1 }],
    ['t-un-off-budget', { account: 'acct-un-off', cleared: 1 }],
    ['t-un-transfer-off', { payee: 'payee-un-to-off', transferID: 't-un-elsewhere', cleared: 1 }],
    ['t-un-transfer-on', { payee: 'payee-un-to-on', transferID: 't-un-elsewhere', cleared: 1 }],
    ['t-un-unlinked-transfer-on', { payee: 'payee-un-to-on', cleared: 1 }],
    ['t-un-both-parent', { amount: -300, isParent: true }],
    ['t-un-both-child', { isChild: true, parentID: 't-un-both-parent', cleared: 1 }],
    ['t-un-both-sibling', { amount: -200, isChild: true, parentID: 't-un-both-parent', category: 'category-un-food' }],
    ['t-un-apart-parent', { amount: -300, isParent: true }],
    ['t-un-apart-child', { isChild: true, parentID: 't-un-apart-parent' }],
    ['t-un-apart-sibling', { amount: -200, isChild: true, parentID: 't-un-apart-parent', category: 'category-un-food', cleared: 1 }],
    ['t-un-either-parent', { amount: -1100, isParent: true }],
    ['t-un-either-child', { amount: -900, isChild: true, parentID: 't-un-either-parent' }],
    ['t-un-either-sibling', { amount: -200, isChild: true, parentID: 't-un-either-parent', category: 'category-un-food', cleared: 1 }],
    ['t-un-deleted', { cleared: 1, tombstone: true }],
  ].map(([id, fields], index) => row(id, { account: 'acct-un-on', date: 20260901, notes: id, sortOrder: 2000 - index * 100, ...fields })),
};

// Notes that tell the text operators apart, and a value in every text field a filter's `$field` can
// name. `columns` and `rows` are the columns and tables only this world needs.
const NOTES_ROWS = [
  ['n-coffee', 'coffee', { payee: 'payee-notes-shop', financial_id: 'coffee', imported_description: 'coffee', raw_synced_data: 'coffee' }],
  ['n-coffee-upper', 'Coffee', { payee: 'payee-notes-shop', imported_description: 'Coffee' }],
  ['n-coffee-inside', 'iced coffee beans', { payee: 'payee-notes-shop', category: 'category-notes-food', imported_description: 'coffee' }],
  ['n-null', null, {}],
  ['n-empty', '', { imported_description: '' }],
  ['n-null-text', 'null', {}],
  ['n-accent', 'Café École', {}],
  ['n-lines', 'first\nsecond', {}],
  ['n-last-line-break', 'iced beans\n', {}],
  ['n-greek', '\u039f\u0394\u039f\u03a3', {}],
  ['n-digit', '7', {}],
  ['n-arabic-digit', '\u0663', {}],
  ['n-quote', "it's", {}],
  ['n-percent', '50% off?', {}],
  ['n-bracket', 'a[b]c', {}],
  ['n-emoji', 'a\u{1F600}b', {}],
  ['n-reference', '$notes', {}],
  ['n-escaped-reference', '\\$notes', {}],
  ['n-dollar', '$', {}],
  ['n-dollar-inside', 'a$b', {}],
  ['n-colon', ':param', {}],
  ['n-escaped-colon', '\\:param', {}],
  ['n-colon-inside', 'x:param', {}],
  ['n-word', 'param', { imported_description: '(' }],
  ['n-tag', 'today #lunch', {}],
  ['n-tag-upper', '#Lunch', {}],
  ['n-tag-longer', '#lunches', {}],
  ['n-tag-doubled', '##lunch', {}],
  ['n-tag-both', '#lunch#work', {}],
  ['n-tag-line', '#lunch\n#work', {}],
  ['n-tag-wide-space', '#lunch\u00a0later', {}],
  ['n-tag-special', '#a.b #$notes', {}],
  ['n-tag-special-other', '#axb', {}],
  ['n-parent', 'whole order', { amount: -300, isParent: true, category: 'category-notes-food' }],
  ['n-child-match', 'coffee', { isChild: true, parentID: 'n-parent' }],
  ['n-child-other', 'tea #lunch', { amount: -200, isChild: true, parentID: 'n-parent' }],
  ['n-deleted', 'coffee', { tombstone: true }],
  // One note for each other field.
  ['n-account-name', 'checking', { payee: 'payee-notes-transfer', schedule: 'schedule-notes' }],
  ['n-account-number', 'number', { payee: 'payee-notes-transfer', schedule: 'schedule-notes' }],
  ['n-account-official', 'official', { payee: 'payee-notes-transfer', schedule: 'schedule-notes' }],
  ['n-account-source', 'source', { payee: 'payee-notes-transfer', schedule: 'schedule-notes' }],
  ['n-account-reconciled', '1700000000000', { payee: 'payee-notes-transfer', schedule: 'schedule-notes' }],
  ['n-account-sync', '1700000000001', { payee: 'payee-notes-transfer', schedule: 'schedule-notes' }],
  ['n-account-status', 'ok', { payee: 'payee-notes-transfer', schedule: 'schedule-notes' }],
  ['n-account-group', 'everyday', { payee: 'payee-notes-transfer', schedule: 'schedule-notes' }],
  ['n-transfer', 'savings', { payee: 'payee-notes-transfer' }],
  ['n-transfer-other', 'other official', { payee: 'payee-notes-transfer', schedule: 'schedule-notes' }],
  ['n-transfer-group', 'reserve', { payee: 'payee-notes-transfer', schedule: 'schedule-notes' }],
  ['n-category', 'food', { category: 'category-notes-food' }],
  ['n-category-goal', 'goal', { category: 'category-notes-food' }],
  ['n-category-cleanup', 'cleanup', { category: 'category-notes-food' }],
  ['n-category-group', 'synthetic', { category: 'category-notes-food' }],
  ['n-deleted-category', 'gone', { category: 'category-notes-gone' }],
  ['n-schedule', 'rent', { schedule: 'schedule-notes' }],
  ['n-schedule-length', 'week', { schedule: 'schedule-notes' }],
  ['n-schedule-stage', 'pre', { schedule: 'schedule-notes' }],
  ['n-schedule-join', 'and', { schedule: 'schedule-notes' }],
  ['n-schedule-payee', 'savings', { schedule: 'schedule-notes' }],
  ['n-schedule-account', 'checking', { schedule: 'schedule-notes' }],
  ['n-schedule-amount-op', 'isapprox', { schedule: 'schedule-notes' }],
];

const NOTES_WORLD = {
  accounts: [
    { id: 'acct-notes', name: 'checking', offbudget: false },
    { id: 'acct-notes-other', name: 'savings', offbudget: false },
  ],
  payees: [
    { id: 'payee-notes-shop', name: 'coffee' },
    { id: 'payee-notes-transfer', name: '', transferAccount: 'acct-notes-other' },
  ],
  payeeMappings: [],
  categories: [{ id: 'category-notes-food', name: 'food' }, { id: 'category-notes-gone', name: 'gone', tombstone: true }],
  categoryMappings: [],
  transactions: NOTES_ROWS.map(([id, notes, { payee, category, amount, isParent, isChild, parentID, tombstone }], index) => row(id, {
    account: 'acct-notes', date: 20260901, notes, sortOrder: 6000 - index * 100,
    ...Object.fromEntries(Object.entries({ payee, category, amount, isParent, isChild, parentID, tombstone }).filter(([, value]) => value !== undefined)),
  })),
  columns: {
    transactions: ['financial_id', 'imported_description', 'raw_synced_data', 'schedule'],
    accounts: ['account_id', 'official_name', 'account_sync_source', 'last_reconciled', 'last_sync', 'bank_sync_status', 'account_group_id'],
    categories: ['goal_def', 'cleanup_def'],
    account_groups: ['id', 'name', 'sort_order', 'tombstone'],
    rules: ['id', 'stage', 'conditions', 'actions', 'conditions_op', 'tombstone'],
    schedules: ['id', 'name', 'rule', 'completed', 'posts_transaction', 'custom_upcoming_length', 'tombstone'],
    schedules_json_paths: ['schedule_id', 'payee', 'account', 'amount', 'date'],
  },
  updates: [
    ...NOTES_ROWS.map(([id, , { financial_id, imported_description, raw_synced_data, schedule }]) =>
      ['transactions', id, { financial_id, imported_description, raw_synced_data, schedule }]),
    ['accounts', 'acct-notes', {
      account_id: 'number', official_name: 'official', account_sync_source: 'source', last_reconciled: '1700000000000',
      last_sync: '1700000000001', bank_sync_status: 'ok', account_group_id: 'group-notes-everyday',
    }],
    // The same words as the first account's, on rows that reach this one through a transfer payee.
    ['accounts', 'acct-notes-other', {
      account_id: 'number', official_name: 'other official', account_sync_source: 'source', last_reconciled: '1700000000000',
      last_sync: '1700000000001', bank_sync_status: 'ok', account_group_id: 'group-notes-reserve',
    }],
    ['category_groups', 'category-group', { name: 'synthetic' }],
    ['categories', 'category-notes-food', { goal_def: 'goal', cleanup_def: 'cleanup' }],
  ],
  rows: {
    account_groups: [
      { id: 'group-notes-everyday', name: 'everyday', sort_order: 1, tombstone: 0 },
      { id: 'group-notes-reserve', name: 'reserve', sort_order: 2, tombstone: 0 },
    ],
    rules: [{
      id: 'rule-notes', stage: 'pre', conditions_op: 'and', tombstone: 0,
      conditions: JSON.stringify([
        { op: 'is', field: 'description', value: 'payee-notes-transfer' },
        { op: 'is', field: 'acct', value: 'acct-notes' },
        { op: 'isapprox', field: 'date', value: '2026-09-01' },
        { op: 'isapprox', field: 'amount', value: -100 },
      ]),
      actions: JSON.stringify([{ op: 'link-schedule', value: 'schedule-notes' }]),
    }],
    schedules: [{
      id: 'schedule-notes', name: 'rent', rule: 'rule-notes', completed: 0, posts_transaction: 0, custom_upcoming_length: 'week', tombstone: 0,
    }],
    // What Actual's own `onRuleUpdate` keeps for that rule.
    schedules_json_paths: [{ schedule_id: 'schedule-notes', payee: '$[0]', account: '$[1]', amount: '$[3]', date: '$[2]' }],
  },
};

// An expense, an income, a hidden and a deleted group, a merged and a deleted category, and the three
// kinds of transfer row: linked, linked on one side, and only a transfer payee.
const GROUPS_WORLD = {
  accounts: [
    { id: 'acct-groups', name: 'Checking', offbudget: false },
    { id: 'acct-groups-other', name: 'Savings', offbudget: false },
  ],
  payees: [{ id: 'payee-groups-transfer', name: '', transferAccount: 'acct-groups-other' }, { id: 'payee-groups-shop', name: 'Shop' }],
  payeeMappings: [],
  categories: [
    { id: 'category-groups-food', name: 'Food' },
    { id: 'category-groups-rent', name: 'Rent' },
    { id: 'category-groups-pay', name: 'Pay' },
    { id: 'category-groups-old', name: 'Old hobby' },
    { id: 'category-groups-orphan', name: 'Orphan' },
    { id: 'category-groups-deleted', name: 'Deleted category', tombstone: true },
  ],
  categoryMappings: [{ id: 'category-groups-merged', targetID: 'category-groups-food' }],
  transactions: [
    ['g-food', { category: 'category-groups-food', payee: 'payee-groups-shop' }],
    ['g-merged', { category: 'category-groups-merged' }],
    ['g-rent', { category: 'category-groups-rent' }],
    ['g-pay', { amount: 5000, category: 'category-groups-pay' }],
    ['g-hidden', { category: 'category-groups-old' }],
    ['g-deleted-group', { category: 'category-groups-orphan' }],
    ['g-deleted-category', { category: 'category-groups-deleted' }],
    ['g-none', { payee: 'payee-groups-shop' }],
    ['g-parent', { amount: -300, isParent: true, category: 'category-groups-food' }],
    ['g-child-food', { isChild: true, parentID: 'g-parent', category: 'category-groups-food' }],
    ['g-child-pay', { amount: -200, isChild: true, parentID: 'g-parent', category: 'category-groups-pay' }],
    ['g-transfer-out', { payee: 'payee-groups-transfer', transferID: 'g-transfer-in' }],
    ['g-transfer-in', { account: 'acct-groups-other', amount: 100, transferID: 'g-transfer-out' }],
    ['g-transfer-half', { transferID: 'g-gone' }],
    ['g-transfer-payee-only', { payee: 'payee-groups-transfer' }],
    ['g-transfer-parent', { amount: -300, isParent: true }],
    ['g-transfer-child', { isChild: true, parentID: 'g-transfer-parent', payee: 'payee-groups-transfer', transferID: 'g-elsewhere' }],
    ['g-transfer-sibling', { amount: -200, isChild: true, parentID: 'g-transfer-parent', category: 'category-groups-rent' }],
    ['g-deleted', { category: 'category-groups-food', transferID: 'g-gone', tombstone: true }],
  ].map(([id, fields], index) => row(id, { account: 'acct-groups', date: 20260901, notes: id, sortOrder: 2000 - index * 100, ...fields })),
  rows: {
    category_groups: [
      { id: 'group-expense', name: 'Caf\u00e9 & Food', is_income: 0, sort_order: 1, hidden: 0, tombstone: 0 },
      { id: 'group-income', name: 'Income', is_income: 1, sort_order: 2, hidden: 0, tombstone: 0 },
      { id: 'group-hidden', name: 'Hidden things', is_income: 0, sort_order: 3, hidden: 1, tombstone: 0 },
      { id: 'group-deleted', name: 'Deleted things', is_income: 0, sort_order: 4, hidden: 0, tombstone: 1 },
    ],
  },
  updates: [
    ['categories', 'category-groups-food', { cat_group: 'group-expense' }],
    ['categories', 'category-groups-rent', { cat_group: 'category-group', hidden: 1 }],
    ['categories', 'category-groups-pay', { cat_group: 'group-income', is_income: 1 }],
    ['categories', 'category-groups-old', { cat_group: 'group-hidden', hidden: 1 }],
    ['categories', 'category-groups-orphan', { cat_group: 'group-deleted' }],
    ['categories', 'category-groups-deleted', { cat_group: 'group-expense' }],
  ],
};

// Rows left on a deleted account, whose transfer payee went with it, as Actual deletes one.
const DELETED_ACCOUNT_WORLD = {
  accounts: [
    { id: 'acct-live', name: 'Checking', offbudget: false },
    { id: 'acct-gone', name: 'Closed Savings', offbudget: false },
    { id: 'acct-gone-off', name: 'Old Brokerage', offbudget: true },
  ],
  payees: [{ id: 'payee-gone', name: '', transferAccount: 'acct-gone', tombstone: true }],
  payeeMappings: [],
  categories: [],
  categoryMappings: [],
  transactions: [
    ['d-live', {}],
    ['d-live-to-gone', { payee: 'payee-gone', transferID: 'd-gone' }],
    ['d-gone', { account: 'acct-gone', amount: 100, transferID: 'd-live-to-gone' }],
    ['d-gone-parent', { account: 'acct-gone', amount: -300, isParent: true }],
    ['d-gone-child', { account: 'acct-gone', isChild: true, parentID: 'd-gone-parent' }],
    ['d-gone-sibling', { account: 'acct-gone', amount: -200, isChild: true, parentID: 'd-gone-parent' }],
    ['d-gone-off', { account: 'acct-gone-off' }],
  ].map(([id, fields], index) => row(id, { account: 'acct-live', date: 20260901, notes: id, sortOrder: 2000 - index * 100, ...fields })),
  updates: [['accounts', 'acct-gone', { tombstone: 1 }], ['accounts', 'acct-gone-off', { tombstone: 1 }]],
};

// Split families whose parent, one line, both or neither have notes that match their account's name.
const ACCOUNT_TEXT_WORLD = {
  accounts: [{ id: 'acct-text', name: 'Checking', offbudget: false }],
  payees: [],
  payeeMappings: [],
  categories: [{ id: 'category-text', name: 'Food' }],
  categoryMappings: [],
  transactions: [
    ['a-plain-match', { notes: 'Checking' }],
    ['a-plain-other', { notes: 'Groceries' }],
    ['a-line-parent', { amount: -300, isParent: true, notes: 'Groceries' }],
    ['a-line-match', { isChild: true, parentID: 'a-line-parent', notes: 'Checking', category: 'category-text' }],
    ['a-line-other', { amount: -200, isChild: true, parentID: 'a-line-parent', notes: 'Bread' }],
    ['a-parent-match', { amount: -300, isParent: true, notes: 'Checking' }],
    ['a-parent-line', { isChild: true, parentID: 'a-parent-match', notes: 'Milk' }],
    ['a-parent-line-other', { amount: -200, isChild: true, parentID: 'a-parent-match', notes: 'Eggs' }],
    ['a-neither-parent', { amount: -300, isParent: true, notes: 'Hardware' }],
    ['a-neither-line', { isChild: true, parentID: 'a-neither-parent', notes: 'Nails' }],
    ['a-neither-line-other', { amount: -200, isChild: true, parentID: 'a-neither-parent', notes: 'Paint' }],
  ].map(([id, fields], index) => row(id, { account: 'acct-text', date: 20260901, sortOrder: 2000 - index * 100, ...fields })),
};

const EMPTY_WORLD = {
  accounts: [], payees: [], payeeMappings: [], categories: [], categoryMappings: [], transactions: [],
};

// Days around one day, in two months and two years.
const DATES_WORLD = {
  ...EMPTY_WORLD,
  accounts: [{ id: 'acct-dates', name: 'Checking', offbudget: false }],
  transactions: ['2025-09-20', '2026-09-19', '2026-09-20', '2026-09-21', '2026-09-23', '2026-10-05'].map((day, index) =>
    row(`t-day-${day}`, { account: 'acct-dates', date: Number(day.replaceAll('-', '')), notes: day, sortOrder: 600 - index * 100 })),
};

// The split-mode worlds use the synthetic rows of ActualistTests/TransactionSplitQueryTests.
function splitModeWorld(transactions) {
  return {
    accounts: [{ id: 'checking', name: 'Checking', offbudget: false }],
    payees: [{ id: 'coffee', name: 'Coffee Shop' }],
    payeeMappings: [],
    categories: [{ id: 'groceries', name: 'Groceries' }, { id: 'utilities', name: 'Utilities' }],
    categoryMappings: [],
    transactions: transactions.map(([id, fields]) => row(id, { account: 'checking', ...fields })),
  };
}

export const WORLDS = {
  query: QUERY_WORLD,
  family: FAMILY_WORLD,
  empty: EMPTY_WORLD,
  'amount-range': AMOUNT_RANGE_WORLD,
  'deleted-payee': DELETED_PAYEE_WORLD,
  names: NAMES_WORLD,
  clearance: CLEARANCE_WORLD,
  uncategorized: UNCATEGORIZED_WORLD,
  notes: NOTES_WORLD,
  groups: GROUPS_WORLD,
  'deleted-account': DELETED_ACCOUNT_WORLD,
  'account-text': ACCOUNT_TEXT_WORLD,
  dates: DATES_WORLD,
  'splitmodes-two-child-family': splitModeWorld([
    ['simple', { amount: -1000, category: 'groceries', payee: 'coffee', date: 20260820, sortOrder: 3 }],
    ['parent', { amount: -5000, isParent: true, notes: 'S01 parent', date: 20260815, sortOrder: 2 }],
    ['child-a', { amount: -2000, category: 'groceries', payee: 'coffee', notes: 'child a', isChild: true, parentID: 'parent', date: 20260815, sortOrder: 1 }],
    ['child-b', { amount: -3000, category: 'utilities', notes: 'Q01-CHILD-NOTE', isChild: true, parentID: 'parent', date: 20260815, sortOrder: 0 }],
  ]),
  'splitmodes-child-note-search': splitModeWorld([
    ['parent', { amount: -5000, isParent: true, notes: 'S03 parent', date: 20260815, sortOrder: 2 }],
    ['child-a', { amount: -2000, category: 'groceries', payee: 'coffee', notes: 'child a', isChild: true, parentID: 'parent', date: 20260815, sortOrder: 1 }],
    ['child-b', { amount: -3000, notes: 'Q01-CHILD-NOTE', isChild: true, parentID: 'parent', date: 20260815, sortOrder: 0 }],
  ]),
  'splitmodes-dead-parent': splitModeWorld([
    ['simple', { amount: -1000, category: 'groceries', payee: 'coffee', date: 20260820, sortOrder: 3 }],
    ['dead-parent', { amount: -5000, isParent: true, notes: 'dead', date: 20260815, sortOrder: 2, tombstone: true }],
    ['orphan', { amount: -2000, category: 'groceries', payee: 'coffee', notes: 'orphan', isChild: true, parentID: 'dead-parent', date: 20260815, sortOrder: 1 }],
    ['missing-parent-child', { amount: -900, category: 'groceries', payee: 'coffee', notes: 'missing', isChild: true, parentID: 'no-such-parent', date: 20260814, sortOrder: 0 }],
  ]),
  'splitmodes-flag-disagreement': splitModeWorld([
    ['flagged', { amount: -1000, category: 'groceries', payee: 'coffee', date: 20260815, sortOrder: 1, parentID: 'someone' }],
  ]),
  'splitmodes-default-order': splitModeWorld([
    ['older', { amount: -1000, category: 'groceries', payee: 'coffee', date: 20260810, sortOrder: 9 }],
    ['starting', { amount: 5000, category: 'groceries', payee: 'coffee', date: 20260815, sortOrder: 8, startingBalance: true }],
    ['regular', { amount: -2000, category: 'groceries', payee: 'coffee', date: 20260815, sortOrder: 7 }],
    ['newer', { amount: -3000, category: 'groceries', payee: 'coffee', date: 20260820, sortOrder: 1 }],
  ]),
};

// ---------------------------------------------------------------- conditions

function dateCondition(op, value, options) {
  return { field: 'date', op, value, type: 'date', ...(options ? { options } : {}) };
}

function amountRangeCondition(num1, num2, options) {
  return { field: 'amount', op: 'isbetween', value: { num1, num2 }, type: 'number', ...(options ? { options } : {}) };
}

function amountCondition(op, value, options) {
  return { field: 'amount', op, value, type: 'number', ...(options ? { options } : {}) };
}

function idCondition(field, op, value) {
  return { field, op, value, type: 'id' };
}

function conditionCase(id, description, condition, oracleOnly = null, world = 'query') {
  return {
    id, gate: 'Q1', family: 'condition', source: 'named', description, seed: null, oracleOnly,
    world, kind: 'condition', condition, conditionsOp: 'and',
  };
}

function conditionCases() {
  return [
    conditionCase('q1-date-is-day', 'date is a day', dateCondition('is', '2026-09-20')),
    conditionCase('q1-date-isapprox-day', 'date isapprox a day', dateCondition('isapprox', '2026-09-20')),
    conditionCase('q1-date-gt-exclusive-lower', 'date gt is exclusive', dateCondition('gt', '2026-09-20')),
    conditionCase('q1-date-gte-inclusive-lower', 'date gte is inclusive', dateCondition('gte', '2026-09-20')),
    conditionCase('q1-date-lt-exclusive-upper', 'date lt is exclusive', dateCondition('lt', '2026-09-20')),
    conditionCase('q1-date-lte-inclusive-upper', 'date lte is inclusive', dateCondition('lte', '2026-09-20')),
    conditionCase('q1-date-isbetween-reversed', 'date isbetween with reversed bounds is inclusive',
      dateCondition('isbetween', { num1: '2026-09-21', num2: '2026-09-20' })),
    conditionCase('q1-amount-isbetween-signed-reversed', 'amount isbetween with reversed signed bounds is inclusive',
      amountRangeCondition(500, -500), null, 'amount-range'),
    conditionCase('q1-amount-isbetween-inflow', 'inflow amount isbetween keeps zero and drops negative amounts inside the bounds',
      amountRangeCondition(500, -1, { inflow: true }), null, 'amount-range'),
    conditionCase('q1-amount-isbetween-outflow', 'outflow amount isbetween compares magnitudes, keeps zero and drops positive amounts',
      amountRangeCondition(500, -1, { outflow: true }), null, 'amount-range'),
    conditionCase('q1-amount-is', 'amount is a signed amount', amountCondition('is', -500), null, 'amount-range'),
    conditionCase('q1-amount-isapprox', 'amount isapprox allows 7.5 percent', amountCondition('isapprox', 520), null, 'amount-range'),
    conditionCase('q1-amount-gt', 'amount gt is exclusive', amountCondition('gt', 1), null, 'amount-range'),
    conditionCase('q1-amount-gte', 'amount gte is inclusive', amountCondition('gte', 1), null, 'amount-range'),
    conditionCase('q1-amount-lt', 'amount lt is exclusive', amountCondition('lt', -500), null, 'amount-range'),
    conditionCase('q1-amount-lte', 'amount lte is inclusive', amountCondition('lte', -500), null, 'amount-range'),
    conditionCase('q1-amount-inflow-gt', 'inflow amount gt drops outflows', amountCondition('gt', 1, { inflow: true }), null, 'amount-range'),
    conditionCase('q1-amount-inflow-lte', 'inflow amount lte drops zero', amountCondition('lte', 500, { inflow: true }), null, 'amount-range'),
    conditionCase('q1-amount-inflow-is-zero', 'inflow amount is zero matches nothing', amountCondition('is', 0, { inflow: true }), null, 'amount-range'),
    conditionCase('q1-amount-outflow-gte', 'outflow amount gte compares magnitudes', amountCondition('gte', 500, { outflow: true }), null, 'amount-range'),
    conditionCase('q1-amount-outflow-lt', 'outflow amount lt drops zero', amountCondition('lt', 501, { outflow: true }), null, 'amount-range'),
    conditionCase('q1-amount-outflow-isapprox', 'outflow amount isapprox compares magnitudes', amountCondition('isapprox', 480, { outflow: true }), null, 'amount-range'),
    conditionCase('q1-date-month-option', 'date is with the month option', dateCondition('is', '2026-09', { month: true })),
    conditionCase('q1-date-year-option', 'date is with the year option', dateCondition('is', '2026', { year: true })),
    conditionCase('q1-account-is', 'account is an id', idCondition('account', 'is', 'acct-on-1')),
    conditionCase('q1-account-is-not', 'account isNot an id', idCondition('account', 'isNot', 'acct-on-1')),
    conditionCase('q1-account-one-of', 'account oneOf ids', idCondition('account', 'oneOf', ['acct-on-1', 'acct-off'])),
    conditionCase('q1-account-not-one-of', 'account notOneOf ids', idCondition('account', 'notOneOf', ['acct-on-1', 'acct-off'])),
    conditionCase('q1-account-contains-name', 'account contains a name fragment', idCondition('account', 'contains', 'Primary')),
    conditionCase('q1-account-matches-name', 'account matches a name pattern', idCondition('account', 'matches', '^Primary')),
    conditionCase('q1-account-does-not-contain-name', 'account doesNotContain a name fragment', idCondition('account', 'doesNotContain', 'Primary')),
    conditionCase('q1-account-on-budget', 'account onBudget', idCondition('account', 'onBudget', null)),
    conditionCase('q1-account-off-budget', 'account offBudget', idCondition('account', 'offBudget', null)),
    conditionCase('q1-payee-is-mapped-id', 'payee is a merged-away id resolved through the mapping', idCondition('payee', 'is', 'payee-target')),
    conditionCase('q1-payee-is-not-null', 'payee isNot null', idCondition('payee', 'isNot', null)),
    conditionCase('q1-payee-one-of', 'payee oneOf ids', idCondition('payee', 'oneOf', ['payee-target', 'payee-after'])),
    conditionCase('q1-payee-not-one-of', 'payee notOneOf ids', idCondition('payee', 'notOneOf', ['payee-target', 'payee-after'])),
    conditionCase('q1-payee-contains-name', 'payee contains a name fragment', idCondition('payee', 'contains', 'Mapped')),
    conditionCase('q1-payee-matches-name', 'payee matches a name pattern', idCondition('payee', 'matches', '^Mapped')),
    conditionCase('q1-payee-does-not-contain-name', 'payee doesNotContain a name fragment', idCondition('payee', 'doesNotContain', 'Mapped')),
    conditionCase('q1-payee-is-null', 'payee is null', idCondition('payee', 'is', null)),
    conditionCase('q1-category-is-mapped-id', 'category is a merged-away id resolved through the mapping', idCondition('category', 'is', 'category-target')),
    conditionCase('q1-category-is-not-null', 'category isNot null', idCondition('category', 'isNot', null)),
    conditionCase('q1-category-one-of', 'category oneOf ids', idCondition('category', 'oneOf', ['category-target', 'category-after'])),
    conditionCase('q1-category-not-one-of', 'category notOneOf ids', idCondition('category', 'notOneOf', ['category-target', 'category-after'])),
    conditionCase('q1-category-contains-name', 'category contains a name fragment', idCondition('category', 'contains', 'Mapped')),
    conditionCase('q1-category-matches-name', 'category matches a name pattern', idCondition('category', 'matches', '^Mapped')),
    conditionCase('q1-category-does-not-contain-name', 'category doesNotContain a name fragment', idCondition('category', 'doesNotContain', 'Mapped')),
    conditionCase('q1-category-is-null-uncategorized', 'category is null (uncategorized)', idCondition('category', 'is', null)),
    conditionCase('names-payee-contains-normalised', 'payee contains ignores case and accents and reads a transfer as its account', idCondition('payee', 'contains', 'cafe'), null, 'names'),
    conditionCase('names-payee-contains-wildcards', 'payee contains treats ? as any one character', idCondition('payee', 'contains', 'l?dz'), null, 'names'),
    conditionCase('names-payee-contains-percent', 'payee contains treats % as any text', idCondition('payee', 'contains', '5%off'), null, 'names'),
    conditionCase('names-payee-does-not-contain', 'payee doesNotContain keeps rows with no live payee', idCondition('payee', 'doesNotContain', 'cafe'), null, 'names'),
    conditionCase('names-payee-matches-case', 'payee matches is case sensitive', idCondition('payee', 'matches', '^Caf'), null, 'names'),
    conditionCase('names-payee-matches-empty', 'payee matches reads a missing payee as empty text', idCondition('payee', 'matches', '^$'), null, 'names'),
    conditionCase('names-payee-matches-invalid', 'an invalid pattern matches nothing', idCondition('payee', 'matches', '('), null, 'names'),
    conditionCase('names-category-contains-literal', 'category contains takes pattern characters literally', idCondition('category', 'contains', '(out)'), null, 'names'),
    conditionCase('names-account-contains-normalised', 'account contains ignores accents', idCondition('account', 'contains', 'CAFE'), null, 'names'),
    conditionCase('condition-dp-payee-is-deleted', 'payee is a deleted payee', idCondition('payee', 'is', 'payee-dp-deleted'), null, 'deleted-payee'),
    conditionCase('condition-dp-payee-is-null', 'payee is null beside a deleted payee', idCondition('payee', 'is', null), null, 'deleted-payee'),
    conditionCase('condition-dp-payee-isnot-live', 'payee isNot a live payee beside a deleted payee', idCondition('payee', 'isNot', 'payee-dp-live'), null, 'deleted-payee'),
    conditionCase('condition-dp-payee-oneof', 'payee oneOf a deleted and a live payee', idCondition('payee', 'oneOf', ['payee-dp-deleted', 'payee-dp-live']), null, 'deleted-payee'),
    conditionCase('q1-category-is-not', 'category isNot an id keeps rows with no category', idCondition('category', 'isNot', 'category-target')),
    conditionCase('q1-amount-inflow-isapprox', 'inflow amount isapprox allows 7.5 percent', amountCondition('isapprox', 480, { inflow: true }), null, 'amount-range'),
    conditionCase('q1-amount-inflow-lt', 'inflow amount lt drops zero and outflows', amountCondition('lt', 500, { inflow: true }), null, 'amount-range'),
    conditionCase('q1-amount-outflow-is', 'outflow amount is compares magnitudes', amountCondition('is', 500, { outflow: true }), null, 'amount-range'),
    conditionCase('q1-amount-outflow-gt', 'outflow amount gt compares magnitudes', amountCondition('gt', 500, { outflow: true }), null, 'amount-range'),
    conditionCase('q1-amount-outflow-lte', 'outflow amount lte drops zero and inflows', amountCondition('lte', 500, { outflow: true }), null, 'amount-range'),
  ];
}

// ---------------------------------------------------------------- families

function familyCase(id, description, spec) {
  return {
    id, gate: 'Q3', family: 'family', source: 'named', description, seed: null, oracleOnly: null,
    world: 'family', conditionsOp: 'and', ...spec,
  };
}

function familyCases() {
  return [
    familyCase('q3-date-family-grouping', 'date condition matches every row of the family', {
      kind: 'condition', condition: dateCondition('is', '2026-09-20'),
    }),
    familyCase('q3-account-family-grouping', 'account condition matches every row of the family', {
      kind: 'condition', condition: idCondition('account', 'is', 'acct-family'),
    }),
    familyCase('q3-payee-child-selects-family', 'a child payee match selects the family', {
      kind: 'condition', condition: idCondition('payee', 'is', 'payee-target'),
    }),
    familyCase('q3-category-child-selects-family', 'a child category match selects the family', {
      kind: 'condition', condition: idCondition('category', 'is', 'category-target'),
    }),
    familyCase('q3-amount-range-child-selects-family', 'a child inside an outflow range selects the family; the parent total is outside it', {
      kind: 'condition', condition: amountRangeCondition(1500, 500, { outflow: true }),
    }),
    familyCase('q3-amount-child-selects-family', 'a child below an outflow amount selects the family; the parent total is above it', {
      kind: 'condition', condition: amountCondition('lt', 1500, { outflow: true }),
    }),
    familyCase('q3-free-text-grouped-versus-physical', 'free-text search over child notes', {
      kind: 'search', search: 'needle',
    }),
  ];
}

// ---------------------------------------------------------------- handler cases

const CONDITION_A = idCondition('account', 'is', 'acct-a');
const CONDITION_B = idCondition('payee', 'is', 'payee-b');

function handlerCase(id, description, baseline, candidate) {
  return {
    id, gate: 'Q2', family: 'filter', source: 'named', description, seed: null, oracleOnly: null,
    world: 'empty', kind: 'filter-create',
    baseline: { id: 'baseline-filter', name: 'Baseline', ...baseline },
    candidate,
  };
}

function handlerCases() {
  const base = (conditions, conditionsOp = 'and') => ({ conditions, conditionsOp });
  const candidate = (name, conditions, conditionsOp = 'and') => ({ name, conditions, conditionsOp });
  return [
    handlerCase('q2-exact-condition-equivalence', 'identical conditions under a new name',
      base([CONDITION_A, CONDITION_B]), candidate('Candidate exact', [CONDITION_A, CONDITION_B])),
    handlerCase('q2-reordered-condition-equivalence', 'same conditions in another order',
      base([CONDITION_A, CONDITION_B]), candidate('Candidate reordered', [CONDITION_B, CONDITION_A])),
    handlerCase('q2-duplicate-condition-multiplicity', 'a repeated condition against two distinct ones',
      base([CONDITION_A, CONDITION_B]), candidate('Candidate duplicate multiplicity', [CONDITION_A, CONDITION_A])),
    handlerCase('q2-number-versus-string-value', 'number versus string operand',
      base([idCondition('account', 'is', 7)]), candidate('Candidate string value', [idCondition('account', 'is', '7')])),
    handlerCase('q2-options-key-order', 'options keys in another order',
      base([dateCondition('is', '2026-09', { month: true, year: false })]),
      candidate('Candidate reordered options', [dateCondition('is', '2026-09', { year: false, month: true })])),
    handlerCase('q2-single-condition-and-versus-or', 'one condition joined with and versus or',
      base([CONDITION_A]), candidate('Candidate single or', [CONDITION_A], 'or')),
    handlerCase('q2-multiple-condition-and-versus-or-control', 'two conditions joined with and versus or',
      base([CONDITION_A, CONDITION_B]), candidate('Candidate multi or', [CONDITION_A, CONDITION_B], 'or')),
    handlerCase('q2-duplicate-live-name-precedes-condition-check', 'a duplicate live name is checked before conditions',
      base([CONDITION_A]), candidate('Baseline', [CONDITION_B])),
  ];
}

// ---------------------------------------------------------------- split modes

function splitModeCase(id, description, world, spec) {
  return {
    id, gate: 'Splits', family: 'splitmodes', source: 'named', description, seed: null, oracleOnly: null,
    world, kind: 'split-modes', account: 'checking', search: null, modes: SPLIT_MODES, order: SPLITMODE_ORDER,
    balance: false, ...spec,
  };
}

function splitModeCases() {
  return [
    splitModeCase('split-modes-two-child-family', 'one simple row and a two-child family in every split mode',
      'splitmodes-two-child-family', { projection: ['all', 'inline', 'none', 'grouped'] }),
    splitModeCase('child-note-search', 'free-text search that only a child note matches',
      'splitmodes-child-note-search', { account: null, search: 'Q01-CHILD-NOTE', projection: ['query', 'all', 'grouped'] }),
    splitModeCase('dead-parent-excludes-orphan', 'a deleted parent hides its orphan child and a child of a missing parent',
      'splitmodes-dead-parent', { balance: true, projection: ['all', 'inline', 'balances'] }),
    splitModeCase('flag-disagreement-parent-id-without-is-child', 'parent_id set while is_child is false',
      'splitmodes-flag-disagreement', { projection: ['all', 'inline'] }),
    splitModeCase('default-order', 'date, starting-balance flag, sort order then id',
      'splitmodes-default-order', { projection: ['all'] }),
  ];
}

// ---------------------------------------------------------------- display

function displayCases() {
  return [
    {
      id: 'display-deleted-payee', gate: 'Q1', family: 'display', source: 'named',
      description: 'payee id and name an account read shows for a deleted and a merged-away payee',
      seed: null, oracleOnly: null, world: 'deleted-payee', kind: 'display', account: 'acct-dp',
    },
  ];
}

// ---------------------------------------------------------------- cleared and reconciled

function flag(field, value) {
  return { field, op: 'is', value, type: 'boolean' };
}

function clearanceCases() {
  const clearanceCase = (id, conditions, conditionsOp = 'and') => ({
    id: `clearance-${id}`, gate: 'Q1', family: 'clearance', source: 'named',
    description: conditions.map(({ field, op, value }) => `${field} ${op} ${value}`).join(` ${conditionsOp} `),
    seed: null, oracleOnly: null, world: 'clearance', kind: 'conditions', conditions, conditionsOp,
  });
  const word = value => (value ? 'yes' : 'no');
  const pairs = [true, false].flatMap(cleared => [true, false].flatMap(reconciled => ['and', 'or'].map(op =>
    clearanceCase(`cleared-${word(cleared)}-${op}-reconciled-${word(reconciled)}`, [flag('cleared', cleared), flag('reconciled', reconciled)], op))));
  return [
    ...['cleared', 'reconciled'].flatMap(field => [true, false].map(value => clearanceCase(`${field}-${word(value)}`, [flag(field, value)]))),
    ...pairs,
    clearanceCase('date-and-cleared-yes', [dateCondition('is', '2026-09-01'), flag('cleared', true)]),
    clearanceCase('date-or-cleared-no', [dateCondition('is', '2026-09-10'), flag('cleared', false)], 'or'),
    clearanceCase('date-and-reconciled-no', [dateCondition('gte', '2026-09-02'), flag('reconciled', false)]),
  ];
}

// ---------------------------------------------------------------- transfer and category group

function groupCases() {
  const group = (op, value) => idCondition('category_group', op, value);
  const single = (id, condition) => ({
    ...conditionCase(`group-${id}`, `${condition.field} ${condition.op} ${JSON.stringify(condition.value)}`, condition, null, 'groups'),
    family: 'groups',
  });
  const several = (id, conditions, conditionsOp) => ({
    id: `group-${id}`, gate: 'Q1', family: 'groups', source: 'named',
    description: conditions.map(({ field, op, value }) => `${field} ${op} ${JSON.stringify(value)}`).join(` ${conditionsOp} `),
    seed: null, oracleOnly: null, world: 'groups', kind: 'conditions', conditions, conditionsOp,
  });
  return [
    single('transfer-yes', flag('transfer', true)),
    single('transfer-no', flag('transfer', false)),
    single('payee-is-transfer-payee', idCondition('payee', 'is', 'payee-groups-transfer')),
    single('is-expense', group('is', 'group-expense')),
    single('is-income', group('is', 'group-income')),
    single('is-hidden', group('is', 'group-hidden')),
    single('is-deleted', group('is', 'group-deleted')),
    single('is-nothing', group('is', null)),
    single('is-not-expense', group('isNot', 'group-expense')),
    single('is-not-deleted', group('isNot', 'group-deleted')),
    single('is-not-nothing', group('isNot', null)),
    single('one-of', group('oneOf', ['group-expense', 'group-hidden'])),
    single('one-of-deleted', group('oneOf', ['group-deleted', 'group-income'])),
    single('one-of-none', group('oneOf', [])),
    single('not-one-of', group('notOneOf', ['group-expense', 'group-income'])),
    single('contains', group('contains', 'cafe')),
    single('does-not-contain', group('doesNotContain', 'things')),
    single('matches', group('matches', '^(Income|Hidden)')),
    single('matches-empty', group('matches', '^$')),
    several('transfer-no-and-nothing', [flag('transfer', false), group('is', null)], 'and'),
    several('transfer-yes-or-income', [flag('transfer', true), group('is', 'group-income')], 'or'),
    several('category-nothing-or-hidden', [idCondition('category', 'is', null), group('is', 'group-hidden')], 'or'),
    // What the web's category and group pickers are filled from.
    {
      id: 'group-choices', gate: 'Q1', family: 'groups', source: 'named', description: 'the live categories and groups a picker offers',
      seed: null, oracleOnly: null, world: 'groups', kind: 'choices',
    },
  ];
}

// ---------------------------------------------------------------- notes and tags

// Every text field a value can name with `$`, by the pinned schema's table fields and references. In
// a rule or filter the value is lowercased first, so `_amountOp` cannot be reached from notes.
const ACCOUNT_TEXTS = ['name', 'account_id', 'official_name', 'account_sync_source', 'last_reconciled', 'last_sync', 'bank_sync_status', 'account_group_id.name'];
const PAYEE_TEXTS = ['name', ...ACCOUNT_TEXTS.map(field => `transfer_acct.${field}`)];
export const TEXT_FIELDS = [
  'notes', 'imported_id', 'imported_payee', 'raw_synced_data',
  ...ACCOUNT_TEXTS.map(field => `account.${field}`),
  ...PAYEE_TEXTS.map(field => `payee.${field}`),
  'category.name', 'category.goal_def', 'category.cleanup_def', 'category.group.name',
  'schedule.name', 'schedule.custom_upcoming_length', 'schedule.rule.stage', 'schedule.rule.conditions_op',
  ...PAYEE_TEXTS.map(field => `schedule._payee.${field}`),
  ...ACCOUNT_TEXTS.map(field => `schedule._account.${field}`),
];

function notesCondition(op, value) {
  return { field: 'notes', op, value, type: 'string' };
}

// A query that fails is recorded as its error, never as an empty list.
function textCase(id, conditions, { conditionsOp = 'and', world = 'notes', creates = false } = {}) {
  return {
    id, gate: 'Q6', family: 'text', source: 'named',
    description: conditions.map(({ field, op, value }) => `${field} ${op} ${JSON.stringify(value)}`).join(` ${conditionsOp} `),
    seed: null, oracleOnly: null, world, kind: 'text', conditions, conditionsOp, creates,
  };
}

function textCases() {
  const cases = [];
  const add = (id, op, value, options) => cases.push(textCase(`notes-${id}`, [notesCondition(op, value)], options));
  const values = {
    is: ['coffee', 'COFFEE', '', 'caf\u00e9 \u00e9cole', '\u03bf\u03b4\u03bf\u03c2', "it's", 'first\nsecond'],
    isNot: ['coffee', ''],
    contains: ['coffee', 'CAFE', 'ecole', '%', '50%off', '50\\%', 'off?', 'off\\?', 'first%second', 'first?second', 'a?b', 'a??b', '^', '[b]', "it's", '\u03bf\u03b4\u03bf\u03c2'],
    doesNotContain: ['coffee', '%', '50\\%'],
    matches: ['^iced', 'BEANS', '^\\D$', '^\\d$', '(', '[', '*', '^$', 'beans$', 'first.second', 'first\\ssecond', '\\bcole', '\\w$', '^\\W', 'a[[]b', 'a.b', 'a..b', '^null$', '(?<=iced )coffee', "it's", '(coffee|tea)', '\\u0063offee', '\\p{l}', 'coffee{'],
    hasTags: ['#lunch', 'lunch', '#Lunch', '##lunch', '#lunch #work', '#lunch#work', '#', '  ', '#a.b', '#$notes'],
    hasAnyTag: ['#lunch', '#lunch #work', '#Lunch #a.b', '#'],
  };
  for (const [op, list] of Object.entries(values)) {
    list.forEach((value, index) => add(`${op.toLowerCase()}-${index + 1}`, op, value, { creates: index === 0 }));
  }
  TEXT_FIELDS.forEach(field => add(`is-field-${field.replaceAll('_', '-').replaceAll('.', '-')}`, 'is', `$${field}`));
  const named = {
    'field-notes': '$notes', 'field-uppercase': '$Imported_Payee', 'field-imported-payee': '$imported_payee',
    'field-payee-name': '$payee.name', 'field-category-group-name': '$category.group.name',
    'dollar-alone': '$', 'no-such-field': '$nosuch', 'no-such-payee-field': '$payee.nosuch', 'no-such-path': '$nosuch.name',
    'path-through-text': '$notes.name', 'field-amount': '$amount', 'field-date': '$date', 'field-cleared': '$cleared',
    'field-category': '$category', 'field-id': '$id', 'field-error': '$error', 'field-schedule-amount-op': '$schedule._amountOp',
    'field-with-space': '$ notes', 'colon-alone': ':', parameter: ':param',
    'escaped-reference': '\\$notes', 'escaped-dollar': '\\$', 'escaped-dollar-inside': 'a\\$b', 'escaped-colon': '\\:param',
    'colon-inside': 'x:param', 'dollar-inside': 'a$b',
  };
  for (const [id, value] of Object.entries(named)) {
    const listed = value.startsWith('$') && TEXT_FIELDS.includes(value.slice(1));
    for (const op of listed ? ['isNot', 'matches'] : ['is', 'isNot', 'matches']) add(`${op.toLowerCase()}-${id}`, op, value, { creates: op === 'is' && id === 'no-such-field' });
  }
  for (const id of ['field-notes', 'escaped-reference', 'parameter', 'escaped-colon']) {
    for (const op of ['contains', 'doesNotContain', 'hasTags', 'hasAnyTag']) add(`${op.toLowerCase()}-${id}`, op, named[id]);
  }
  const checking = idCondition('account', 'is', 'acct-notes');
  const food = idCondition('category', 'is', 'category-notes-food');
  return [
    ...cases,
    textCase('notes-beside-category-and', [notesCondition('contains', 'coffee'), food]),
    textCase('notes-beside-category-or', [notesCondition('hasTags', '#work'), food], { conditionsOp: 'or' }),
    textCase('notes-reference-beside-category-or', [notesCondition('is', '$payee.name'), food], { conditionsOp: 'or' }),
    textCase('notes-is-not-null-reference-beside-category-or', [notesCondition('isNot', '$imported_payee'), food], { conditionsOp: 'or' }),
    textCase('notes-failing-beside-account-and', [checking, notesCondition('is', '$nosuch')]),
    textCase('notes-failing-beside-account-or', [checking, notesCondition('is', ':param')], { conditionsOp: 'or' }),
  ];
}

// ---------------------------------------------------------------- empty values, deleted accounts, names

function valueCases() {
  const value = (id, condition, world) => ({
    ...conditionCase(`value-${id}`, `${condition.field} ${condition.op} ${JSON.stringify(condition.value)}`, condition, null, world),
    family: 'values',
  });
  const account = (op, operand) => idCondition('account', op, operand);
  return [
    // Left behind when the web's editor goes from "on budget" back to an operator with a value.
    value('account-is-not-empty', account('isNot', ''), 'query'),
    value('account-is-empty', account('is', ''), 'query'),
    value('account-not-one-of-empty', account('notOneOf', ['']), 'query'),
    value('account-one-of-empty', account('oneOf', ['']), 'query'),
    value('account-one-of-empty-and-id', account('oneOf', ['', 'acct-on-1']), 'query'),
    value('account-not-one-of-none', account('notOneOf', []), 'query'),
    value('payee-is-empty', idCondition('payee', 'is', ''), 'query'),
    value('payee-is-not-empty', idCondition('payee', 'isNot', ''), 'query'),
    value('payee-one-of-null-and-id', idCondition('payee', 'oneOf', [null, 'payee-target', 'payee-target']), 'query'),
    value('payee-not-one-of-null-and-id', idCondition('payee', 'notOneOf', [null, 'payee-target']), 'query'),
    value('payee-not-one-of-null-and-empty', idCondition('payee', 'notOneOf', [null, '']), 'query'),
    value('category-is-not-empty', idCondition('category', 'isNot', ''), 'query'),
    value('category-is-space', idCondition('category', 'is', ' '), 'query'),
    value('category-is-not-space', idCondition('category', 'isNot', ' '), 'query'),
    value('group-is-not-empty', idCondition('category_group', 'isNot', ''), 'groups'),
    ...['contains', 'doesNotContain', 'matches'].map(op => value(`payee-${op.toLowerCase()}-empty-text`, idCondition('payee', op, ''), 'query')),
    value('category-contains-empty-text', idCondition('category', 'contains', ''), 'query'),
    value('group-contains-empty-text', idCondition('category_group', 'contains', ''), 'groups'),
    value('deleted-account-is', account('is', 'acct-gone'), 'deleted-account'),
    value('deleted-account-is-not', account('isNot', 'acct-gone'), 'deleted-account'),
    value('deleted-account-one-of', account('oneOf', ['acct-gone', 'acct-live']), 'deleted-account'),
    value('deleted-account-not-one-of', account('notOneOf', ['acct-gone', 'acct-live']), 'deleted-account'),
    value('deleted-account-is-not-live', account('isNot', 'acct-live'), 'deleted-account'),
    value('deleted-account-is-nothing', account('is', null), 'deleted-account'),
    value('deleted-account-is-not-nothing', account('isNot', null), 'deleted-account'),
    value('deleted-account-on-budget', account('onBudget', null), 'deleted-account'),
    value('deleted-account-off-budget', account('offBudget', null), 'deleted-account'),
    value('deleted-account-contains', account('contains', 'savings'), 'deleted-account'),
    value('deleted-account-does-not-contain', account('doesNotContain', 'checking'), 'deleted-account'),
    value('deleted-account-matches-empty', account('matches', '^$'), 'deleted-account'),
  ];
}

// A pattern for a name is read like one for notes, but keeps its case.
function nameTextCases() {
  const values = {
    'field-payee-name': ['payee', '$payee.name'], 'field-notes': ['payee', '$notes'], 'field-imported-payee': ['payee', '$imported_payee'],
    'field-wrong-case': ['payee', '$Notes'], 'no-such-field': ['payee', '$nosuch'], 'dollar-alone': ['payee', '$'],
    parameter: ['payee', ':param'], 'escaped-dollar': ['payee', '\\$'], 'escaped-dollar-after-text': ['payee', 'coffee\\$'],
    'field-schedule-amount-op': ['payee', '$schedule._amountOp'], 'field-amount': ['payee', '$amount'],
    'account-field': ['account', '$account.name'], 'account-official-name': ['account', '$notes'],
    'category-field': ['category', '$category.name'], 'category-notes': ['category', '$notes'],
    'group-field': ['category_group', '$category.group.name'], 'group-notes': ['category_group', '$notes'],
    'group-parameter': ['category_group', ':param'],
  };
  const food = idCondition('category', 'is', 'category-notes-food');
  return [
    ...Object.entries(values).map(([id, [field, pattern]]) =>
      textCase(`name-matches-${id}`, [idCondition(field, 'matches', pattern)], { creates: id === 'no-such-field' })),
    textCase('name-contains-escaped-dollar', [idCondition('payee', 'contains', 'cof\\$')]),
    textCase('name-contains-field', [idCondition('payee', 'contains', '$notes')]),
    // A field that differs between the rows of one split family.
    textCase('name-account-field-in-family', [idCondition('account', 'matches', '$notes')], { world: 'account-text' }),
    textCase('name-account-field-in-family-and-date', [idCondition('account', 'matches', '$notes'), dateCondition('is', '2026-09-01')], { world: 'account-text' }),
    textCase('name-account-field-in-family-or-category', [idCondition('account', 'matches', '$notes'), idCondition('category', 'is', 'category-text')],
      { world: 'account-text', conditionsOp: 'or' }),
    textCase('name-account-text-in-family', [idCondition('account', 'matches', '^Check')], { world: 'account-text' }),
    textCase('name-failing-beside-category-or', [food, idCondition('account', 'matches', '$nosuch')], { conditionsOp: 'or' }),
  ];
}

// ---------------------------------------------------------------- stored filters opened on the page

// `dropped` is the author's intent: whether the condition list holds one Actual cannot build. The
// recorded compile errors have to agree. What the page then does is only ever recorded.
function openedCase(id, conditions, conditionsOp, dropped, world = 'query') {
  return {
    id: `opened-${id}`, gate: 'Q4', family: 'opened', source: 'named',
    description: `the account page opens a stored filter: ${id.replaceAll('-', ' ')}`,
    seed: null, oracleOnly: null, world, kind: 'opened', conditions, conditionsOp, dropped,
  };
}

const VALID_ACCOUNT = idCondition('account', 'is', 'acct-on-2');

// Each is stored alone and beside a valid condition, joined with `and` and with `or`.
const INVALID_CONDITIONS = {
  'notes-contains-empty': { field: 'notes', op: 'contains', value: '', type: 'string' },
  'notes-matches-empty': { field: 'notes', op: 'matches', value: '', type: 'string' },
  'notes-hastags-empty': { field: 'notes', op: 'hasTags', value: '', type: 'string' },
  'notes-is-null': { field: 'notes', op: 'is', value: null, type: 'string' },
  'cleared-number': flag('cleared', 1),
  'cleared-text': flag('cleared', 'true'),
  'cleared-null': flag('cleared', null),
  'cleared-isnot': { ...flag('cleared', true), op: 'isNot' },
  'date-empty': dateCondition('is', ''),
  'date-impossible': dateCondition('is', '2026-13-45'),
  'date-gt-month': dateCondition('gt', '2026-09'),
  'amount-text': amountCondition('is', '500'),
  'amount-null': amountCondition('is', null),
  'amount-range-one-bound': { field: 'amount', op: 'isbetween', value: { num1: -1500 }, type: 'number' },
  'date-range-month-bounds': dateCondition('isbetween', { num1: '2026-09', num2: '2026-10' }),
  'account-oneof-text': idCondition('account', 'oneOf', 'acct-on-2'),
  'unknown-operator': idCondition('account', 'sounds', 'acct-on-2'),
  'unknown-field': { field: 'colour', op: 'is', value: 'red', type: 'string' },
  // The name earlier Actualist versions stored for `payee`.
  'description-field': idCondition('description', 'is', 'payee-exact'),
  'missing-value': { field: 'date', op: 'is', type: 'date' },
  'missing-operator': { field: 'account', value: 'acct-on-2', type: 'id' },
};

// Keys Actual ignores. The first three are what a report's "show activity" adds (showActivity.ts).
const REPORT_AMOUNT = isOutflow => ({ field: 'amount', op: 'gte', value: 0, options: { type: 'number', inflow: !isOutflow, outflow: isOutflow } });
const REPORT_END_DATE = { field: 'date', op: 'lte', value: '2026-09-20', options: { date: true } };
const EXTRA_KEYS = {
  'report-date': [REPORT_END_DATE],
  'report-inflow': [REPORT_AMOUNT(false)],
  'report-outflow': [REPORT_AMOUNT(true)],
  'report-drilldown': [
    idCondition('category', 'oneOf', ['category-target', 'category-exact']), dateCondition('gte', '2026-09-19'), REPORT_END_DATE,
    REPORT_AMOUNT(true), idCondition('account', 'notOneOf', ['acct-off']),
  ],
  'date-note': [dateCondition('gt', '2026-09-20', { note: 'x' })],
  'date-month-on-day': [dateCondition('is', '2026-09-20', { month: true })],
  'date-year-on-month': [dateCondition('is', '2026-09', { year: true, date: true })],
  'date-range-option': [dateCondition('isbetween', { num1: '2026-09-20', num2: '2026-09-21' }, { date: true })],
  'amount-month': [amountCondition('lt', -1000, { month: true })],
  'amount-text-inflow': [amountCondition('gt', 0, { inflow: 'yes' })],
  'amount-number-outflow': [amountCondition('gte', 2000, { outflow: 1, inflow: 0 })],
  'amount-empty-directions': [amountCondition('lt', 0, { outflow: '', inflow: null })],
  'amount-both-directions': [amountCondition('gte', 2000, { inflow: true, outflow: true })],
  'amount-range-text-outflow': [amountRangeCondition(1000, 2000, { outflow: 'no' })],
  'amount-range-note': [amountRangeCondition(-1000, -2000, { note: 'x' })],
  'id-option': [{ ...VALID_ACCOUNT, options: { inflow: true } }],
  'flag-option': [{ ...flag('cleared', false), options: { note: 'x' } }],
  'notes-option': [{ ...notesCondition('contains', 'exact'), options: { note: 'x' } }],
  'unknown-key': [{ ...VALID_ACCOUNT, colour: 'red' }],
  'wrong-type': [{ ...VALID_ACCOUNT, type: 'string' }],
};

function openedCases() {
  const dateRange = value => dateCondition('isbetween', value);
  const extra = { num3: 5, note: 'kept', nested: { a: [1, null] } };
  const dates = { num1: '2026-09-20', num2: '2026-09-19' };
  const amounts = { num1: -1500, num2: -3000 };
  return [
    openedCase('date-range', [dateRange(dates)], 'and', false),
    openedCase('date-range-extra-keys', [dateRange({ ...extra, ...dates })], 'and', false),
    openedCase('amount-range', [amountRangeCondition(amounts.num1, amounts.num2)], 'and', false),
    openedCase('amount-range-extra-keys', [{ ...amountRangeCondition(0, 0), value: { ...extra, ...amounts } }], 'and', false),
    openedCase('amount-range-outflow-extra-keys',
      [{ ...amountRangeCondition(0, 0, { outflow: true }), value: { ...extra, num1: 1500, num2: 3000 } }], 'and', false),
    openedCase('range-extra-keys-or-account', [dateRange({ ...extra, ...dates }), VALID_ACCOUNT], 'or', false),
    ...Object.entries(EXTRA_KEYS).map(([id, conditions]) => openedCase(`extra-${id}`, conditions, 'and', false)),
    openedCase('account-field-in-family', [idCondition('account', 'matches', '$notes')], 'and', false, 'account-text'),
    openedCase('extra-unknown-key-or-date', [{ ...VALID_ACCOUNT, colour: 'red' }, dateCondition('lt', '2026-09-20', { note: 'x' })], 'or', false),
    ...Object.entries(INVALID_CONDITIONS).flatMap(([id, condition]) => ['and', 'or'].flatMap(op => [
      openedCase(`${id}-beside-valid-${op}`, [VALID_ACCOUNT, condition], op, true),
      openedCase(`${id}-alone-${op}`, [condition], op, true),
    ])),
  ];
}

// ---------------------------------------------------------------- both directions

// `from` is stored by Actual's own filter-create, read by Actualist and edited there. `stored` is what
// Actualist has to write for that edit; Actual reads it back and answers with rows.
function roundTripCase(id, world, from, stored, conditionsOp = 'and') {
  return {
    id: `roundtrip-${id}`, gate: 'Q4', family: 'roundtrip', source: 'named',
    description: `an edit written here and read back: ${id.replaceAll('-', ' ')}`,
    seed: null, oracleOnly: null, world, kind: 'roundtrip',
    from: { conditions: from, conditionsOp }, stored: { conditions: stored, conditionsOp },
  };
}

function roundTripCases() {
  const onBudget = value => idCondition('account', 'onBudget', value);
  const month = dateCondition('is', '2026-09', { month: true });
  const account = id => idCondition('account', 'is', id);
  const dateRange = num2 => dateCondition('isbetween', { note: 'kept', num1: '2026-09-20', num2 });
  const amountRange = num1 => ({ ...amountRangeCondition(0, 0), value: { extra: { a: [1] }, num1, num2: -3000 } });
  return [
    roundTripCase('cleared-to-no', 'clearance',
      [flag('cleared', true), flag('reconciled', false)], [flag('cleared', false), flag('reconciled', false)]),
    roundTripCase('add-cleared-beside-month', 'clearance', [month], [month, flag('cleared', true)]),
    roundTripCase('first-on-budget-to-off', 'query',
      [onBudget(null), onBudget('abc')], [idCondition('account', 'offBudget', null), onBudget('abc')], 'or'),
    roundTripCase('remove-first-on-budget', 'query', [onBudget(null), onBudget('abc')], [onBudget('abc')], 'or'),
    roundTripCase('second-duplicate-changed', 'query',
      [account('acct-on-2'), account('acct-on-2')], [account('acct-on-2'), account('acct-on-1')], 'or'),
    roundTripCase('date-range-second-bound', 'query', [dateRange('2026-09-19')], [dateRange('2026-09-21')]),
    roundTripCase('amount-range-first-bound', 'query', [amountRange(-1500)], [amountRange(-500)]),
    roundTripCase('report-drilldown-add-cleared', 'query',
      [REPORT_END_DATE, REPORT_AMOUNT(true), idCondition('account', 'isNot', '')],
      [REPORT_END_DATE, REPORT_AMOUNT(true), idCondition('account', 'isNot', ''), flag('cleared', false)]),
    roundTripCase('unknown-keys-kept', 'query',
      [{ ...VALID_ACCOUNT, colour: 'red' }, { ...VALID_ACCOUNT, colour: 'blue' }, idCondition('payee', 'contains', '')],
      [{ ...VALID_ACCOUNT, colour: 'red' }, idCondition('payee', 'contains', '')]),
    roundTripCase('empty-text-changed', 'query',
      [idCondition('payee', 'contains', ''), dateCondition('gte', '2026-09-20', { date: true })],
      [idCondition('payee', 'contains', 'exact'), dateCondition('gte', '2026-09-20', { date: true })]),
    roundTripCase('group-changed-beside-transfer', 'groups',
      [flag('transfer', false), idCondition('category_group', 'is', 'group-expense')],
      [flag('transfer', false), idCondition('category_group', 'is', 'group-hidden')]),
    roundTripCase('transfer-to-yes', 'groups',
      [idCondition('category_group', 'notOneOf', ['group-income']), flag('transfer', false)],
      [idCondition('category_group', 'notOneOf', ['group-income']), flag('transfer', true)]),
    roundTripCase('notes-reference-kept', 'notes',
      [notesCondition('is', '$Imported_Payee'), flag('cleared', true)], [notesCondition('is', '$Imported_Payee'), flag('cleared', false)]),
    roundTripCase('notes-text-changed', 'notes', [notesCondition('contains', 'coffee')], [notesCondition('contains', 'bean')]),
    roundTripCase('notes-add-tags', 'notes',
      [idCondition('account', 'is', 'acct-notes')], [idCondition('account', 'is', 'acct-notes'), notesCondition('hasAnyTag', 'work #a.b')]),
  ];
}

// ---------------------------------------------------------------- conditions written here

// `from` is stored by Actual's own filter-create and opened in Actualist's filter editor. Each write is what
// Actualist has to store once the editor holds those conditions instead; Actual reads it back and answers
// with rows. A condition `from` already holds stays untouched, any other is entered in the editor.
function writtenCase(id, world, from, writes) {
  return {
    id: `written-${id}`, gate: 'Q4', family: 'written', source: 'named',
    description: `conditions entered in Actualist's editor and read back: ${id.replaceAll('-', ' ')}`,
    seed: null, oracleOnly: null, world, kind: 'written', from: { conditions: from, conditionsOp: 'and' },
    writes: Object.entries(writes).map(([writeID, conditions]) => ({ id: writeID, conditions: [conditions].flat() })),
  };
}

// An ID field's operators, each with a value of its own. Actualist stores a list in ID order.
function idWrites(field, values) {
  return Object.fromEntries(Object.entries(values).map(([name, value]) => {
    const op = name.replace('-nothing', '');
    return [name, idCondition(field, op, value)];
  }));
}

function writtenCases() {
  const amounts = (prefix, values, options) => Object.fromEntries(
    Object.entries(values).map(([op, value]) => [`${prefix}-${op}`, amountCondition(op, value, options)]));
  const day = '2026-09-20';
  const cleared = flag('cleared', true);
  const transferPayee = idCondition('payee', 'is', 'payee-groups-transfer');
  return [
    writtenCase('dates', 'dates', [dateCondition('isbetween', { num1: '2026-09-21', num2: '2026-09-30' })], {
      ...Object.fromEntries(['is', 'isapprox', 'gt', 'gte', 'lt', 'lte'].map(op => [op, dateCondition(op, day)])),
      month: dateCondition('is', '2026-09', { month: true }),
      year: dateCondition('is', '2026', { year: true }),
    }),
    writtenCase('amounts', 'amount-range', [amountRangeCondition(-10, 10)], {
      ...amounts('any', { is: -500, isapprox: -480, gt: -1, gte: -1, lt: -500, lte: -1 }),
      ...amounts('inflow', { is: 500, isapprox: 480, gt: 500, gte: 1, lt: 500, lte: 500 }, { inflow: true }),
      ...amounts('outflow', { is: 500, isapprox: 480, gt: 500, gte: 1, lt: 500, lte: 500 }, { outflow: true }),
    }),
    writtenCase('accounts', 'query', [idCondition('account', 'is', 'acct-family')], idWrites('account', {
      isNot: 'acct-on-1', oneOf: ['acct-off', 'acct-on-1'], notOneOf: ['acct-on-1', 'acct-on-2'],
      contains: 'primary', doesNotContain: 'primary', matches: '^Secondary', onBudget: null,
    })),
    writtenCase('payees', 'query', [idCondition('payee', 'contains', 'exact')], idWrites('payee', {
      is: 'payee-target', isNot: 'payee-exact', oneOf: ['payee-after', 'payee-target'], notOneOf: ['payee-after', 'payee-exact'],
      doesNotContain: 'shop', matches: '^Mapped', 'is-nothing': null, 'isNot-nothing': null,
    })),
    writtenCase('categories', 'query', [idCondition('category', 'is', 'category-before')], idWrites('category', {
      is: 'category-target', isNot: 'category-target', oneOf: ['category-after', 'category-target'],
      notOneOf: ['category-after', 'category-exact'], contains: 'mapped', doesNotContain: 'sibling', matches: '^Exact',
      'is-nothing': null, 'isNot-nothing': null,
    })),
    writtenCase('category-groups', 'groups', [idCondition('category_group', 'is', 'group-hidden')], idWrites('category_group', {
      isNot: 'group-expense', oneOf: ['group-hidden', 'group-income'], notOneOf: ['group-expense', 'group-income'],
      contains: 'cafe', doesNotContain: 'things', matches: '^Inc', 'is-nothing': null, 'isNot-nothing': null,
    })),
    writtenCase('notes', 'notes', [notesCondition('contains', 'tea')], {
      is: notesCondition('is', 'coffee'), isNot: notesCondition('isNot', 'coffee'),
      doesNotContain: notesCondition('doesNotContain', 'coffee'), matches: notesCondition('matches', '^iced'),
      hasTags: notesCondition('hasTags', '#lunch #work'),
    }),
    writtenCase('reconciled', 'clearance', [cleared], {
      yes: [cleared, flag('reconciled', true)], no: [cleared, flag('reconciled', false)],
    }),
    writtenCase('transfer', 'groups', [transferPayee], { no: [transferPayee, flag('transfer', false)] }),
  ];
}

// ---------------------------------------------------------------- filters updated on both sides

// `from` is a stored filter, created by Actual (`web`) or in the form Actualist stores one (`here`).
// Actual's own filter-update turns it into `to`. The replay makes the same change here, and opens what
// Actual left.
function updateCase(id, startedBy, world, from, change) {
  return {
    id: `update-${startedBy}-${id}`, gate: 'Q4', family: 'update', source: 'named',
    description: `a filter created ${startedBy === 'web' ? 'by Actual' : 'here'} and updated in both: ${id.replaceAll('-', ' ')}`,
    seed: null, oracleOnly: null, world, kind: 'update', startedBy, from, to: { ...from, ...change },
  };
}

function updateCases() {
  const keptDetail = idCondition('account', 'onBudget', 'abc');
  const savings = idCondition('account', 'is', 'acct-on-2');
  const exactShop = idCondition('payee', 'is', 'payee-exact');
  const beforeCategory = idCondition('category', 'is', 'category-before');
  const filter = (name, conditions, conditionsOp = 'and') => ({ name, conditions, conditionsOp });
  return [
    updateCase('condition', 'web', 'query', filter('Exact', [keptDetail, exactShop]),
      { conditions: [keptDetail, idCondition('payee', 'isNot', 'payee-exact')] }),
    updateCase('name', 'web', 'clearance', filter('Locked', [keptDetail, flag('reconciled', true)]), { name: 'Reconciled rows' }),
    updateCase('and-to-or', 'web', 'query', filter('Savings lately', [dateCondition('gte', '2026-09-20'), savings]), { conditionsOp: 'or' }),
    updateCase('condition', 'here', 'query', filter('Before', [savings, beforeCategory]),
      { conditions: [savings, idCondition('category', 'isNot', 'category-before')] }),
    updateCase('name', 'here', 'query', filter('Sibling', [idCondition('account', 'is', 'acct-on-1'), notesCondition('contains', 'context')]),
      { name: 'Sibling rows' }),
    updateCase('or-to-and', 'here', 'query', filter('Savings or shop', [savings, exactShop], 'or'), { conditionsOp: 'and' }),
  ];
}

// ---------------------------------------------------------------- picking and deleting filters

// Drives the page. `lists` holds every condition list a step can leave it with; the page's compile
// request fails the run for any other.
function selectionCases() {
  const since = dateCondition('gte', '2026-09-20');
  const savings = idCondition('account', 'is', 'acct-on-2');
  const checking = idCondition('account', 'is', 'acct-on-1');
  const exactShop = idCondition('payee', 'is', 'payee-exact');
  const otherPayee = idCondition('payee', 'isNot', 'payee-exact');
  const recent = { name: 'Recent savings', conditions: [since, savings], conditionsOp: 'and' };
  const either = {
    name: 'Merchant or asset', conditionsOp: 'or',
    conditions: [idCondition('payee', 'is', 'payee-target'), idCondition('account', 'is', 'acct-off')],
  };
  const selectionCase = (id, description, steps, lists = []) => ({
    id: `selection-${id}`, gate: 'Q5', family: 'selection', source: 'named', description, seed: null, oracleOnly: null,
    world: 'query', kind: 'selection', filters: [recent, either], steps,
    lists: [recent.conditions, either.conditions, ...lists],
  });
  return [
    selectionCase('add-and-change-condition', 'a condition added to an active saved filter, then changed',
      [{ do: 'saved', filter: 0 }, { do: 'add', condition: exactShop }, { do: 'change', from: exactShop, to: otherPayee }],
      [[since, savings, exactShop], [since, savings, otherPayee]]),
    selectionCase('saved-replaces-saved', 'a saved filter picked while another is active and unchanged',
      [{ do: 'saved', filter: 0 }, { do: 'saved', filter: 1 }]),
    selectionCase('saved-replaces-unsaved', 'a saved filter picked over unsaved conditions',
      [{ do: 'add', condition: checking }, { do: 'saved', filter: 1 }], [[checking]]),
    selectionCase('delete-active', 'the active saved filter deleted from its own menu',
      [{ do: 'saved', filter: 1 }, { do: 'delete-active' }]),
  ];
}

// Actual's Uncategorized page, plain and with conditions applied to it. `accountID` adds Actual's own
// account filter to the page's query, as an account's list narrows it here.
function uncategorizedCases() {
  const conditionsByName = {
    plain: [[], 'and'],
    'cleared-yes': [[flag('cleared', true)], 'and'],
    'shop-and-cleared-no': [[idCondition('payee', 'is', 'payee-un-shop'), flag('cleared', false)], 'and'],
    'cleared-yes-or-large': [[flag('cleared', true), amountCondition('lt', -500)], 'or'],
  };
  return Object.entries(conditionsByName).flatMap(([id, [conditions, conditionsOp]]) => [null, 'acct-un-on'].map(accountID => ({
    id: `uncategorized-${id}-${accountID === null ? 'everywhere' : 'in-account'}`, gate: 'Q5', family: 'uncategorized',
    source: 'named', description: `the uncategorized page, ${id.replaceAll('-', ' ')}`, seed: null, oracleOnly: null,
    world: 'uncategorized', kind: 'uncategorized', conditions, conditionsOp, accountID,
  })));
}

// ---------------------------------------------------------------- plan

export const ORACLE_ONLY_FIELDS = [];
export const FAMILIES = ['condition', 'family', 'filter', 'splitmodes', 'display', 'clearance', 'groups', 'values', 'text', 'opened', 'roundtrip', 'selection', 'uncategorized', 'written', 'update'];

export function buildPlan() {
  const cases = [
    ...conditionCases(), ...familyCases(), ...handlerCases(), ...splitModeCases(), ...displayCases(),
    ...clearanceCases(), ...groupCases(), ...valueCases(), ...textCases(), ...nameTextCases(), ...openedCases(), ...roundTripCases(), ...selectionCases(), ...uncategorizedCases(),
    ...writtenCases(), ...updateCases(),
  ];
  return { seed: SEED, timeZone: TIME_ZONE, worlds: WORLDS, cases };
}

export function oracleOnlyEntries(plan) {
  return plan.cases
    .filter(planCase => planCase.oracleOnly !== null)
    .map(planCase => ({ id: planCase.id, reason: planCase.oracleOnly }));
}

// The Actualist-visible projection written to Splits/grouped-query-cases.json.
// Keys keep the order of the original hand-written file.
export function groupedQueryProjection(record, planCase) {
  const projected = { id: record.id };
  for (const key of planCase.projection) {
    if (key === 'query') projected.query = planCase.search;
    else if (key === 'balances') projected.balances = record.balances;
    else projected[key] = record.results[key].ids;
  }
  return projected;
}

function canonicalJSON(value) {
  return JSON.stringify(value, (_, item) => (item !== null && typeof item === 'object' && !Array.isArray(item)
    ? Object.fromEntries(Object.keys(item).sort().map(key => [key, item[key]]))
    : item));
}

function rootOf(world, id) {
  const found = world.transactions.find(candidate => candidate.id === id);
  return found?.isChild && found.parentID ? found.parentID : id;
}

// Structural checks of the author's expectations against a recorded case. It
// never compares recorded values with hand-written ones.
export function expectationFailures(record, planCase) {
  const failures = [];
  const world = WORLDS[planCase.world];
  const sorted = ids => JSON.stringify([...ids].sort());
  if (['condition', 'conditions', 'search'].includes(planCase.kind)) {
    if (record.compiled.errors.length > 0) failures.push(`compile errors: ${JSON.stringify(record.compiled.errors)}`);
    const roots = new Set(record.physical.ids.map(id => rootOf(world, id)));
    if (sorted(record.grouped.rootIDs) !== sorted([...roots])) failures.push('grouped roots differ from the roots of the physical matches');
    const displayed = new Set(record.grouped.displayedIDs);
    for (const id of record.physical.ids) {
      if (!displayed.has(id)) failures.push(`physical match ${id} is missing from the grouped family`);
    }
    if (sorted(record.grouped.contextIDs) !== sorted(record.grouped.displayedIDs.filter(id => !record.physical.ids.includes(id)))) {
      failures.push('context ids are not the grouped rows that are not physical matches');
    }
  }
  if (planCase.kind === 'condition') {
    const filter = record.filter;
    if (filter.outcome !== 'created') failures.push(`filter-create ${filter.outcome}: ${filter.error}`);
    else if (JSON.stringify(filter.row?.conditions) !== JSON.stringify([planCase.condition])) failures.push('stored conditions differ from the authored condition');
    if (!filter.messages.every(message => message.dataset === 'transaction_filters')) failures.push('filter-create touched another dataset');
  }
  if (planCase.kind === 'choices') {
    if (!Array.isArray(record.categoryIDs) || !Array.isArray(record.groupIDs)) failures.push('no categories or groups were recorded');
  }
  if (planCase.kind === 'text') {
    if (record.compiled.errors.length > 0) failures.push(`compile errors: ${JSON.stringify(record.compiled.errors)}`);
    if ((record.queryError === null) !== Array.isArray(record.physical?.ids)) failures.push('neither rows nor an error were recorded');
    if (planCase.creates && record.filter?.outcome !== 'created') failures.push(`filter-create ${record.filter?.outcome}: ${record.filter?.error}`);
  }
  if (planCase.kind === 'opened') {
    if (record.filter.outcome !== 'created') failures.push(`filter-create ${record.filter.outcome}: ${record.filter.error}`);
    if (JSON.stringify(record.filter.row?.conditions) !== JSON.stringify(planCase.conditions)) failures.push('stored conditions differ from the plan');
    if ((record.compiled.errors.length > 0) !== planCase.dropped) failures.push(`compile errors: ${JSON.stringify(record.compiled.errors)}`);
    if (record.page.queried) {
      if (!Array.isArray(record.page.physical?.ids)) failures.push('the page queried but no rows were recorded');
    } else if (!record.page.fallbackText || !record.page.error) {
      failures.push('the page neither queried nor showed its own error');
    }
  }
  if (planCase.kind === 'roundtrip') {
    for (const side of ['from', 'stored']) {
      if (record[side].compiled.errors.length > 0) failures.push(`${side}: compile errors: ${JSON.stringify(record[side].compiled.errors)}`);
      if (canonicalJSON(record[side].conditions) !== canonicalJSON(planCase[side].conditions)) failures.push(`${side}: conditions differ from the plan`);
    }
  }
  // What Actual reads back is what the plan says was stored, and it builds every condition.
  const readBack = (place, stored, conditions) => {
    if (stored.compiled.errors.length > 0) failures.push(`${place}: compile errors: ${JSON.stringify(stored.compiled.errors)}`);
    if (canonicalJSON(stored.conditions) !== canonicalJSON(conditions)) failures.push(`${place}: conditions differ from the plan`);
  };
  if (planCase.kind === 'written') {
    readBack('from', record.from, planCase.from.conditions);
    if (JSON.stringify(record.writes.map(write => write.id)) !== JSON.stringify(planCase.writes.map(write => write.id))) failures.push('not every write was recorded');
    record.writes.forEach((write, index) => {
      readBack(write.id, write, planCase.writes[index].conditions);
      if (sorted(write.physical.ids) === sorted(record.from.physical.ids)) failures.push(`${write.id}: lists the same rows as before the edit`);
    });
  }
  if (planCase.kind === 'update') {
    readBack('from', record.from, planCase.from.conditions);
    readBack('updated', record.updated, planCase.to.conditions);
    readBack('stored', record.stored, planCase.to.conditions);
    const renamed = planCase.from.name !== planCase.to.name;
    if (record.updated.row.name !== planCase.to.name || record.updated.row.conditionsOp !== planCase.to.conditionsOp) failures.push('filter-update did not store the change');
    if ((sorted(record.updated.physical.ids) === sorted(record.from.physical.ids)) !== renamed) failures.push('only a rename may list the same rows as before');
  }
  if (planCase.kind === 'selection') {
    if (record.steps.length !== planCase.steps.length) failures.push('not every step was recorded');
    for (const step of record.steps) {
      if (!step.queried || !Array.isArray(step.physical?.ids)) failures.push(`${step.do}: no settled list`);
    }
    const deletions = planCase.steps.filter(step => step.do === 'delete-active').length;
    if (record.deletions.length !== deletions) failures.push(`${record.deletions.length} filters deleted, planned ${deletions}`);
  }
  if (planCase.kind === 'uncategorized') {
    if (!record.page.queried || !Array.isArray(record.page.physical?.ids)) failures.push('no settled list');
    if (record.page.conditions?.length !== planCase.conditions.length) failures.push('the page does not hold the planned conditions');
  }
  if (planCase.kind === 'filter-create') {
    if (record.filter.outcome === 'other-error') failures.push(`unclassified filter-create error: ${record.filter.error}`);
    const created = record.filter.outcome === 'created';
    if (record.filter.rows.length !== (created ? 2 : 1)) failures.push('filter row count does not match the outcome');
    if ((record.filter.messages.length > 0) !== created) failures.push('CRDT messages do not match the outcome');
  }
  if (planCase.kind === 'split-modes') {
    for (const mode of planCase.modes) {
      if (!Array.isArray(record.results[mode]?.ids)) failures.push(`${mode}: no ids recorded`);
    }
    if (planCase.balance && typeof record.balances?.[planCase.account] !== 'number') failures.push('no account balance recorded');
  }
  return failures;
}
