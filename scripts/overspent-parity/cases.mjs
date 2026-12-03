// The overspent categories plan: pure input, no expectations from Actual. The budget runner seeds
// each case's world through upstream's own db functions, builds the budget sheets with loot-core,
// and records what Actual's server hands the budget screen (the `get-categories` payload and the
// `leftover` and `carryover` cell of every category and month). The hook runner then runs Actual's
// own `useOverspentCategories` on those values. README.md has the sources.
export const TIME_ZONE = 'UTC';
export const TODAY = '2026-11-15';
export const CURRENT_MONTH = '2026-11';
// The months the budget runner creates sheets for. A step may ask for a month outside this range.
export const SHEET_MONTHS = ['2026-09', '2026-10', '2026-11', '2026-12'];

const MONTH = '2026-11';

// The default expense group and income group of a case. A case replaces `groups` or `categories`
// whole when it needs a different shape.
const GROUPS = [
  { id: 'grp-bills', name: 'Bills' },
  { id: 'grp-fun', name: 'Fun' },
  { id: 'grp-income', name: 'Income', isIncome: true },
];

// A category row. `hidden` and `tombstone` are the flags upstream stores on the category itself.
const category = (id, group, flags = {}) => ({ id, group, ...flags });

// A budget row: [month, category, budgeted amount, carryover flag].
const budget = (month, categoryID, amount, carryover = 0) => [month, categoryID, amount, carryover];
// An expense transaction: [date, category, signed amount].
const spend = (date, categoryID, amount) => [date, categoryID, amount];

const make = (id, description, fields) => ({
  id,
  description,
  budgetType: 'envelope',
  groups: GROUPS,
  categories: [category('cat-rent', 'grp-bills'), category('cat-fun', 'grp-fun')],
  budgets: [],
  transactions: [],
  steps: [MONTH],
  ...fields,
});

// Both budget types over one world: every world below runs once per type unless it is type-specific.
const BOTH = ['envelope', 'tracking'];
const perType = (id, description, fields) =>
  BOTH.map(budgetType => make(`${id}-${budgetType}`, description, { budgetType, ...fields }));

