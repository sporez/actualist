// The undo parity plan: the seed world and every case's user input. Pure input, no
// expectations; the oracle runner decides what Actual's mobile UI would send and records what
// Actual's handlers and undo() did. Actual's sources for each action are in README.md.
export const TIME_ZONE = 'UTC';
// The clock the runner freezes; the current month is its month.
export const TODAY = '2026-09-15';
// The months whose spreadsheet cells exist (Actual's createdMonths). 2026-10 has no budget rows,
// so a template Apply there creates every row it writes.
export const SHEET_MONTHS = ['2026-09', '2026-10'];
export const BUDGET_MONTH = '2026-09';

// Explicit ids throughout; the envelope budget is Actual's default.
export const WORLD = {
  accounts: [
    { id: 'acct-checking', name: 'Checking' },
    { id: 'acct-card', name: 'Card' },
  ],
  // Actual's envelope summary needs an income group to build the sheet, so the world has one empty of
  // transactions: upstream's createSummary reads the income group's id.
  groups: [
    { id: 'grp-expenses', name: 'Expenses' },
    { id: 'grp-income', name: 'Income', is_income: 1 },
  ],
  categories: [
    { id: 'cat-groceries', name: 'Groceries', group: 'grp-expenses' },
    { id: 'cat-dining', name: 'Dining', group: 'grp-expenses' },
    { id: 'cat-bills', name: 'Bills', group: 'grp-expenses' },
    // No template, but a stored goal in 2026-09: an Apply clears it as an orphan goal.
    { id: 'cat-misc', name: 'Misc', group: 'grp-expenses' },
    { id: 'cat-income', name: 'Income', group: 'grp-income', is_income: 1 },
  ],
  payees: [
    { id: 'payee-grocer', name: 'Grocer' },
    { id: 'payee-xfer-checking', name: 'Transfer: Checking', transfer_acct: 'acct-checking' },
    { id: 'payee-xfer-card', name: 'Transfer: Card', transfer_acct: 'acct-card' },
  ],
  budgets: [
    { month: '2026-09', category: 'cat-groceries', amount: 40000 },
    { month: '2026-09', category: 'cat-dining', amount: 10000 },
    { month: '2026-09', category: 'cat-misc', amount: 0, goal: 7000, long_goal: null },
  ],
  // Stored editor templates (categories.goal_def with template_settings.source "ui"), as Actual's
  // automation editor writes them. The world has no income, so To Budget is negative and the
  // priority-1 templates are clamped: their stored goal is the full demand and their budget what fit.
  // Dining has only a long-term goal, so an Apply writes its goal and keeps its amount.
  templates: {
    'cat-groceries': [
      { type: 'periodic', amount: 500, period: { period: 'month', amount: 1 }, starting: '2026-09-01', directive: 'template', priority: 1 },
    ],
    'cat-dining': [
      { type: 'goal', amount: 300, directive: 'goal', priority: null },
    ],
    'cat-bills': [
      { type: 'periodic', amount: 200, period: { period: 'month', amount: 1 }, starting: '2026-09-01', directive: 'template', priority: 1 },
    ],
  },
  // TransactionEntity fields, as upstream's db.insertTransaction takes them.
  transactions: [
    { id: 't-simple', account: 'acct-checking', date: '2026-09-05', amount: -2500, payee: 'payee-grocer', category: 'cat-groceries' },
    { id: 't-uncat', account: 'acct-checking', date: '2026-09-06', amount: -1200, category: null },
    { id: 't-split', account: 'acct-checking', date: '2026-09-07', amount: -3000, category: null, is_parent: true },
    { id: 't-split-1', account: 'acct-checking', date: '2026-09-07', amount: -2000, category: 'cat-groceries', is_child: true, parent_id: 't-split' },
    { id: 't-split-2', account: 'acct-checking', date: '2026-09-07', amount: -1000, category: 'cat-dining', is_child: true, parent_id: 't-split' },
    // A checking-to-card transfer, linked both ways, each leg on its destination's transfer payee.
    { id: 't-xfer', account: 'acct-checking', date: '2026-09-08', amount: -5000, payee: 'payee-xfer-card', category: null, transfer_id: 't-xfer-card' },
    { id: 't-xfer-card', account: 'acct-card', date: '2026-09-08', amount: 5000, payee: 'payee-xfer-checking', category: null, transfer_id: 't-xfer' },
    { id: 't-mixed', account: 'acct-checking', date: '2026-09-09', amount: -3000, category: null, is_parent: true },
    { id: 't-mixed-1', account: 'acct-checking', date: '2026-09-09', amount: -2000, category: 'cat-groceries', is_child: true, parent_id: 't-mixed' },
    { id: 't-mixed-2', account: 'acct-checking', date: '2026-09-09', amount: -1000, payee: 'payee-xfer-card', category: null, is_child: true, parent_id: 't-mixed', transfer_id: 't-mixed-card' },
    { id: 't-mixed-card', account: 'acct-card', date: '2026-09-09', amount: 1000, payee: 'payee-xfer-checking', category: null, transfer_id: 't-mixed-2' },
  ],
};

