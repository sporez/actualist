// The case matrix of the category-learning parity domain: the rows and rules seeded before one
// client call, and the call itself. Nothing here states an expected outcome.
//
// Days are ISO days around the oracle's test clock (2017-01-01). A case marked `todayRelative`
// is replayed with every transaction day shifted by (the replay's today - 2017-01-01), because
// Actual's upper window bound and its reconciliation adjustment are dated from today.
export const ORACLE_TODAY = '2017-01-01';

function addDays(day, count) {
  const date = new Date(`${day}T00:00:00Z`);
  date.setUTCDate(date.getUTCDate() + count);
  return date.toISOString().slice(0, 10);
}

const CAFE = 'payee-cafe';
const SHOP = 'payee-shop';
const QUIET = 'payee-quiet';
const OLD = 'payee-old';
const GONE = 'payee-gone';
const TO_MAIN = 'payee-to-main';
const TO_OFF = 'payee-to-off';
const FOOD = 'category-food';
const FUN = 'category-fun';
const MISC = 'category-misc';
const MERGED = 'category-merged';
const DEAD = 'category-dead';
const MAIN = 'acct-main';

// The day of the changed row in most cases.
const DAY = '2016-12-30';

function row(id, date, category, extra = {}) {
  return { id, account: MAIN, date, amount: -1000, payee: CAFE, category, ...extra };
}

// `count` rows of one category on consecutive days before DAY, newest first.
function history(categories, extra = {}) {
  return categories.map((category, index) => row(`hist-${index + 1}`, addDays('2016-12-20', -index), category, extra));
}

function add(category, extra = {}) {
  return { kind: 'add', add: { account: MAIN, date: DAY, amount: -500, payee: CAFE, category, ...extra } };
}

function update(target, changes) {
  return { kind: 'update', target, changes };
}

function setter(id, category, extra = {}) {
  return {
    id,
    stage: null,
    conditionsOp: 'and',
    conditions: [{ op: 'is', field: 'payee', value: CAFE }],
    actions: [{ op: 'set', field: 'category', value: category }],
    ...extra,
  };
}

function oneOf(id, payees, category, extra = {}) {
  return setter(id, category, { conditions: [{ op: 'oneOf', field: 'payee', value: payees }], ...extra });
}

function learningCase(id, branch, call, seed, extra = {}) {
  return { id, branch, call, seed: { rows: [], ...seed }, ...extra };
}

// Two food rows of the cafe, then a third added: the smallest history that learns food.
const twoFood = () => history([FOOD, FOOD]);
const ruleCase = (id, branch, rules, extra = {}) =>
  learningCase(id, branch, add(FOOD), { rows: twoFood(), rules, ...extra });

// `parentPayee` is null for a split made in the client; an imported parent can keep one.
const splitFamily = (parentID, date, children, parentPayee = null) => [
  { id: parentID, account: MAIN, date, amount: children.reduce((sum, child) => sum + child.amount, 0), payee: parentPayee, is_parent: true },
  ...children.map(child => ({ account: MAIN, date, payee: CAFE, is_child: true, parent_id: parentID, ...child })),
];

// Six rows on one day; Actual's view orders a day by sort_order, newest first.
const sameDay = (id, category, sortOrder) => row(id, '2016-12-15', category, { sort_order: sortOrder });
const tieFillers = () => [
  sameDay('tie-a', FUN, 5000),
  sameDay('tie-b', MISC, 4000),
  sameDay('tie-c', FOOD, 3000),
  sameDay('tie-d', FOOD, 2000),
  sameDay('tie-e', FUN, 1000),
];