export const CASES = [
  // Balance sign.
  ...perType('balance-negative', 'Spending above the budgeted amount is overspent.', {
    reaches: [[0, 'cat-rent', 'negative']],
    budgets: [budget(MONTH, 'cat-rent', 10000)],
    transactions: [spend('2026-11-05', 'cat-rent', -15000)],
  }),
  ...perType('balance-zero', 'A category spent down to exactly zero is not overspent.', {
    reaches: [[0, 'cat-rent', 'zero']],
    budgets: [budget(MONTH, 'cat-rent', 10000)],
    transactions: [spend('2026-11-05', 'cat-rent', -10000)],
  }),
  ...perType('balance-positive', 'A category with money left is not overspent.', {
    reaches: [[0, 'cat-rent', 'positive']],
    budgets: [budget(MONTH, 'cat-rent', 10000)],
    transactions: [spend('2026-11-05', 'cat-rent', -4000)],
  }),
  ...perType('balance-one-cent-over', 'One minor unit below zero is overspent.', {
    reaches: [[0, 'cat-rent', 'negative']],
    budgets: [budget(MONTH, 'cat-rent', 10000)],
    transactions: [spend('2026-11-05', 'cat-rent', -10001)],
  }),
  ...perType('balance-one-cent-left', 'One minor unit above zero is not overspent.', {
    reaches: [[0, 'cat-rent', 'positive']],
    budgets: [budget(MONTH, 'cat-rent', 10000)],
    transactions: [spend('2026-11-05', 'cat-rent', -9999)],
  }),
  ...perType('balance-large', 'A balance far from zero keeps its full amount.', {
    reaches: [[0, 'cat-rent', 'negative']],
    budgets: [budget(MONTH, 'cat-rent', 100000)],
    transactions: [spend('2026-11-05', 'cat-rent', -123456789)],
  }),
  ...perType('no-activity', 'A category with no budget row and no spending has nothing to report.', {}),
  ...perType('negative-budgeted-amount', 'A negative budgeted amount with no spending is an overspent balance.', {
    reaches: [[0, 'cat-rent', 'negative']],
    budgets: [budget(MONTH, 'cat-rent', -2500)],
  }),
  // Carryover (rollover).
  ...perType('carryover-on-negative', 'An overspent category whose carryover flag is on is not listed.', {
    reaches: [[0, 'cat-rent', 'negative'], [0, 'cat-rent', 'carryover']],
    budgets: [budget(MONTH, 'cat-rent', 10000, 1)],
    transactions: [spend('2026-11-05', 'cat-rent', -15000)],
  }),
  ...perType('carryover-off-negative', 'An overspent category with a stored carryover flag of 0 is listed.', {
    reaches: [[0, 'cat-rent', 'negative'], [0, 'cat-rent', 'no-carryover']],
    budgets: [budget(MONTH, 'cat-rent', 10000, 0)],
    transactions: [spend('2026-11-05', 'cat-rent', -15000)],
  }),
  ...perType('carryover-on-positive', 'The carryover flag on a category with money left changes nothing.', {
    reaches: [[0, 'cat-rent', 'positive'], [0, 'cat-rent', 'carryover']],
    budgets: [budget(MONTH, 'cat-rent', 10000, 1)],
    transactions: [spend('2026-11-05', 'cat-rent', -4000)],
  }),
  ...perType('carryover-on-zero', 'The carryover flag on a category at exactly zero changes nothing.', {
    reaches: [[0, 'cat-rent', 'zero'], [0, 'cat-rent', 'carryover']],
    budgets: [budget(MONTH, 'cat-rent', 10000, 1)],
    transactions: [spend('2026-11-05', 'cat-rent', -10000)],
  }),
  ...perType('carryover-mixed', 'Two overspent categories, one with carryover on: only the other is listed.', {
    reaches: [[0, 'cat-rent', 'negative'], [0, 'cat-rent', 'carryover'], [0, 'cat-fun', 'negative'], [0, 'cat-fun', 'no-carryover']],
    budgets: [budget(MONTH, 'cat-rent', 10000, 1), budget(MONTH, 'cat-fun', 5000, 0)],
    transactions: [spend('2026-11-05', 'cat-rent', -15000), spend('2026-11-06', 'cat-fun', -9000)],
  }),
  ...perType('carryover-previous-month-only', 'Carryover on last month does not exempt this month\'s overspending, which the carried balance only deepens.', {
    reaches: [[0, 'cat-rent', 'negative'], [0, 'cat-rent', 'no-carryover']],
    budgets: [budget('2026-10', 'cat-rent', 10000, 1), budget(MONTH, 'cat-rent', 1000, 0)],
    transactions: [spend('2026-10-05', 'cat-rent', -15000)],
  }),
  ...perType('carryover-this-month-only', 'Carryover on this month exempts it even when last month\'s leftover was the cause.', {
    reaches: [[0, 'cat-rent', 'negative'], [0, 'cat-rent', 'carryover']],
    budgets: [budget('2026-10', 'cat-rent', 10000, 1), budget(MONTH, 'cat-rent', 1000, 1)],
    transactions: [spend('2026-10-05', 'cat-rent', -15000)],
  }),
  // Hidden categories and groups.
  ...perType('hidden-category', 'An overspent hidden category: listed in an envelope budget, dropped in a tracking budget.', {
    reaches: [[0, 'cat-rent', 'negative']],
    categories: [category('cat-rent', 'grp-bills', { hidden: true }), category('cat-fun', 'grp-fun')],
    budgets: [budget(MONTH, 'cat-rent', 10000)],
    transactions: [spend('2026-11-05', 'cat-rent', -15000)],
  }),
  ...perType('hidden-group', 'An overspent category in a hidden group: listed in an envelope budget, dropped in a tracking budget.', {
    reaches: [[0, 'cat-rent', 'negative']],
    groups: [{ id: 'grp-bills', name: 'Bills', hidden: true }, GROUPS[1], GROUPS[2]],
    budgets: [budget(MONTH, 'cat-rent', 10000)],
    transactions: [spend('2026-11-05', 'cat-rent', -15000)],
  }),
  ...perType('hidden-category-in-hidden-group', 'Both flags on: the same as either alone.', {
    reaches: [[0, 'cat-rent', 'negative']],
    groups: [{ id: 'grp-bills', name: 'Bills', hidden: true }, GROUPS[1], GROUPS[2]],
    categories: [category('cat-rent', 'grp-bills', { hidden: true }), category('cat-fun', 'grp-fun')],
    budgets: [budget(MONTH, 'cat-rent', 10000)],
    transactions: [spend('2026-11-05', 'cat-rent', -15000)],
  }),
  ...perType('hidden-and-visible-mix', 'A hidden and a visible overspent category and a hidden one with money left.', {
    reaches: [[0, 'cat-rent', 'negative'], [0, 'cat-fun', 'negative'], [0, 'cat-gifts', 'positive']],
    categories: [
      category('cat-rent', 'grp-bills', { hidden: true }),
      category('cat-fun', 'grp-fun'),
      category('cat-gifts', 'grp-fun', { hidden: true }),
    ],
    budgets: [budget(MONTH, 'cat-rent', 10000), budget(MONTH, 'cat-fun', 10000), budget(MONTH, 'cat-gifts', 10000)],
    transactions: [
      spend('2026-11-05', 'cat-rent', -15000),
      spend('2026-11-06', 'cat-fun', -12000),
      spend('2026-11-07', 'cat-gifts', -2000),
    ],
  }),
  ...perType('hidden-with-carryover', 'A hidden overspent category with carryover on: dropped for the carryover in an envelope budget.', {
    reaches: [[0, 'cat-rent', 'negative'], [0, 'cat-rent', 'carryover']],
    categories: [category('cat-rent', 'grp-bills', { hidden: true }), category('cat-fun', 'grp-fun')],
    budgets: [budget(MONTH, 'cat-rent', 10000, 1)],
    transactions: [spend('2026-11-05', 'cat-rent', -15000)],
  }),
  // Income categories.
  ...perType('income-spending', 'Money moved out of an income category (a refund-like negative sum).', {
    categories: [category('cat-rent', 'grp-bills'), category('cat-fun', 'grp-fun'), category('cat-pay', 'grp-income')],
    budgets: [budget(MONTH, 'cat-pay', 5000)],
    transactions: [spend('2026-11-05', 'cat-pay', -8000), spend('2026-11-06', 'cat-rent', -3000)],
  }),
  ...perType('income-hidden-group', 'A hidden income group beside an overspent expense category.', {
    groups: [GROUPS[0], GROUPS[1], { id: 'grp-income', name: 'Income', isIncome: true, hidden: true }],
    categories: [category('cat-rent', 'grp-bills'), category('cat-fun', 'grp-fun'), category('cat-pay', 'grp-income')],
    budgets: [budget(MONTH, 'cat-rent', 1000)],
    transactions: [spend('2026-11-05', 'cat-pay', -8000), spend('2026-11-06', 'cat-rent', -3000)],
  }),
  ...perType('income-negative-budgeted', 'An income category whose balance is below zero (a negative budgeted amount).', {
    categories: [category('cat-rent', 'grp-bills'), category('cat-fun', 'grp-fun'), category('cat-pay', 'grp-income')],
    budgets: [budget(MONTH, 'cat-pay', -9000), budget(MONTH, 'cat-rent', 1000)],
    transactions: [spend('2026-11-06', 'cat-rent', -3000)],
  }),
  ...perType('income-received-under-budget', 'Income received below what was budgeted for an income category.', {
    categories: [category('cat-rent', 'grp-bills'), category('cat-fun', 'grp-fun'), category('cat-pay', 'grp-income')],
    budgets: [budget(MONTH, 'cat-pay', 20000)],
    transactions: [spend('2026-11-05', 'cat-pay', 3000), spend('2026-11-06', 'cat-rent', -1000)],
  }),
  // Several categories.
  ...perType('several-with-total', 'Three overspent categories across groups, one with money left, and their total.', {
    reaches: [[0, 'cat-rent', 'negative'], [0, 'cat-power', 'negative'], [0, 'cat-fun', 'negative'], [0, 'cat-gifts', 'positive']],
    categories: [
      category('cat-rent', 'grp-bills'),
      category('cat-power', 'grp-bills'),
      category('cat-fun', 'grp-fun'),
      category('cat-gifts', 'grp-fun'),
    ],
    budgets: [
      budget(MONTH, 'cat-rent', 10000),
      budget(MONTH, 'cat-power', 5000),
      budget(MONTH, 'cat-fun', 2000),
      budget(MONTH, 'cat-gifts', 4000),
    ],
    transactions: [
      spend('2026-11-05', 'cat-rent', -15000),
      spend('2026-11-06', 'cat-power', -5001),
      spend('2026-11-07', 'cat-fun', -2500),
      spend('2026-11-08', 'cat-gifts', -1000),
    ],
  }),
  ...perType('several-all-fine', 'Several categories, none overspent.', {
    categories: [category('cat-rent', 'grp-bills'), category('cat-fun', 'grp-fun'), category('cat-gifts', 'grp-fun')],
    budgets: [budget(MONTH, 'cat-rent', 10000), budget(MONTH, 'cat-fun', 2000)],
    transactions: [spend('2026-11-05', 'cat-rent', -10000), spend('2026-11-06', 'cat-fun', -500)],
  }),
  ...perType('empty-budget', 'A budget with no categories at all.', {
    categories: [],
    groups: [GROUPS[0], GROUPS[2]],
  }),
  // Deleted categories and groups.
  ...perType('deleted-category', 'A deleted category still holding an overspent budget row and spending.', {
    reaches: [[0, 'cat-rent', 'no-cell'], [0, 'cat-fun', 'negative']],
    categories: [category('cat-rent', 'grp-bills', { tombstone: true }), category('cat-fun', 'grp-fun')],
    budgets: [budget(MONTH, 'cat-rent', 10000), budget(MONTH, 'cat-fun', 10000)],
    transactions: [spend('2026-11-05', 'cat-rent', -15000), spend('2026-11-06', 'cat-fun', -12000)],
  }),
  ...perType('deleted-group', 'A deleted group whose category still has an overspent budget row.', {
    groups: [{ id: 'grp-bills', name: 'Bills', tombstone: true }, GROUPS[1], GROUPS[2]],
    budgets: [budget(MONTH, 'cat-rent', 10000), budget(MONTH, 'cat-fun', 10000)],
    transactions: [spend('2026-11-05', 'cat-rent', -15000), spend('2026-11-06', 'cat-fun', -12000)],
  }),
  // Months.
  ...perType('month-changes', 'The hook asked for one month after another: each month reports its own overspending.', {
    reaches: [[1, 'cat-fun', 'negative'], [1, 'cat-fun', 'carryover'], [2, 'cat-fun', 'negative'], [2, 'cat-fun', 'no-carryover'], [0, 'cat-rent', 'positive']],
    budgets: [
      budget('2026-10', 'cat-rent', 10000),
      budget(MONTH, 'cat-rent', 10000),
      budget('2026-12', 'cat-rent', 10000),
      budget(MONTH, 'cat-fun', 3000, 1),
    ],
    transactions: [
      spend('2026-10-05', 'cat-rent', -4000),
      spend('2026-11-05', 'cat-rent', -15000),
      spend('2026-11-06', 'cat-fun', -9000),
      spend('2026-12-05', 'cat-rent', -3000),
    ],
    steps: ['2026-10', '2026-11', '2026-12', '2026-11', '2026-10'],
  }),
  ...perType('overspending-not-carried', 'An overspent month followed by a funded one: only the first lists it unless carryover was on.', {
    reaches: [[0, 'cat-rent', 'negative'], [1, 'cat-rent', 'positive'], [0, 'cat-fun', 'negative'], [0, 'cat-fun', 'carryover'], [1, 'cat-fun', 'negative']],
    budgets: [budget(MONTH, 'cat-rent', 10000), budget('2026-12', 'cat-rent', 10000), budget(MONTH, 'cat-fun', 3000, 1), budget('2026-12', 'cat-fun', 3000)],
    transactions: [spend('2026-11-05', 'cat-rent', -15000), spend('2026-11-06', 'cat-fun', -9000)],
    steps: [MONTH, '2026-12'],
  }),
  ...perType('carry-in-still-negative', 'Carryover carried an overspent balance in; this month adds too little to clear it.', {
    reaches: [[0, 'cat-rent', 'negative'], [0, 'cat-rent', 'carryover'], [1, 'cat-rent', 'negative'], [1, 'cat-rent', 'no-carryover'], [2, 'cat-rent', 'positive']],
    budgets: [budget('2026-10', 'cat-rent', 10000, 1), budget(MONTH, 'cat-rent', 2000, 0), budget('2026-12', 'cat-rent', 20000, 0)],
    transactions: [spend('2026-10-05', 'cat-rent', -15000)],
    steps: ['2026-10', MONTH, '2026-12'],
  }),
  ...perType('month-without-sheet', 'A month outside the budget\'s sheets, and one inside it with no rows.', {
    reaches: [[0, 'cat-rent', 'no-cell'], [1, 'cat-rent', 'zero'], [2, 'cat-rent', 'negative']],
    budgets: [budget(MONTH, 'cat-rent', 10000)],
    transactions: [spend('2026-11-05', 'cat-rent', -15000)],
    steps: ['2027-06', '2026-09', MONTH, '2027-06'],
  }),
  // The hook's output follows the order of the categories list, which follows the groups.
  ...perType('group-order', 'Overspent categories in two groups: the list follows the groups, then the categories.', {
    reaches: [[0, 'cat-fun', 'negative'], [0, 'cat-rent', 'negative'], [0, 'cat-power', 'negative'], [0, 'cat-gifts', 'negative']],
    categories: [
      category('cat-fun', 'grp-fun'),
      category('cat-rent', 'grp-bills'),
      category('cat-power', 'grp-bills'),
      category('cat-gifts', 'grp-fun'),
    ],
    budgets: [],
    transactions: [
      spend('2026-11-05', 'cat-fun', -100),
      spend('2026-11-06', 'cat-rent', -200),
      spend('2026-11-07', 'cat-power', -300),
      spend('2026-11-08', 'cat-gifts', -400),
    ],
  }),
];