// Reconciling: each case is the sequence of things a person does, with the clock moving between them,
// then one undo() per undoable call (`undoSteps`). `prior` is the reconciliation the account already
// had: its stored date and the rows that one locked. Every seeded Checking row is cleared.
const PRIOR_DATE = '1786000000000';
const CHECKING_ROWS = ['t-simple', 't-uncat', 't-split', 't-split-1', 't-split-2', 't-xfer', 't-mixed', 't-mixed-1', 't-mixed-2'];
const at = minute => `${TODAY}T12:${String(minute).padStart(2, '0')}:00.000Z`;
const adjust = (minute, targetBalance, accountID = 'acct-checking') => ({ op: 'adjust', at: at(minute), accountID, targetBalance });
const finish = (minute, targetBalance, accountID = 'acct-checking') => ({ op: 'finish', at: at(minute), accountID, targetBalance });
const unlock = (minute, transactionID) => ({ op: 'unlock', at: at(minute), accountID: 'acct-checking', transactionID });
const edit = (minute, transactionID, amount) => ({ op: 'edit', at: at(minute), transactionID, amount });
const reconcile = (id, prior, steps) => ({ id, kind: 'reconcile', input: { prior, steps } });
const never = [];
const before = locked => [{ accountID: 'acct-checking', lastReconciled: PRIOR_DATE, locked }];
const RECONCILE_CASES = [
  // The cleared balance is -147.00.
  reconcile('reconcile-adjustment-first-time', never, [adjust(1, -14000), finish(2, -14000)]),
  reconcile('reconcile-adjustment-after-earlier', before(['t-simple', 't-split', 't-split-1', 't-split-2']),
    [adjust(1, -14000), finish(2, -14000)]),
  reconcile('reconcile-nothing-to-lock', before(CHECKING_ROWS), [finish(1, -14700)]),
  // Done while a difference is left: Actual locks nothing and still stamps the date.
  reconcile('reconcile-exit-with-difference', before(['t-simple']), [finish(1, -14000)]),
  reconcile('reconcile-twice', never, [adjust(1, -14000), finish(2, -14000), adjust(3, -13500), finish(4, -13500)]),
  reconcile('reconcile-both-transfer-accounts', never, [finish(1, -14700), finish(2, 6000, 'acct-card')]),
  reconcile('reconcile-unlock-simple', before(CHECKING_ROWS), [unlock(1, 't-simple')]),
  reconcile('reconcile-unlock-split', before(CHECKING_ROWS), [unlock(1, 't-split')]),
  // An edit confirmed on a locked row, then a second reconciliation with and without unlocking it.
  reconcile('reconcile-edit-locked-then-again', before(CHECKING_ROWS), [edit(1, 't-simple', -2600), finish(2, -14800)]),
  reconcile('reconcile-edit-unlock-then-again', before(CHECKING_ROWS),
    [edit(1, 't-simple', -2600), unlock(2, 't-simple'), finish(3, -14800)]),
];

