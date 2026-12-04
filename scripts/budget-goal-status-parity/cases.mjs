// The budget goal status plan: pure input, no expectations from Actual. The tone runner calls
// Actual's own balance-cell coloring for every tone case; the sequence runner applies editor
// templates and edits budgets through Actual's handlers and records the cells a budget row shows.
// Each sequence state is then colored by the tone runner as well. README.md has the sources.
export const TIME_ZONE = 'UTC';
export const TODAY = '2026-11-15';
export const CURRENT_MONTH = '2026-11';
// The months the sequence runner's spreadsheet creates and records.
export const SHEET_MONTHS = ['2026-10', '2026-11', '2026-12'];

// The state names a tone resolves to. Actual's theme tokens, in makeBalanceAmountStyle order.
export const STATES = {
  budgetNumberNegative: 'negative',
  budgetNumberZero: 'zero',
  budgetNumberPositive: 'noGoalPositive',
  templateNumberFunded: 'funded',
  templateNumberUnderFunded: 'underfunded',
};

// Value tuples in integer minor units, as the sheet holds them: the displayed balance (leftover,
// or the amount received for income), the month's budgeted amount, the stored goal and long_goal.
// null is an empty cell.
const VALUES = [
  ['negative-no-goal', -500, 1000, null, null],
  ['zero-no-goal', 0, 0, null, null],
  ['positive-no-goal', 2500, 3000, null, null],
  ['negative-with-goal', -500, 1000, 1000, null],
  ['template-met', 2000, 5000, 5000, null],
  ['template-short-positive', 2000, 3000, 5000, null],
  ['template-over', 2000, 6000, 5000, null],
  ['zero-balance-met', 0, 5000, 5000, null],
  ['zero-balance-short', 0, 3000, 5000, null],
  ['goal-zero', 0, 0, 0, null],
  ['goal-negative', 1500, -500, -500, null],
  ['carry-in-covers-but-budget-short', 9000, 1000, 5000, null],
  ['long-goal-short', 30000, 10000, 150000, 1],
  ['long-goal-met', 150000, 0, 150000, 1],
  ['long-goal-over', 160000, 0, 150000, 1],
  ['long-goal-overspent', -100, 0, 150000, 1],
  ['long-goal-zero-is-template', 500, 4000, 4000, 0],
  ['long-goal-zero-short', 500, 3000, 4000, 0],
  ['sub-unit-short', 5000, 9960, 10000, null],
  ['half-unit-budget', 5000, 250, 300, null],
  ['minus-forty-cents', -40, 0, null, null],
  ['minus-half-unit', -50, 0, null, null],
  ['plus-forty-cents', 40, 0, null, null],
  ['minus-half-unit-with-goal', -50, 1000, 1000, null],
  ['hundreds-of-minor-units', 5000, 140, 149, null],
  ['thousands-equal-after-rounding', 100000, 99960, 100000, null],
  ['large-short', 123456789, 123456789, 123456790, null],
  ['income-met', 40000, 40000, 40000, null],
  ['income-nothing-received', 0, 40000, 40000, null],
  ['income-long-goal-short', 20000, 0, 50000, 1],
];

const SETTINGS = [
  { name: 'flag-on', flag: true, hideFraction: false, numberFormat: 'comma-dot' },
  { name: 'flag-on-hide-fraction', flag: true, hideFraction: true, numberFormat: 'comma-dot' },
  { name: 'flag-off', flag: false, hideFraction: false, numberFormat: 'comma-dot' },
  { name: 'flag-off-hide-fraction', flag: false, hideFraction: true, numberFormat: 'comma-dot' },
  { name: 'dot-comma-hide-fraction', flag: true, hideFraction: true, numberFormat: 'dot-comma' },
  { name: 'flag-on-yen', flag: true, hideFraction: false, numberFormat: 'comma-dot', currency: 'JPY' },
];

// Every value tuple under every setting, for an envelope expense row, plus each tuple once on a
// tracking expense row and the income tuples on income rows (whose cell is the amount received).
export const TONE_CASES = [
  ...VALUES.flatMap(([name, balance, budgeted, goal, longGoal]) =>
    SETTINGS.map(setting => ({
      id: `tone-${name}-${setting.name}`,
      budgetType: 'envelope',
      isIncome: name.startsWith('income-'),
      flag: setting.flag,
      hideFraction: setting.hideFraction,
      numberFormat: setting.numberFormat,
      ...(setting.currency ? { currency: setting.currency } : {}),
      balance,
      budgeted,
      goal,
      longGoal,
    })),
  ),
  ...VALUES.map(([name, balance, budgeted, goal, longGoal]) => ({
    id: `tone-${name}-tracking`,
    budgetType: 'tracking',
    isIncome: name.startsWith('income-'),
    flag: true,
    hideFraction: false,
    numberFormat: 'comma-dot',
    balance,
    budgeted,
    goal,
    longGoal,
  })),
];