export const cases = [
  // getProbableCategory and the latest-five slice
  learningCase('add-third-match-learns', 'three of the latest rows share a category', add(FOOD), { rows: twoFood() }),
  learningCase('add-second-match-below-threshold', 'a winner below three', add(FOOD), { rows: history([FOOD]) }),
  learningCase('add-learns-winner-not-added-category', 'the winner is not the category just set', add(FUN), { rows: history([FOOD, FOOD, FOOD]) }),
  learningCase('add-no-category-reaches-three', 'two, two and one', add(MISC), { rows: history([FOOD, FOOD, FUN, FUN]) }),
  learningCase('add-three-of-latest-five', 'older rows of another category fall outside the five', add(FOOD), { rows: history([FUN, FOOD, FUN, FOOD, FUN, FUN, FUN]) }),
  learningCase('add-third-match-outside-latest-five', 'the third match is the sixth row', add(FOOD), { rows: history([FUN, FOOD, MISC, FUN, FOOD]) }),
  learningCase('update-row-outside-latest-five', 'no changed row among the latest five', update('old-row', { category: FOOD }), {
    rows: [...history([FOOD, FOOD, FOOD, FOOD, FOOD]), row('old-row', '2016-11-01', null)],
  }),
  learningCase('update-fifth-newest-row-learns', 'the changed row is the fifth', update('old-row', { category: FOOD }), {
    rows: [...history([FUN, FOOD, FOOD, FUN]), row('old-row', '2016-11-01', null)],
  }),
  learningCase('newest-row-uncategorized', 'the newest of the five has no category', add(FOOD), {
    rows: [...twoFood(), row('newest', '2016-12-31', null)],
  }),
  learningCase('older-row-uncategorized', 'an uncategorized row below the newest', add(FOOD), {
    rows: [row('middle', '2016-12-25', null), ...twoFood()],
  }),
  // The added row's category is also on the sixth row, which would tie the other if it counted.
  learningCase('newest-category-outscored', 'the newest category holds two of the latest five and another three', add(FUN), {
    rows: history([FOOD, FUN, FOOD, FOOD, FUN]),
  }),

  // the date window
  learningCase('window-includes-180-days-before', 'a row 180 days before the changed one', add(FOOD), {
    rows: [row('near', '2016-12-01', FOOD), row('edge', addDays(DAY, -180), FOOD)],
  }),
  learningCase('window-excludes-181-days-before', 'a row 181 days before the changed one', add(FOOD), {
    rows: [row('near', '2016-12-01', FOOD), row('edge', addDays(DAY, -181), FOOD)],
  }),
  learningCase('window-includes-180-days-after-today', 'a future row 180 days after today', add(FOOD), {
    rows: [row('near', '2016-12-01', FOOD), row('edge', addDays(ORACLE_TODAY, 180), FOOD)],
  }, { todayRelative: true }),
  learningCase('window-excludes-181-days-after-today', 'a future row 181 days after today', add(FOOD), {
    rows: [row('near', '2016-12-01', FOOD), row('edge', addDays(ORACLE_TODAY, 181), FOOD)],
  }, { todayRelative: true }),

  // several rows in one call
  learningCase('many-rows-two-payees-window-from-oldest', 'the oldest changed row opens the window for every payee',
    { kind: 'categorize-many', targets: ['cafe-new', 'shop-new'], category: FOOD }, {
      rows: [
        row('cafe-new', DAY, null),
        row('cafe-near', '2016-12-01', FOOD),
        row('cafe-far', '2016-04-01', FOOD),
        row('shop-new', '2016-06-01', null, { payee: SHOP }),
        row('shop-a', '2016-05-02', FOOD, { payee: SHOP }),
        row('shop-b', '2016-05-01', FOOD, { payee: SHOP }),
      ],
    }),
  learningCase('many-rows-payee-without-and-below-threshold', 'a row without a payee and a payee below three',
    { kind: 'categorize-many', targets: ['cafe-new', 'none-new', 'shop-new'], category: FOOD }, {
      rows: [
        row('cafe-new', DAY, null),
        ...twoFood(),
        row('none-new', DAY, null, { payee: null }),
        row('none-a', '2016-12-02', FOOD, { payee: null }),
        row('none-b', '2016-12-01', FOOD, { payee: null }),
        row('shop-new', DAY, null, { payee: SHOP }),
      ],
    }),

  // which calls learn
  learningCase('update-category-learns', 'a changed category', update('target', { category: FOOD }), {
    rows: [row('target', DAY, FUN), ...twoFood()],
  }),
  learningCase('categorize-single-row-learns', 'one row categorized from the uncategorized list',
    { kind: 'categorize', target: 'target', category: FOOD }, { rows: [row('target', DAY, null), ...twoFood()] }),
  learningCase('update-notes-only', 'a diff without a category', update('target', { notes: 'edited' }), {
    rows: [row('target', DAY, FOOD), ...twoFood()],
  }),
  learningCase('update-category-cleared', 'a cleared category', update('target', { category: null }), {
    rows: [row('target', DAY, FUN), ...history([FOOD, FOOD, FOOD])],
  }),
  learningCase('update-payee-only', 'a changed payee without a category', update('target', { payee: CAFE }), {
    rows: [row('target', DAY, FOOD, { payee: SHOP }), ...twoFood()],
  }),
  learningCase('update-payee-and-category-learns-new-payee', 'the payee after the edit', update('target', { payee: CAFE, category: FOOD }), {
    rows: [row('target', DAY, FUN, { payee: SHOP }), ...twoFood()],
  }),
  learningCase('delete-row', 'a delete sends the preference but no row to learn from', { kind: 'delete', targets: ['target'] }, {
    rows: [row('target', DAY, FUN), ...history([FOOD, FOOD, FOOD])],
  }),
  learningCase('add-without-category', 'an added row without a category', add(null), { rows: history([FOOD, FOOD, FOOD]) }),
  learningCase('add-without-payee', 'a row without a payee', add(FOOD, { payee: null }), { rows: history([FOOD, FOOD], { payee: null }) }),

  // preferences
  learningCase('payee-learning-off', 'the payee has learn_categories off', add(FOOD, { payee: QUIET }), { rows: history([FOOD, FOOD], { payee: QUIET }) }),
  learningCase('global-learning-off', 'the learn-categories preference is false', add(FOOD), { rows: twoFood(), preferences: { 'learn-categories': 'false' } }),
  learningCase('global-learning-on-stored', 'the learn-categories preference is stored as true', add(FOOD), { rows: twoFood(), preferences: { 'learn-categories': 'true' } }),

  // which history rows count
  learningCase('history-closed-account', 'rows of a closed account', add(FOOD), {
    rows: [row('open', '2016-12-02', FOOD), row('closed-a', '2016-12-04', FOOD, { account: 'acct-closed' }), row('closed-b', '2016-12-03', FOOD, { account: 'acct-closed' })],
  }),
  learningCase('changed-row-closed-account', 'the changed row sits in a closed account', update('target', { category: FOOD }), {
    rows: [row('target', DAY, null, { account: 'acct-closed' }), ...history([FOOD, FOOD, FOOD])],
  }),
  learningCase('history-off-budget-account', 'rows of an off-budget account count', add(FOOD), { rows: history([FOOD, FOOD], { account: 'acct-off' }) }),
  learningCase('add-off-budget-account', 'an off-budget row loses its category before learning', add(FOOD, { account: 'acct-off' }), { rows: history([FOOD, FOOD, FOOD]) }),
  learningCase('history-deleted-rows', 'deleted rows', add(FOOD), {
    rows: [row('live', '2016-12-02', FOOD), row('dead-a', '2016-12-04', FOOD, { tombstone: true }), row('dead-b', '2016-12-03', FOOD, { tombstone: true })],
  }),
  learningCase('history-starting-balance-row', 'a starting balance row counts', add(FOOD), {
    rows: [row('plain', '2016-12-02', FOOD), row('opening', '2016-12-01', FOOD, { starting_balance_flag: true })],
  }),
  learningCase('history-split-children', 'split children count and their parent does not', add(FOOD), {
    rows: splitFamily('family', '2016-12-31', [
      { id: 'family-a', amount: -300, category: FOOD },
      { id: 'family-b', amount: -200, category: FOOD },
    ], CAFE),
  }),
  learningCase('history-split-child-of-deleted-parent', 'a live child whose parent is deleted', add(FOOD), {
    rows: [
      row('plain', '2016-12-02', FOOD),
      { id: 'gone-parent', account: MAIN, date: '2016-12-03', amount: -300, payee: CAFE, is_parent: true, tombstone: true },
      { id: 'orphan', account: MAIN, date: '2016-12-03', amount: -300, payee: CAFE, category: FOOD, is_child: true, parent_id: 'gone-parent' },
    ],
  }),
  learningCase('history-split-children-of-live-and-deleted-parents', 'each child counts only when its own parent is live', add(FOOD), {
    rows: [
      ...splitFamily('kept', '2016-12-02', [{ id: 'kept-child', amount: -300, category: FOOD }]),
      row('plain', '2016-12-01', FOOD),
      { id: 'gone-parent', account: MAIN, date: '2016-12-31', amount: -900, is_parent: true, tombstone: true },
      ...['orphan-a', 'orphan-b', 'orphan-c'].map(id => (
        { id, account: MAIN, date: '2016-12-31', amount: -300, payee: CAFE, category: FUN, is_child: true, parent_id: 'gone-parent' }
      )),
    ],
  }),
  learningCase('history-deleted-account', 'live rows of a deleted account', add(FOOD), {
    rows: [row('open', '2016-12-02', FOOD), row('gone-a', '2016-12-04', FOOD, { account: 'acct-gone' }), row('gone-b', '2016-12-03', FOOD, { account: 'acct-gone' })],
  }),
  learningCase('history-deleted-category', 'rows whose category was deleted without a transfer', update('target', { category: FOOD }), {
    rows: [row('target', DAY, null), ...history([DEAD, DEAD, DEAD])],
    deleteCategories: [{ id: DEAD }],
  }),
  learningCase('payee-deleted', 'the changed row belongs to a deleted payee', update('target', { category: FOOD }), {
    rows: [row('target', DAY, null, { payee: GONE }), ...history([FOOD, FOOD], { payee: GONE })],
    deletePayees: [GONE],
  }),
  learningCase('history-merged-payee', 'rows of a payee merged into this one', add(FOOD), {
    rows: history([FOOD, FOOD], { payee: OLD }),
    mergePayees: [{ target: CAFE, ids: [OLD] }],
  }),
  learningCase('changed-row-merged-payee', 'the changed row still stores the merged payee', update('target', { category: FOOD }), {
    rows: [row('target', DAY, null, { payee: OLD }), ...twoFood()],
    mergePayees: [{ target: CAFE, ids: [OLD] }],
  }),
  learningCase('history-merged-category-completes-three', 'rows of a category deleted into this one', add(FOOD), {
    rows: history([MERGED, MERGED]),
    deleteCategories: [{ id: MERGED, transfer: FOOD }],
  }),
  learningCase('history-merged-category-wins', 'three rows of a category deleted into another', update('target', { category: FUN }), {
    rows: [row('target', DAY, null), ...history([MERGED, MERGED, MERGED])],
    deleteCategories: [{ id: MERGED, transfer: FOOD }],
  }),

  // rows that share a date
  learningCase('same-date-changed-row-sorts-sixth', 'the changed row has the lowest sort_order of six', update('tie-target', { category: FOOD }), {
    rows: [sameDay('tie-target', null, 500), ...tieFillers()],
  }),
  learningCase('same-date-changed-row-sorts-first', 'the changed row has the highest sort_order of six', update('tie-target', { category: FOOD }), {
    rows: [...tieFillers(), sameDay('tie-target', null, 6000)],
  }),
  // The fifth place is shared by two rows with one sort_order; the changed one is seeded last.
  learningCase('same-date-same-sort-order-lower-id-is-fifth', 'rows tied on date and sort_order are ordered by id', update('tie-last-a', { category: FOOD }), {
    rows: [...tieFillers().slice(0, 4), sameDay('tie-last-b', FUN, 1000), sameDay('tie-last-a', null, 1000)],
  }),

  // existing rules
  ruleCase('rule-updated-to-new-category', 'a payee-is rule with another category', [setter('rule-a', FUN)]),
  ruleCase('rule-already-has-category', 'a payee-is rule that already sets the winner', [setter('rule-a', FOOD)]),
  ruleCase('rule-user-made-or-join-updated', 'a user rule of the same shape joined with or', [setter('rule-a', FUN, { conditionsOp: 'or' })]),
  ruleCase('rule-is-not-payee', 'a payee-isNot rule', [setter('rule-a', FUN, { conditions: [{ op: 'isNot', field: 'payee', value: CAFE }] })]),
  ruleCase('rule-pre-stage', 'a payee-is rule in the pre stage', [setter('rule-a', FUN, { stage: 'pre' })]),
  ruleCase('rule-post-stage', 'a payee-is rule in the post stage', [setter('rule-a', FUN, { stage: 'post' })]),
  ruleCase('rule-category-then-notes-actions', 'two actions, category first', [setter('rule-a', FUN, {
    actions: [{ op: 'set', field: 'category', value: FUN }, { op: 'set', field: 'notes', value: 'cafe' }],
  })]),
  ruleCase('rule-notes-then-category-actions', 'two actions, notes first', [setter('rule-a', FUN, {
    actions: [{ op: 'set', field: 'notes', value: 'cafe' }, { op: 'set', field: 'category', value: FUN }],
  })]),
  ruleCase('rule-two-conditions', 'a rule with a second condition', [setter('rule-a', FUN, {
    conditions: [{ op: 'is', field: 'payee', value: CAFE }, { op: 'lt', field: 'amount', value: 0 }],
  })]),
  ruleCase('rule-sets-notes-only', 'a payee rule that sets no category', [setter('rule-a', FUN, { actions: [{ op: 'set', field: 'notes', value: 'cafe' }] })]),
  ruleCase('rule-for-another-payee', 'a rule for another payee', [setter('rule-a', FUN, { conditions: [{ op: 'is', field: 'payee', value: SHOP }] })]),
  ruleCase('rules-several-all-updated', 'three payee-is rules, one already right', [setter('rule-a', FUN), setter('rule-b', FOOD), setter('rule-c', MISC)]),
  ruleCase('rule-one-of-already-sets-winner', 'a oneOf rule holding the payee and the winner', [oneOf('rule-a', [CAFE, SHOP], FOOD)]),
  ruleCase('rule-one-of-other-category', 'a oneOf rule with another category', [oneOf('rule-a', [CAFE, SHOP], FUN)]),
  ruleCase('rule-one-of-without-payee', 'a oneOf rule without the payee', [oneOf('rule-a', [SHOP], FOOD)]),
  ruleCase('rule-one-of-pre-stage', 'a oneOf rule in the pre stage', [oneOf('rule-a', [CAFE], FOOD, { stage: 'pre' })]),
  ruleCase('rule-is-wins-over-one-of', 'a payee-is rule beside a oneOf rule', [setter('rule-a', FUN), oneOf('rule-b', [CAFE], FOOD)]),
  ruleCase('rule-deleted', 'a deleted payee-is rule', [setter('rule-a', FUN)], { deleteRules: ['rule-a'] }),
  ruleCase('rule-on-merged-payee', 'a rule conditioned on a payee merged into this one',
    [setter('rule-a', FUN, { conditions: [{ op: 'is', field: 'payee', value: OLD }] })], { mergePayees: [{ target: CAFE, ids: [OLD] }] }),
  ruleCase('rule-sets-merged-category', 'a rule setting a category deleted into the winner', [setter('rule-a', MERGED)], { deleteCategories: [{ id: MERGED, transfer: FOOD }] }),
  // The web rule editor can leave an empty options object on an action.
  ruleCase('rule-action-options-kept', 'a rewritten payee-is rule whose action carries options',
    [setter('rule-a', FUN, { actions: [{ op: 'set', field: 'category', value: FUN, options: {} }] })]),
  ruleCase('rule-one-of-merged-payee-and-category', 'a oneOf rule holding a merged payee and setting a category deleted into the winner',
    [oneOf('rule-a', [OLD], MERGED)], { mergePayees: [{ target: CAFE, ids: [OLD] }], deleteCategories: [{ id: MERGED, transfer: FOOD }] }),

  // transfers and splits
  learningCase('add-cross-budget-transfer', 'an added transfer with a category', add(FOOD, { payee: TO_OFF }), {
    rows: [
      row('moved-a', '2016-12-02', FOOD, { payee: TO_OFF, transfer: true }),
      row('moved-b', '2016-12-01', FOOD, { payee: TO_OFF, transfer: true }),
    ],
  }),
  // The category lands on the new budget-side leg or nowhere; neither is a row the add names.
  learningCase('add-cross-budget-transfer-from-off-budget', 'a transfer added from the off-budget side', add(FOOD, { account: 'acct-off', payee: TO_MAIN }), {
    rows: [
      row('into-main-a', '2016-12-02', FOOD, { account: 'acct-off', payee: TO_MAIN }),
      row('into-main-b', '2016-12-01', FOOD, { account: 'acct-off', payee: TO_MAIN }),
      row('into-off-a', '2016-12-02', FOOD, { payee: TO_OFF }),
      row('into-off-b', '2016-12-01', FOOD, { payee: TO_OFF }),
    ],
  }),
  learningCase('categorize-cross-budget-transfer', 'a category set on an existing transfer', update('target', { category: FOOD }), {
    rows: [
      row('target', DAY, null, { payee: TO_OFF, transfer: true }),
      row('moved-a', '2016-12-02', FOOD, { payee: TO_OFF, transfer: true }),
      row('moved-b', '2016-12-01', FOOD, { payee: TO_OFF, transfer: true }),
    ],
  }),
  learningCase('add-split-with-categories', 'an added split learns from its children', {
    kind: 'split-add', account: MAIN, date: DAY, payee: CAFE,
    children: [{ amount: -300, category: FOOD }, { amount: -200, category: FUN }],
  }, { rows: twoFood() }),
  learningCase('edit-split-line-amounts', 'amounts changed on lines that already have a category', {
    kind: 'split-edit', parent: 'family', amounts: { 'family-a': -250, 'family-b': -250 },
  }, { rows: [...splitFamily('family', DAY, [{ id: 'family-a', amount: -300, category: FOOD }, { id: 'family-b', amount: -200, category: FOOD }]), ...twoFood()] }),
  learningCase('edit-split-line-amounts-merged-category', 'amounts changed on lines whose category was merged', {
    kind: 'split-edit', parent: 'family', amounts: { 'family-a': -250, 'family-b': -250 },
  }, {
    rows: [...splitFamily('family', DAY, [{ id: 'family-a', amount: -300, category: MERGED }, { id: 'family-b', amount: -200, category: MERGED }]), ...twoFood()],
    deleteCategories: [{ id: MERGED, transfer: FOOD }],
  }),
  learningCase('edit-split-adds-categorized-line', 'a categorized line added to a stored split', {
    kind: 'split-edit', parent: 'family', account: MAIN, date: DAY, total: -600, add: { amount: -100, category: FOOD, payee: CAFE },
  }, { rows: splitFamily('family', DAY, [{ id: 'family-a', amount: -300, category: FOOD }, { id: 'family-b', amount: -200, category: FOOD }]) }),
  learningCase('edit-split-parent-payee', 'the payee of a split changed, its lines untouched', {
    kind: 'split-edit', parent: 'family', payee: SHOP,
  }, { rows: [...splitFamily('family', DAY, [{ id: 'family-a', amount: -300, category: FOOD }, { id: 'family-b', amount: -200, category: FOOD }]), ...twoFood()] }),
  learningCase('categorize-split-child', 'a category set on an existing split child', { kind: 'split-child', parent: 'family', target: 'family-a', category: FOOD }, {
    rows: [
      ...splitFamily('family', DAY, [{ id: 'family-a', amount: -300, category: null }, { id: 'family-b', amount: -200, category: FUN }]),
      ...twoFood(),
    ],
  }),

  // other writers
  learningCase('reconciliation-adjustment', 'a reconciliation adjustment that a rule categorizes', { kind: 'reconcile-adjustment', account: 'acct-target', difference: -500 }, {
    rows: twoFood(),
    rules: [{
      id: 'rule-notes', stage: null, conditionsOp: 'and',
      conditions: [{ op: 'is', field: 'notes', value: 'Reconciliation balance adjustment' }],
      actions: [{ op: 'set', field: 'payee', value: CAFE }, { op: 'set', field: 'category', value: FOOD }],
    }],
  }, { todayRelative: true }),
  learningCase('schedule-post', 'a posted schedule that a rule categorizes', { kind: 'schedule-post', schedule: 'schedule-a' }, {
    rows: twoFood(),
    rules: [{
      id: 'rule-account', stage: null, conditionsOp: 'and',
      conditions: [{ op: 'is', field: 'account', value: MAIN }],
      actions: [{ op: 'set', field: 'category', value: FOOD }],
    }],
    schedules: [{
      id: 'schedule-a',
      conditions: [
        { op: 'is', field: 'payee', value: CAFE },
        { op: 'is', field: 'account', value: MAIN },
        { op: 'is', field: 'amount', value: -500 },
        { op: 'is', field: 'date', value: DAY },
      ],
    }],
  }),
  learningCase('schedule-post-automatic', 'a schedule posted by the daily run', { kind: 'schedule-post', schedule: 'schedule-a', automatic: true }, {
    rows: twoFood(),
    rules: [{
      id: 'rule-account', stage: null, conditionsOp: 'and',
      conditions: [{ op: 'is', field: 'account', value: MAIN }],
      actions: [{ op: 'set', field: 'category', value: FOOD }],
    }],
    schedules: [{
      id: 'schedule-a',
      conditions: [
        { op: 'is', field: 'payee', value: CAFE },
        { op: 'is', field: 'account', value: MAIN },
        { op: 'is', field: 'amount', value: -500 },
        { op: 'is', field: 'date', value: DAY },
      ],
    }],
  }),
];