export const CASES = [
  { id: 'assign-groceries', kind: 'assign', input: { month: BUDGET_MONTH, categoryID: 'cat-groceries', amount: 55000 } },
  { id: 'move-dining-to-groceries', kind: 'move', input: { month: BUDGET_MONTH, fromID: 'cat-dining', toID: 'cat-groceries', amount: 4000 } },
  { id: 'create-simple', kind: 'create', input: { accountID: 'acct-checking', categoryID: 'cat-dining', amount: -900, date: '2026-09-10' } },
  { id: 'edit-amount-payee', kind: 'edit', input: { transactionID: 't-simple', amount: -2600, newPayeeName: 'Corner Shop' } },
  // An account picked as the payee of a plain row: the edit adds the other leg and its undo deletes it. The
  // row keeps its category only when the account is off budget.
  {
    id: 'edit-to-transfer',
    kind: 'edit-to-transfer',
    input: { prior: [], transactionID: 't-simple', payeeID: 'payee-xfer-card' },
  },
  {
    id: 'edit-to-transfer-off-budget',
    kind: 'edit-to-transfer',
    input: { prior: [], offBudget: ['acct-card'], transactionID: 't-simple', payeeID: 'payee-xfer-card' },
  },
  {
    id: 'edit-to-transfer-merged-category',
    kind: 'edit-to-transfer',
    input: {
      references: { categories: [{ id: 'cat-old', mergedInto: 'cat-dining' }] },
      prior: [{ id: 't-simple', payee: 'payee-grocer', category: 'cat-old' }],
      transactionID: 't-simple',
      payeeID: 'payee-xfer-card',
    },
  },
  {
    id: 'edit-to-transfer-uncategorized',
    kind: 'edit-to-transfer',
    input: { prior: [], transactionID: 't-uncat', payeeID: 'payee-xfer-card' },
  },
  { id: 'delete-simple', kind: 'delete', input: { transactionID: 't-simple' } },
  { id: 'delete-split', kind: 'delete', input: { transactionID: 't-split' } },
  { id: 'delete-split-with-transfer', kind: 'delete', input: { transactionID: 't-mixed' } },
  { id: 'delete-transfer', kind: 'delete', input: { transactionID: 't-xfer' } },
  { id: 'categorize-uncat', kind: 'categorize', input: { transactionID: 't-uncat', categoryID: 'cat-dining' } },
  { id: 'batch-delete', kind: 'batch-delete', input: { ids: ['t-simple', 't-uncat'] } },
  { id: 'batch-categorize', kind: 'batch-categorize', input: { ids: ['t-simple', 't-uncat'], categoryID: 'cat-bills' } },
  // A split line and the card's deposit, unlinked and categorized before the action (`prior`).
  {
    id: 'make-transfer-split-line',
    kind: 'make-transfer',
    input: {
      prior: [
        { id: 't-mixed-2', payee: 'payee-grocer', category: 'cat-dining' },
        { id: 't-mixed-card', payee: null, category: 'cat-misc' },
      ],
      ids: ['t-mixed-2', 't-mixed-card'],
    },
  },
  // Rows that still point at something already gone when they are linked (`references`). A merged category
  // stays, as its target, only on an on-budget row linked to an off-budget account (`offBudget`).
  {
    id: 'make-transfer-deleted-category',
    kind: 'make-transfer',
    input: {
      references: { categories: [{ id: 'cat-gone' }] },
      prior: [
        { id: 't-xfer', payee: 'payee-grocer', category: 'cat-gone' },
        { id: 't-xfer-card', payee: null, category: null },
      ],
      ids: ['t-xfer', 't-xfer-card'],
    },
  },
  {
    id: 'make-transfer-merged-category',
    kind: 'make-transfer',
    input: {
      references: { categories: [{ id: 'cat-old', mergedInto: 'cat-dining' }] },
      offBudget: ['acct-card'],
      prior: [
        { id: 't-xfer', payee: 'payee-grocer', category: 'cat-old' },
        { id: 't-xfer-card', payee: null, category: null },
      ],
      ids: ['t-xfer', 't-xfer-card'],
    },
  },
  {
    id: 'make-transfer-deleted-schedule',
    kind: 'make-transfer',
    input: {
      references: { schedules: [{ id: 'sched-gone' }] },
      prior: [
        { id: 't-xfer', payee: 'payee-grocer', category: 'cat-dining', schedule: 'sched-gone' },
        { id: 't-xfer-card', payee: null, category: null },
      ],
      ids: ['t-xfer', 't-xfer-card'],
    },
  },
  // No category in two spellings: '' as a batch uncategorize stores it (`uncategorize`, a real call before
  // the action), and a live category that has no mapping row. Only the off-budget pair would keep one.
  {
    id: 'make-transfer-uncategorized',
    kind: 'make-transfer',
    input: {
      offBudget: ['acct-card'],
      prior: [
        { id: 't-xfer', payee: 'payee-grocer', category: 'cat-dining' },
        { id: 't-xfer-card', payee: null, category: null },
      ],
      uncategorize: ['t-xfer'],
      ids: ['t-xfer', 't-xfer-card'],
    },
  },
  {
    id: 'make-transfer-unmapped-category',
    kind: 'make-transfer',
    input: {
      references: { categories: [{ id: 'cat-unmapped', isUnmapped: true }] },
      offBudget: ['acct-card'],
      prior: [
        { id: 't-xfer', payee: 'payee-grocer', category: 'cat-unmapped' },
        { id: 't-xfer-card', payee: null, category: null },
      ],
      ids: ['t-xfer', 't-xfer-card'],
    },
  },
  // Flags stored as text, on the two rows and on the split's other rows (`flags`).
  {
    id: 'make-transfer-text-flags',
    kind: 'make-transfer',
    input: {
      prior: [
        { id: 't-mixed-2', payee: 'payee-grocer', category: 'cat-dining' },
        { id: 't-mixed-card', payee: null, category: 'cat-misc' },
      ],
      flags: [
        { id: 't-mixed', cleared: 'yes', reconciled: 'no' },
        { id: 't-mixed-1', cleared: 'yes', reconciled: 'no' },
        { id: 't-mixed-2', cleared: 'yes', reconciled: 'no' },
        { id: 't-mixed-card', cleared: 'true', reconciled: 0 },
      ],
      ids: ['t-mixed-2', 't-mixed-card'],
    },
  },
  // Apply Templates then undo. 2026-09 has rows for groceries, dining and misc (misc with a goal) and
  // none for bills; 2026-10 has none at all.
  { id: 'template-overwrite-month-with-rows', kind: 'template-apply', input: { month: '2026-09', mode: 'overwrite' } },
  { id: 'template-overwrite-month-without-rows', kind: 'template-apply', input: { month: '2026-10', mode: 'overwrite' } },
  { id: 'template-fill-empty', kind: 'template-apply', input: { month: '2026-09', mode: 'fill-empty' } },
  // Applies that move no money: Dining's long-term goal keeps its amount, and Misc only has its
  // orphan goal cleared.
  { id: 'template-single-goal-only', kind: 'template-apply', input: { month: '2026-09', mode: 'single', categoryID: 'cat-dining' } },
  { id: 'template-single-orphan-only', kind: 'template-apply', input: { month: '2026-09', mode: 'single', categoryID: 'cat-misc' } },
  ...RECONCILE_CASES,
];