// Stored editor templates, as Actual's automation editor and Actualist's template editor write
// them (categories.goal_def with template_settings.source "ui"). Amounts are display units.
const refill = (priority = 1) => ({ type: 'refill', directive: 'template', priority });
const cap = amount => ({ type: 'limit', amount, hold: false, period: 'monthly', directive: 'template', priority: null });
const fixed = (amount, priority = 1) => ({
  type: 'periodic', amount, period: { period: 'month', amount: 1 }, starting: '2026-10-01',
  directive: 'template', priority,
});
const remainder = () => ({ type: 'remainder', weight: 1, directive: 'template', priority: null });
const goal = amount => ({ type: 'goal', amount, directive: 'goal', priority: null });
const saveBy = (amount, month, priority = 1) => ({ type: 'by', amount, month, annual: false, directive: 'template', priority });

const overwrite = month => ({ op: 'overwrite', month });
const fillEmpty = month => ({ op: 'fill-empty', month });
const assign = (month, category, amount) => ({ op: 'budget', month, category, amount });

// Each case is its own world: expense categories (with templates), income transactions per month
// (envelope) or income budgets (tracking), earlier budgets, then steps. The world's To Budget is
// set by the income so each case reaches the funding it describes; `expect` names the states the
// author intends, and the generator refuses to write a fixture that misses one.
export const SEQUENCE_CASES = [
  {
    id: 'refill-short',
    description: 'A refill to 200 with 150 carried in, and only 20 left to budget: goal 50, budgeted 20.',
    categories: { 'cat-a': [refill(), cap(200)] },
    budgets: [['2026-10', 'cat-a', 15000]],
    income: [['2026-10', 15000], ['2026-11', 2000]],
    steps: [overwrite('2026-11')],
    expect: [[1, '2026-11', 'cat-a', 'underfunded']],
  },
  {
    id: 'refill-short-no-carry-in',
    description: 'A refill to 200 with nothing carried in and 120 left: goal 200, budgeted 120.',
    categories: { 'cat-a': [refill(), cap(200)] },
    income: [['2026-11', 12000]],
    steps: [overwrite('2026-11')],
    expect: [[1, '2026-11', 'cat-a', 'underfunded']],
  },
  {
    id: 'refill-priority-zero',
    description: 'A refill at priority 0 is never clamped: it is funded in full and To Budget goes negative.',
    categories: { 'cat-a': [refill(0), cap(200)] },
    income: [['2026-11', 2000]],
    steps: [overwrite('2026-11')],
    expect: [[1, '2026-11', 'cat-a', 'funded']],
  },
  {
    id: 'fixed-short-priority',
    description: 'A priority-2 fixed 100 behind a priority-1 fixed 50, with 100 left: the second gets 50.',
    categories: { 'cat-a': [fixed(50, 1)], 'cat-b': [fixed(100, 2)] },
    income: [['2026-11', 10000]],
    steps: [overwrite('2026-11')],
    expect: [[1, '2026-11', 'cat-a', 'funded'], [1, '2026-11', 'cat-b', 'underfunded']],
  },
  {
    id: 'fixed-with-cap-short',
    description: 'A fixed 100 capped at 150 with 80 carried in: goal 70 after the cap, 30 left to budget.',
    categories: { 'cat-a': [fixed(100), cap(150)] },
    budgets: [['2026-10', 'cat-a', 8000]],
    income: [['2026-10', 8000], ['2026-11', 3000]],
    steps: [overwrite('2026-11')],
    expect: [[1, '2026-11', 'cat-a', 'underfunded']],
  },
  {
    id: 'manual-edit-after-apply',
    description: 'After a short refill, the user budgets less, then exactly the goal: the stored goal stays.',
    categories: { 'cat-a': [refill(), cap(200)] },
    income: [['2026-11', 12000]],
    steps: [overwrite('2026-11'), assign('2026-11', 'cat-a', 1000), assign('2026-11', 'cat-a', 20000)],
    expect: [[1, '2026-11', 'cat-a', 'underfunded'], [2, '2026-11', 'cat-a', 'underfunded'], [3, '2026-11', 'cat-a', 'funded']],
  },
  {
    id: 'next-month-before-apply',
    description: 'Goals are per month: the month after an Apply has none until Apply runs there.',
    categories: { 'cat-a': [fixed(100)] },
    income: [['2026-11', 5000]],
    steps: [overwrite('2026-11'), assign('2026-12', 'cat-a', 4000)],
    expect: [[1, '2026-11', 'cat-a', 'underfunded'], [2, '2026-12', 'cat-a', 'noGoalPositive']],
  },
  {
    id: 'never-applied',
    description: 'Templates that were never applied store no goal.',
    categories: { 'cat-a': [fixed(100)] },
    budgets: [['2026-11', 'cat-a', 4000]],
    income: [['2026-11', 5000]],
    steps: [],
    expect: [[0, '2026-11', 'cat-a', 'noGoalPositive']],
  },
  {
    id: 'fill-empty-skips-budgeted',
    description: 'Fill Empty skips a category budgeted by hand, so it gets no goal; the empty one does.',
    categories: { 'cat-a': [fixed(100)], 'cat-b': [fixed(80)] },
    budgets: [['2026-11', 'cat-b', 3000]],
    income: [['2026-11', 30000]],
    steps: [fillEmpty('2026-11')],
    expect: [[1, '2026-11', 'cat-a', 'funded'], [1, '2026-11', 'cat-b', 'noGoalPositive']],
  },
  {
    id: 'remainder-only',
    description: 'A remainder-only category stores no goal.',
    categories: { 'cat-r': [remainder()] },
    income: [['2026-11', 5000]],
    steps: [overwrite('2026-11')],
    expect: [[1, '2026-11', 'cat-r', 'noGoalPositive']],
  },
  {
    id: 'remainder-plus-template',
    description: 'A fixed amount plus a remainder stores only the fixed part as the goal.',
    categories: { 'cat-r': [fixed(50), remainder()] },
    income: [['2026-11', 9000]],
    steps: [overwrite('2026-11')],
    expect: [[1, '2026-11', 'cat-r', 'funded']],
  },
  {
    id: 'long-goal',
    description: 'A long-term goal of 1,500 compares the balance: short at 300 carried in, met once budgeted up.',
    categories: { 'cat-g': [goal(1500)] },
    budgets: [['2026-10', 'cat-g', 30000]],
    income: [['2026-10', 30000], ['2026-11', 120000]],
    steps: [overwrite('2026-11'), assign('2026-11', 'cat-g', 120000)],
    expect: [[1, '2026-11', 'cat-g', 'underfunded'], [2, '2026-11', 'cat-g', 'funded']],
  },
  {
    id: 'long-goal-with-funded-monthly',
    description: 'A long-term goal plus a fixed 100 that is fully funded: the long-term target decides, so it is short.',
    categories: { 'cat-g': [goal(1500), fixed(100)] },
    income: [['2026-11', 50000]],
    steps: [overwrite('2026-11')],
    expect: [[1, '2026-11', 'cat-g', 'underfunded']],
  },
  {
    id: 'save-by-date-funded',
    description: 'Save 1,200 by 2027-10: this month funds its share, so it is green.',
    categories: { 'cat-s': [saveBy(1200, '2027-10')] },
    income: [['2026-11', 50000]],
    steps: [overwrite('2026-11')],
    expect: [[1, '2026-11', 'cat-s', 'funded']],
  },
  {
    id: 'save-by-date-short',
    description: 'Save 1,200 by 2027-10 with only 50 left to budget: short of this month share.',
    categories: { 'cat-s': [saveBy(1200, '2027-10')] },
    income: [['2026-11', 5000]],
    steps: [overwrite('2026-11')],
    expect: [[1, '2026-11', 'cat-s', 'underfunded']],
  },
  {
    id: 'tracking-income-template',
    description: 'A tracking budget applies its income template with an expense template.',
    budgetType: 'tracking',
    categories: { 'cat-a': [fixed(100)] },
    incomeTemplates: [fixed(400)],
    // Tracking funds templates from budgeted income (total saved), so the income row is budgeted too.
    budgets: [['2026-11', 'cat-income', 50000]],
    income: [['2026-11', 50000]],
    steps: [overwrite('2026-11')],
    expect: [[1, '2026-11', 'cat-a', 'funded'], [1, '2026-11', 'cat-income', 'funded']],
  },
];