// The Payees fixture cases whose recorded undo this suite replays. Every other Payees case is
// listed with the reason it is not (no call sent, Actualist refuses, or Actual's undo failed).
export const PAYEE_UNDO_REPLAYED = [
  'create-plain', 'create-trimmed', 'create-padded-duplicate', 'create-account-name', 'create-normalised-padded',
  'rename-plain', 'rename-trimmed', 'rename-unchanged', 'rename-case-only',
  'merge-one', 'merge-two', 'merge-rule-referenced',
  'delete-unused', 'delete-two-unused', 'delete-with-transactions', 'delete-rule-condition',
  'delete-rule-action', 'delete-deleted-txn-only', 'delete-mixed',
  'favorite-one', 'unfavorite-one', 'favorite-selection-mixed',
  'learn-off-one', 'learn-on-one', 'learn-selection-mixed',
  'learn-global-on',
];
export const PAYEE_UNDO_OMITTED = [
  { id: 'read-seed', reason: 'a read: nothing to undo' },
  { id: 'create-case-duplicate', reason: "Actual's UI sends no call (the create gate picks the existing payee): nothing to undo" },
  { id: 'create-diacritic-duplicate', reason: "Actual's UI sends no call (the create gate picks the existing payee): nothing to undo" },
  { id: 'create-normalised-duplicate', reason: "Actual's UI sends no call (the create gate picks the existing payee): nothing to undo" },
  { id: 'rename-empty', reason: "Actual's UI sends no call for an empty name: nothing to undo" },
  { id: 'rename-to-existing', reason: 'Actualist refuses the rename (OP-97), so it has no change to undo' },
  { id: 'learn-global-off', reason: "Actual's undo() fails with SyncError: invalid-schema, so there is no recorded undo to compare" },
];
