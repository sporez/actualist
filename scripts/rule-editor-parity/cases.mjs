// The pure plan for the rule editor oracle. It decides no expected outcome; generate.mjs records
// what Actual does with each case.
//
// A case is a stored rule (conditions and actions as the budget file holds them, with the internal
// field names `description`, `acct`, `imported_description`) and a list of steps a person takes in the
// editor. Steps name the editor's own field keys (`payee`, `account`, `amount-inflow`).

export const TIME_ZONE = 'America/New_York';
// Under test Actual's currentDay() is a constant, so an isbetween range seeded for a date has a fixed day.
export const DATE = '2026-10-15';

const TYPE = {
  description: 'id',
  acct: 'id',
  category: 'id',
  category_group: 'id',
  imported_description: 'string',
  payee_name: 'string',
  notes: 'string',
  amount: 'number',
  date: 'date',
  cleared: 'boolean',
  reconciled: 'boolean',
  transfer: 'boolean',
  parent: 'boolean',
};
const VALUE = {
  description: 'payee-1',
  acct: 'account-1',
  category: 'cat-1',
  category_group: 'group-1',
  imported_description: 'ACME',
  payee_name: 'Acme',
  notes: 'rent',
  amount: 10000,
  date: '2026-10-15',
  cleared: true,
  reconciled: false,
  transfer: true,
  parent: false,
};

const RECURRING = {
  start: '2026-10-01',
  frequency: 'monthly',
  patterns: [],
  skipWeekend: false,
  weekendSolveMode: 'after',
  endMode: 'never',
  endOccurrences: 1,
  endDate: '2026-12-31',
  interval: 1,
};

// A condition as the editor writes it (field, op, value, type, then options).
const cond = (field, op, value = VALUE[field], extra = {}) => ({ field, op, value, type: TYPE[field], ...extra });
const ACTION_TYPE = {
  category: 'id', payee: 'id', account: 'id', notes: 'string', cleared: 'boolean', date: 'date', amount: 'number', payee_name: 'string',
};
const setAction = (field, value) => ({ op: 'set', field, value, type: ACTION_TYPE[field] });
const prepend = value => ({ op: 'prepend-notes', value, type: 'string' });
const append = value => ({ op: 'append-notes', value, type: 'string' });
const SET_VALUE = {
  category: 'cat-1', payee: 'payee-1', account: 'account-1', notes: 'memo', cleared: true, date: '2026-10-01', amount: 2500, payee_name: 'Acme',
};

// The editor's own condition fields, in the order its field select lists them.
export const EDITOR_FIELDS = [
  'imported_payee', 'account', 'category', 'category_group', 'date', 'payee', 'notes', 'amount',
  'amount-inflow', 'amount-outflow', 'cleared',
];
// The field select of an action row (feature flags off), set rows only.
export const ACTION_FIELDS = ['category', 'payee', 'notes', 'cleared', 'account', 'date', 'amount'];
export const ACTION_OPS = ['set', 'prepend-notes', 'append-notes', 'delete-transaction'];

const stage = (value) => ({ op: 'stage', value });
const SAVE = { op: 'save' };
const fieldStep = (index, field) => ({ op: 'conditionField', index, field });
const opStep = (index, op) => ({ op: 'conditionOp', index, value: op });
const actionOpStep = (index, op) => ({ op: 'actionOp', index, value: op });
const actionFieldStep = (index, field) => ({ op: 'actionField', index, field });

const base = { stage: null, conditionsOp: 'and' };
const rule = (conditions, actions, extra = {}) => ({ ...base, ...extra, conditions, actions });
const defaultActions = [setAction('category', 'cat-1')];

const cases = [];
const add = (id, family, description, ruleValue, steps = [SAVE], extra = {}) => {
  if (cases.some(item => item.id === id)) throw new Error(`duplicate case ${id}`);
  cases.push({ id, family, description, rule: ruleValue, steps, ...extra });
};

// --- Operators offered per field -----------------------------------------------------------

const OPS_FIELDS = [
  ['payee', 'description'], ['imported-payee', 'imported_description'], ['payee-name', 'payee_name'], ['notes', 'notes'],
  ['amount', 'amount'], ['date', 'date'], ['account', 'acct'], ['category', 'category'], ['category-group', 'category_group'],
  ['cleared', 'cleared'], ['reconciled', 'reconciled'], ['transfer', 'transfer'], ['parent', 'parent'],
];
for (const [name, field] of OPS_FIELDS) {
  add(`ops-${name}`, 'ops', `The operators offered for a stored ${name} condition, and the rule saved unchanged.`,
    rule([cond(field, 'is')], defaultActions));
}
add('ops-amount-inflow', 'ops', 'An amount condition stored with the inflow option: no between.',
  rule([cond('amount', 'gt', 5000, { options: { inflow: true } })], defaultActions));
add('ops-amount-outflow', 'ops', 'An amount condition stored with the outflow option: no between.',
  rule([cond('amount', 'lt', 5000, { options: { outflow: true } })], defaultActions));
add('ops-date-recurring', 'ops', 'A date condition holding a recurrence offers only is and isapprox.',
  rule([cond('date', 'is', RECURRING)], defaultActions));
add('ops-date-recurring-approx', 'ops', 'A recurring date with isapprox.',
  rule([cond('date', 'isapprox', RECURRING)], defaultActions));
add('ops-payee-oneof', 'ops', 'The operators offered while a payee condition is oneOf.',
  rule([cond('description', 'oneOf', ['payee-1', 'payee-2'])], defaultActions));

// --- Changing a condition's field ----------------------------------------------------------

const FROM = [
  ['payee-is', cond('description', 'is')],
  ['notes-contains', cond('notes', 'contains', 'rent')],
  ['amount-gt', cond('amount', 'gt', 5000)],
  ['amount-between', cond('amount', 'isbetween', { num1: 100, num2: 900 })],
  ['date-is', cond('date', 'is')],
  ['cleared-is', cond('cleared', 'is')],
];
for (const [fromName, from] of FROM) {
  for (const to of EDITOR_FIELDS) {
    add(`field-${fromName}-to-${to.replace('_', '-')}`, 'field-change',
      `Change a ${fromName} condition's field to ${to}: operator and value are kept only for a string or number field of the same type.`,
      rule([from], defaultActions), [fieldStep(0, to), SAVE]);
  }
}
add('field-keep-op-string', 'field-change', 'imported payee oneOf to notes: oneOf is not valid for notes, so the operator resets.',
  rule([cond('imported_description', 'oneOf', ['ACME', 'BETA'])], defaultActions), [fieldStep(0, 'notes'), SAVE]);
add('field-keep-op-number-inflow', 'field-change', 'amount gt to amount-inflow keeps the operator and value.',
  rule([cond('amount', 'gt', 5000)], defaultActions), [fieldStep(0, 'amount-inflow'), SAVE]);
add('field-inflow-to-amount', 'field-change', 'amount-inflow back to amount drops the option.',
  rule([cond('amount', 'gt', 5000, { options: { inflow: true } })], defaultActions), [fieldStep(0, 'amount'), SAVE]);
add('field-inflow-to-outflow', 'field-change', 'amount-inflow to amount-outflow swaps the option.',
  rule([cond('amount', 'gt', 5000, { options: { inflow: true } })], defaultActions), [fieldStep(0, 'amount-outflow'), SAVE]);
add('field-between-to-inflow', 'field-change', 'An amount isbetween changed to amount-inflow resets the operator.',
  rule([cond('amount', 'isbetween', { num1: 100, num2: 900 })], defaultActions), [fieldStep(0, 'amount-inflow'), SAVE]);
add('field-same-field', 'field-change', 'Choosing the current field again clears the value when its operator is not valid.',
  rule([cond('notes', 'hasTags', '#rent')], defaultActions), [fieldStep(0, 'imported_payee'), SAVE]);
add('field-choices', 'field-change', 'The field select of a condition row.',
  rule([cond('description', 'is')], defaultActions), [SAVE], { choices: 'condition' });
add('field-choices-legacy', 'field-change', 'The field select of a row holding a field the editor does not offer.',
  rule([cond('transfer', 'is')], defaultActions), [SAVE], { choices: 'condition' });
add('field-choices-payee-name', 'field-change', 'The field select of a row holding payee_name.',
  rule([cond('payee_name', 'is')], defaultActions), [SAVE], { choices: 'condition' });

// --- Changing a condition's operator -------------------------------------------------------

const opCase = (id, description, condition, newOp, extra = {}) =>
  add(`op-${id}`, 'op-change', description, rule([condition], defaultActions), [opStep(0, newOp), SAVE], extra);
opCase('payee-is-to-oneof', 'is to oneOf wraps the payee in a list.', cond('description', 'is'), 'oneOf');
opCase('payee-null-to-oneof', 'is with no payee to oneOf gives an empty list.', cond('description', 'is', null), 'oneOf');
opCase('payee-is-to-isnot', 'is to isNot keeps the value.', cond('description', 'is'), 'isNot');
opCase('payee-is-to-notoneof', 'is to notOneOf wraps the value.', cond('description', 'is'), 'notOneOf');
opCase('payee-oneof-to-is', 'oneOf to is takes the first payee.', cond('description', 'oneOf', ['payee-1', 'payee-2']), 'is');
opCase('payee-oneof-empty-to-is', 'oneOf with no payees to is leaves no value.', cond('description', 'oneOf', []), 'is');
opCase('payee-oneof-to-notoneof', 'oneOf to notOneOf keeps the list.', cond('description', 'oneOf', ['payee-1', 'payee-2']), 'notOneOf');
opCase('payee-oneof-to-isnot', 'oneOf to isNot takes the first payee.', cond('description', 'oneOf', ['payee-1', 'payee-2']), 'isNot');
opCase('payee-is-to-contains', 'contains is not offered for a payee.', cond('description', 'is'), 'contains');
opCase('payee-is-to-onbudget', 'onBudget is not offered for a payee.', cond('description', 'is'), 'onBudget');
opCase('account-is-to-onbudget', 'is to onBudget on an account keeps the old value.', cond('acct', 'is'), 'onBudget');
opCase('account-is-to-offbudget', 'is to offBudget on an account.', cond('acct', 'is'), 'offBudget');
opCase('account-onbudget-to-is', 'onBudget back to is.', cond('acct', 'onBudget', null), 'is');
opCase('account-offbudget-to-oneof', 'offBudget to oneOf.', cond('acct', 'offBudget', null), 'oneOf');
opCase('account-oneof-to-onbudget', 'oneOf to onBudget.', cond('acct', 'oneOf', ['account-1']), 'onBudget');
opCase('category-isnot-to-is', 'isNot to is on a category.', cond('category', 'isNot'), 'is');
opCase('category-null-is-to-isnot', 'is with a null category to isNot.', cond('category', 'is', null), 'isNot');
opCase('category-group-to-oneof', 'is to oneOf on a category group.', cond('category_group', 'is'), 'oneOf');
opCase('imported-is-to-oneof', 'is to oneOf on the imported payee wraps the text.', cond('imported_description', 'is'), 'oneOf');
opCase('imported-oneof-to-contains', 'oneOf to contains takes the first text.', cond('imported_description', 'oneOf', ['ACME', 'BETA']), 'contains');
opCase('imported-oneof-empty-to-is', 'oneOf with no text to is.', cond('imported_description', 'oneOf', []), 'is');
opCase('imported-is-to-hastags', 'hasTags is not offered for the imported payee.', cond('imported_description', 'is'), 'hasTags');
opCase('notes-is-to-oneof', 'oneOf is not offered for notes.', cond('notes', 'is'), 'oneOf');
opCase('notes-is-to-contains', 'is to contains keeps the text.', cond('notes', 'is'), 'contains');
opCase('notes-contains-to-matches', 'contains to matches keeps the text.', cond('notes', 'contains'), 'matches');
opCase('notes-is-to-hastags', 'is to hasTags keeps the text.', cond('notes', 'is'), 'hasTags');
opCase('notes-hastags-to-hasanytag', 'hasTags to hasAnyTag.', cond('notes', 'hasTags', '#a #b'), 'hasAnyTag');
opCase('notes-hasanytag-to-is', 'hasAnyTag back to is.', cond('notes', 'hasAnyTag', '#a #b'), 'is');
opCase('notes-is-to-doesnotcontain', 'is to doesNotContain.', cond('notes', 'is'), 'doesNotContain');
opCase('notes-empty-to-contains', 'An empty note value changed to contains.', cond('notes', 'is', ''), 'contains');
opCase('notes-null-to-contains', 'A null note value changed to contains.', cond('notes', 'is', null), 'contains');
opCase('payee-name-is-to-oneof', 'is to oneOf on payee_name.', cond('payee_name', 'is'), 'oneOf');
opCase('amount-is-to-between', 'is to isbetween seeds both bounds with the amount.', cond('amount', 'is', 10000), 'isbetween');
opCase('amount-gt-to-between', 'gt to isbetween seeds both bounds with the amount.', cond('amount', 'gt', 5000), 'isbetween');
opCase('amount-negative-to-between', 'A negative amount to isbetween.', cond('amount', 'lt', -5000), 'isbetween');
opCase('amount-zero-to-between', 'A zero amount to isbetween.', cond('amount', 'is', 0), 'isbetween');
opCase('amount-null-to-between', 'A null amount to isbetween.', cond('amount', 'is', null), 'isbetween');
opCase('amount-text-to-between', 'A text amount to isbetween.', cond('amount', 'is', '100'), 'isbetween');
opCase('amount-between-to-is', 'isbetween to is keeps the lower bound.', cond('amount', 'isbetween', { num1: 100, num2: 900 }), 'is');
opCase('amount-between-reversed-to-gt', 'A reversed between to gt keeps num1.', cond('amount', 'isbetween', { num1: 900, num2: 100 }), 'gt');
opCase('amount-between-half-to-is', 'A between with only num1 to is.', cond('amount', 'isbetween', { num1: 500 }), 'is');
opCase('amount-between-half2-to-is', 'A between with only num2 to is.', cond('amount', 'isbetween', { num2: 500 }), 'is');
opCase('amount-isapprox-to-between', 'isapprox to isbetween.', cond('amount', 'isapprox', 10000), 'isbetween');
opCase('amount-gt-to-isapprox', 'gt to isapprox keeps the amount.', cond('amount', 'gt', 5000), 'isapprox');
opCase('amount-is-to-oneof', 'oneOf is not offered for an amount.', cond('amount', 'is'), 'oneOf');
opCase('amount-inflow-to-between', 'isbetween is not offered once an amount has the inflow option.',
  cond('amount', 'gt', 5000, { options: { inflow: true } }), 'isbetween');
opCase('amount-outflow-to-is', 'An outflow amount to is.', cond('amount', 'lt', 5000, { options: { outflow: true } }), 'is');
opCase('date-is-to-between', 'is to isbetween seeds both bounds with the date.', cond('date', 'is'), 'isbetween');
opCase('date-month-to-between', 'A month-only date to isbetween.', cond('date', 'is', '2026-10'), 'isbetween');
opCase('date-year-to-between', 'A year-only date to isbetween.', cond('date', 'is', '2026'), 'isbetween');
opCase('date-gt-to-between', 'gt to isbetween.', cond('date', 'gt', '2026-01-01'), 'isbetween');
opCase('date-between-to-is', 'isbetween to is keeps the lower bound.', cond('date', 'isbetween', { num1: '2026-01-01', num2: '2026-03-31' }), 'is');
opCase('date-between-half-to-gt', 'A date between with only num1 to gt.', cond('date', 'isbetween', { num1: '2026-01-01' }), 'gt');
opCase('date-is-to-gt', 'is to gt keeps the date.', cond('date', 'is'), 'gt');
opCase('date-is-to-isapprox', 'is to isapprox keeps the date.', cond('date', 'is'), 'isapprox');
opCase('date-is-to-oneof', 'oneOf is not offered for a date.', cond('date', 'is'), 'oneOf');
opCase('date-recurring-to-gt', 'gt is not offered while a date holds a recurrence.', cond('date', 'is', RECURRING), 'gt');
opCase('date-recurring-to-isapprox', 'A recurring date to isapprox.', cond('date', 'is', RECURRING), 'isapprox');
opCase('cleared-is-to-isnot', 'isNot is not offered for cleared.', cond('cleared', 'is'), 'isNot');
opCase('reconciled-is-to-isnot', 'isNot is not offered for reconciled.', cond('reconciled', 'is'), 'isNot');

// Actual stores an isbetween condition whose bounds are missing, scalar or text; the editor fills them at load.
const loadBetween = (id, description, condition) =>
  add(`load-${id}`, 'between-load', description, rule([condition], defaultActions));
loadBetween('amount-between-scalar', 'A stored amount isbetween holding a bare number.', cond('amount', 'isbetween', 500));
loadBetween('amount-between-null', 'A stored amount isbetween holding null.', cond('amount', 'isbetween', null));
loadBetween('amount-between-half', 'A stored amount isbetween with only num2.', cond('amount', 'isbetween', { num2: 700 }));
loadBetween('amount-between-text', 'A stored amount isbetween with text bounds.', cond('amount', 'isbetween', { num1: '100', num2: '900' }));
loadBetween('amount-between-reversed', 'A stored amount isbetween with reversed bounds.', cond('amount', 'isbetween', { num1: 900, num2: 100 }));
loadBetween('amount-between-equal', 'A stored amount isbetween with equal bounds.', cond('amount', 'isbetween', { num1: 300, num2: 300 }));
loadBetween('amount-between-negative', 'A stored amount isbetween with negative bounds.', cond('amount', 'isbetween', { num1: -900, num2: -100 }));
loadBetween('amount-between-fraction', 'A stored amount isbetween with fractional bounds.', cond('amount', 'isbetween', { num1: 100.5, num2: 900.25 }));
loadBetween('amount-between-inflow', 'A stored inflow amount isbetween.', cond('amount', 'isbetween', { num1: 100, num2: 900 }, { options: { inflow: true } }));
loadBetween('date-between-scalar', 'A stored date isbetween holding a bare date.', cond('date', 'isbetween', '2026-05-05'));
loadBetween('date-between-null', 'A stored date isbetween holding null.', cond('date', 'isbetween', null));
loadBetween('date-between-half', 'A stored date isbetween with only num2.', cond('date', 'isbetween', { num2: '2026-05-05' }));
loadBetween('date-between-empty-bound', 'A stored date isbetween with an empty first bound.', cond('date', 'isbetween', { num1: '', num2: '2026-05-05' }));
loadBetween('date-between-reversed', 'A stored date isbetween with reversed bounds.', cond('date', 'isbetween', { num1: '2026-06-01', num2: '2026-01-01' }));
loadBetween('date-between-months', 'A stored date isbetween with month bounds.', cond('date', 'isbetween', { num1: '2026-01', num2: '2026-03' }));

// --- Stored shapes the editor opens, rewrites or refuses -----------------------------------

const shape = (id, description, conditions, actions = defaultActions, extra = {}) =>
  add(`stored-${id}`, 'stored-shape', description, rule(conditions, actions, extra));
shape('type-missing', 'A condition stored without a type.', [{ field: 'notes', op: 'contains', value: 'rent' }]);
shape('type-missing-id', 'An id condition stored without a type.', [{ field: 'description', op: 'is', value: 'payee-1' }]);
shape('type-missing-amount', 'An amount condition stored without a type.', [{ field: 'amount', op: 'gt', value: 5000 }]);
shape('type-wrong', 'A notes condition stored with an id type.', [{ field: 'notes', op: 'contains', value: 'rent', type: 'id' }]);
shape('type-wrong-amount', 'An amount stored with a string type.', [{ field: 'amount', op: 'gt', value: 5000, type: 'string' }]);
shape('field-payee-alias', 'A condition stored with the public name payee instead of description.', [{ field: 'payee', op: 'is', value: 'payee-1', type: 'id' }]);
shape('field-account-alias', 'A condition stored with the public name account instead of acct.', [{ field: 'account', op: 'is', value: 'account-1', type: 'id' }]);
shape('field-imported-payee-alias', 'A condition stored with the public name imported_payee.', [{ field: 'imported_payee', op: 'is', value: 'ACME', type: 'string' }]);
shape('field-unknown', 'A condition on a field Actual does not have.', [{ field: 'memo', op: 'is', value: 'x', type: 'string' }]);
shape('field-saved', 'A condition on the saved field.', [{ field: 'saved', op: 'is', value: 'x', type: 'saved' }]);
shape('op-unknown', 'A condition with an operator Actual does not have.', [{ field: 'notes', op: 'startsWith', value: 'x', type: 'string' }]);
shape('op-wrong-for-field', 'A date condition with the contains operator.', [{ field: 'date', op: 'contains', value: '2026', type: 'date' }]);
shape('op-wrong-for-id', 'A payee condition with the matches operator.', [{ field: 'description', op: 'matches', value: 'pay', type: 'id' }]);
shape('op-hastags-imported', 'An imported payee condition with hasTags.', [{ field: 'imported_description', op: 'hasTags', value: '#a', type: 'string' }]);
shape('op-oneof-notes', 'A notes condition with oneOf.', [{ field: 'notes', op: 'oneOf', value: ['a', 'b'], type: 'string' }]);
shape('op-isbetween-inflow', 'An inflow amount with isbetween.', [cond('amount', 'isbetween', { num1: 1, num2: 2 }, { options: { inflow: true } })]);
shape('op-onbudget-payee', 'A payee condition with onBudget.', [{ field: 'description', op: 'onBudget', value: null, type: 'id' }]);
shape('op-onbudget-valued', 'An account condition with onBudget and a leftover value.', [{ field: 'acct', op: 'onBudget', value: 'account-1', type: 'id' }]);
shape('options-both-directions', 'An amount with both inflow and outflow options.', [cond('amount', 'gt', 100, { options: { inflow: true, outflow: true } })]);
shape('options-inflow-false', 'An amount with inflow false.', [cond('amount', 'gt', 100, { options: { inflow: false } })]);
shape('options-empty', 'An amount with empty options.', [cond('amount', 'gt', 100, { options: {} })]);
shape('options-unknown', 'A notes condition with an unknown option.', [cond('notes', 'is', 'x', { options: { mode: 'x' } })]);
shape('options-on-id', 'A payee condition with an inflow option.', [cond('description', 'is', 'payee-1', { options: { inflow: true } })]);
shape('options-non-boolean', 'An amount with a non-boolean inflow option.', [cond('amount', 'gt', 100, { options: { inflow: 'yes' } })]);
shape('extra-key', 'A condition with a key Actual does not use.', [{ ...cond('notes', 'is', 'x'), label: 'mine' }]);
shape('amount-text', 'An amount stored as numeric text.', [cond('amount', 'gt', '5000')]);
shape('amount-fraction', 'An amount stored as a fraction.', [cond('amount', 'gt', 50.5)]);
shape('amount-text-bad', 'An amount stored as non-numeric text.', [cond('amount', 'gt', 'abc')]);
shape('amount-null', 'An amount stored as null.', [cond('amount', 'gt', null)]);
shape('amount-bool', 'An amount stored as a boolean.', [cond('amount', 'gt', true)]);
shape('amount-negative', 'A negative amount.', [cond('amount', 'lt', -2500)]);
shape('amount-zero', 'A zero amount.', [cond('amount', 'is', 0)]);
shape('amount-large', 'A very large amount.', [cond('amount', 'gt', 9007199254740991)]);
shape('amount-isapprox-small', 'isapprox with a small amount.', [cond('amount', 'isapprox', 5)]);
shape('date-day', 'A full date.', [cond('date', 'is', '2026-10-15')]);
shape('date-month', 'A month.', [cond('date', 'is', '2026-10')]);
shape('date-year', 'A year.', [cond('date', 'is', '2026')]);
shape('date-gt-month', 'A month with gt.', [cond('date', 'gt', '2026-10')]);
shape('date-invalid-day', 'A date that is not a day.', [cond('date', 'is', '2026-13-45')]);
shape('date-feb-30', 'A February 30th.', [cond('date', 'is', '2026-02-30')]);
shape('date-unpadded', 'A date without zero padding.', [cond('date', 'is', '2026-1-5')]);
shape('date-slashes', 'A date with slashes.', [cond('date', 'is', '2026/10/15')]);
shape('date-null', 'A null date.', [cond('date', 'is', null)]);
shape('date-empty', 'An empty date.', [cond('date', 'is', '')]);
shape('date-number', 'A date stored as a number.', [cond('date', 'is', 20261015)]);
shape('date-recurring-gt', 'A recurring date with gt.', [cond('date', 'gt', RECURRING)]);
shape('date-recurring-weekly', 'A weekly recurrence.', [cond('date', 'is', { ...RECURRING, frequency: 'weekly', interval: 2 })]);
shape('id-null-is', 'A payee is null.', [cond('description', 'is', null)]);
shape('id-empty-is', 'A payee is an empty string.', [cond('description', 'is', '')]);
shape('id-number', 'A payee stored as a number.', [cond('description', 'is', 5)]);
shape('id-oneof-null', 'A payee oneOf null.', [cond('description', 'oneOf', null)]);
shape('id-oneof-scalar', 'A payee oneOf a bare string.', [cond('description', 'oneOf', 'payee-1')]);
shape('id-oneof-empty', 'A payee oneOf an empty list.', [cond('description', 'oneOf', [])]);
shape('id-oneof-mixed', 'A payee oneOf a list with a number.', [cond('description', 'oneOf', ['payee-1', 3])]);
shape('id-oneof-null-item', 'A payee oneOf a list with null.', [cond('description', 'oneOf', ['payee-1', null])]);
shape('id-isnot-null', 'A category isNot null.', [cond('category', 'isNot', null)]);
shape('id-is-array', 'A payee is a list.', [cond('description', 'is', ['payee-1'])]);
shape('string-empty-is', 'A notes is empty.', [cond('notes', 'is', '')]);
shape('string-empty-contains', 'A notes contains empty.', [cond('notes', 'contains', '')]);
shape('string-null-is', 'A notes is null.', [cond('notes', 'is', null)]);
shape('string-null-contains', 'A notes contains null.', [cond('notes', 'contains', null)]);
shape('string-number', 'A notes stored as a number.', [cond('notes', 'is', 5)]);
shape('string-matches-valid', 'A notes matches with a valid regex.', [cond('notes', 'matches', '^rent.*$')]);
shape('string-matches-invalid', 'A notes matches with an invalid regex.', [cond('notes', 'matches', '(unclosed')]);
shape('string-matches-empty', 'A notes matches with nothing.', [cond('notes', 'matches', '')]);
shape('string-hastags-empty', 'A notes hasTags with nothing.', [cond('notes', 'hasTags', '')]);
shape('string-hastags-plain', 'A notes hasTags with text that is not a tag.', [cond('notes', 'hasTags', 'rent')]);
shape('string-hasanytag', 'A notes hasAnyTag with two tags.', [cond('notes', 'hasAnyTag', '#a #b')]);
shape('string-doesnotcontain', 'A notes doesNotContain.', [cond('notes', 'doesNotContain', 'rent')]);
shape('string-isnot', 'A notes isNot.', [cond('notes', 'isNot', 'rent')]);
shape('string-notoneof-imported', 'An imported payee notOneOf.', [cond('imported_description', 'notOneOf', ['ACME'])]);
shape('string-oneof-scalar', 'An imported payee oneOf a bare string.', [cond('imported_description', 'oneOf', 'ACME')]);
shape('string-oneof-empty-item', 'An imported payee oneOf with an empty text.', [cond('imported_description', 'oneOf', ['ACME', ''])]);
shape('string-unicode', 'Notes text with accents and an emoji.', [cond('notes', 'contains', 'Café ☕')]);
shape('string-whitespace', 'Notes text with surrounding spaces.', [cond('notes', 'contains', '  rent  ')]);
shape('bool-true', 'A cleared condition.', [cond('cleared', 'is', true)]);
shape('bool-false', 'A cleared is false.', [cond('cleared', 'is', false)]);
shape('bool-null', 'A cleared is null.', [cond('cleared', 'is', null)]);
shape('bool-text', 'A cleared stored as text.', [cond('cleared', 'is', 'true')]);
shape('bool-number', 'A cleared stored as a number.', [cond('cleared', 'is', 1)]);
shape('bool-isnot', 'A cleared isNot.', [cond('cleared', 'isNot', true)]);
shape('reconciled-true', 'A reconciled is true.', [cond('reconciled', 'is', true)]);
shape('transfer-true', 'A transfer is true.', [cond('transfer', 'is', true)]);
shape('parent-false', 'A parent is false.', [cond('parent', 'is', false)]);
shape('two-conditions', 'Two valid conditions.', [cond('description', 'is'), cond('amount', 'lt', -100)]);
shape('three-conditions-or', 'Three conditions joined by any.', [cond('description', 'is'), cond('notes', 'contains'), cond('cleared', 'is')], defaultActions, { conditionsOp: 'or' });
shape('one-bad-two-good', 'Two valid conditions and one with an unknown operator.',
  [cond('description', 'is'), { field: 'notes', op: 'startsWith', value: 'x', type: 'string' }, cond('cleared', 'is')]);
shape('empty-conditions', 'A rule with no conditions.', []);
shape('empty-actions', 'A rule with no actions.', [cond('description', 'is')], []);
shape('empty-both', 'A rule with no conditions and no actions.', [], []);

// --- Rule level: stage, join -------------------------------------------------------------

for (const stored of [null, 'pre', 'post']) {
  for (const target of ['pre', null, 'post']) {
    add(`rule-stage-${stored ?? 'default'}-to-${target ?? 'default'}`, 'rule', 'Change the stage of a rule.',
      rule([cond('description', 'is')], defaultActions, { stage: stored }), [stage(target), SAVE]);
  }
}
add('rule-join-or', 'rule', 'A rule stored with any.', rule([cond('description', 'is'), cond('notes', 'contains')], defaultActions, { conditionsOp: 'or' }));
add('rule-join-to-or', 'rule', 'Change all to any.', rule([cond('description', 'is'), cond('notes', 'contains')], defaultActions),
  [{ op: 'conditionsOp', value: 'or' }, SAVE]);
add('rule-join-to-and', 'rule', 'Change any to all.', rule([cond('description', 'is'), cond('notes', 'contains')], defaultActions, { conditionsOp: 'or' }),
  [{ op: 'conditionsOp', value: 'and' }, SAVE]);
add('rule-stage-unknown', 'rule', 'A rule stored with a stage Actual does not have.', rule([cond('description', 'is')], defaultActions, { stage: 'middle' }));
add('rule-join-unknown', 'rule', 'A rule stored with a join Actual does not have.', rule([cond('description', 'is')], defaultActions, { conditionsOp: 'xor' }));

// --- Actions ---------------------------------------------------------------------------

for (const field of Object.keys(SET_VALUE)) {
  add(`action-set-${field.replace('_', '-')}`, 'action-stored', `A stored set ${field} action.`,
    rule([cond('description', 'is')], [setAction(field, SET_VALUE[field])]));
}
add('action-set-payee-internal', 'action-stored', 'A set action stored with the internal field name description.',
  rule([cond('notes', 'is')], [{ op: 'set', field: 'description', value: 'payee-1', type: 'id' }]));
add('action-set-account-internal', 'action-stored', 'A set action stored with the internal field name acct.',
  rule([cond('notes', 'is')], [{ op: 'set', field: 'acct', value: 'account-1', type: 'id' }]));
add('action-set-category-null', 'action-stored', 'A set category action with no category.', rule([cond('description', 'is')], [setAction('category', null)]));
add('action-set-notes-empty', 'action-stored', 'A set notes action with an empty text.', rule([cond('description', 'is')], [setAction('notes', '')]));
add('action-set-notes-null', 'action-stored', 'A set notes action with null.', rule([cond('description', 'is')], [setAction('notes', null)]));
add('action-set-amount-text', 'action-stored', 'A set amount action holding text.', rule([cond('description', 'is')], [setAction('amount', '2500')]));
add('action-set-amount-null', 'action-stored', 'A set amount action holding null.', rule([cond('description', 'is')], [setAction('amount', null)]));
add('action-set-amount-fraction', 'action-stored', 'A set amount action holding a fraction.', rule([cond('description', 'is')], [setAction('amount', 12.5)]));
add('action-set-cleared-false', 'action-stored', 'A set cleared false action.', rule([cond('description', 'is')], [setAction('cleared', false)]));
add('action-set-cleared-text', 'action-stored', 'A set cleared action holding text.', rule([cond('description', 'is')], [setAction('cleared', 'true')]));
add('action-set-date-month', 'action-stored', 'A set date action holding a month.', rule([cond('description', 'is')], [setAction('date', '2026-10')]));
add('action-set-date-invalid', 'action-stored', 'A set date action holding a bad date.', rule([cond('description', 'is')], [setAction('date', '2026-13-45')]));
add('action-set-date-empty', 'action-stored', 'A set date action holding nothing.', rule([cond('description', 'is')], [setAction('date', '')]));
add('action-set-unknown-field', 'action-stored', 'A set action on a field Actual cannot set.', rule([cond('description', 'is')], [{ op: 'set', field: 'memo', value: 'x', type: 'string' }]));
add('action-set-transfer-field', 'action-stored', 'A set action on transfer.', rule([cond('description', 'is')], [{ op: 'set', field: 'transfer', value: true, type: 'boolean' }]));
add('action-set-no-type', 'action-stored', 'A set action without a type.', rule([cond('description', 'is')], [{ op: 'set', field: 'notes', value: 'x' }]));
add('action-set-wrong-type', 'action-stored', 'A set notes action with an id type.', rule([cond('description', 'is')], [{ op: 'set', field: 'notes', value: 'x', type: 'id' }]));
add('action-set-no-field', 'action-stored', 'A set action with no field.', rule([cond('description', 'is')], [{ op: 'set', value: 'x', type: 'string' }]));
add('action-set-number-for-id', 'action-stored', 'A set category action holding a number.', rule([cond('description', 'is')], [setAction('category', 5)]));
add('action-set-formula', 'action-stored', 'A set notes action with a formula.',
  rule([cond('description', 'is')], [{ op: 'set', field: 'notes', value: null, type: 'string', options: { formula: '=notes' } }]));
add('action-set-template', 'action-stored', 'A set notes action with a template.',
  rule([cond('description', 'is')], [{ op: 'set', field: 'notes', value: 'x', type: 'string', options: { template: '{{notes}}' } }]));
add('action-set-split-index-zero', 'action-stored', 'A set action with splitIndex 0.',
  rule([cond('description', 'is')], [{ ...setAction('notes', 'x'), options: { splitIndex: 0 } }]));
add('action-set-split-index-one', 'action-stored', 'A set notes action on split 1.',
  rule([cond('description', 'is')], [{ ...setAction('notes', 'x'), options: { splitIndex: 1 } }]));
add('action-prepend', 'action-stored', 'A prepend-notes action.', rule([cond('description', 'is')], [prepend('A: ')]));
add('action-append', 'action-stored', 'An append-notes action.', rule([cond('description', 'is')], [append(' [done]')]));
add('action-prepend-empty', 'action-stored', 'A prepend-notes action with an empty text.', rule([cond('description', 'is')], [prepend('')]));
add('action-append-null', 'action-stored', 'An append-notes action with null.', rule([cond('description', 'is')], [append(null)]));
add('action-prepend-with-field', 'action-stored', 'A prepend-notes action that also names a field.', rule([cond('description', 'is')], [{ op: 'prepend-notes', field: 'notes', value: 'A', type: 'string' }]));
add('action-append-number', 'action-stored', 'An append-notes action holding a number.', rule([cond('description', 'is')], [append(5)]));
add('action-delete', 'action-stored', 'A delete-transaction action with no value.', rule([cond('description', 'is')], [{ op: 'delete-transaction' }]));
add('action-delete-null', 'action-stored', 'A delete-transaction action with a null value.', rule([cond('description', 'is')], [{ op: 'delete-transaction', value: null }]));
add('action-delete-typed', 'action-stored', 'A delete-transaction action with a value and type.', rule([cond('description', 'is')], [{ op: 'delete-transaction', value: 'x', type: 'string' }]));
add('action-link-schedule', 'action-stored', 'A link-schedule action.', rule([cond('description', 'is')], [{ op: 'link-schedule', value: 'schedule-1' }]));
add('action-link-schedule-typed', 'action-stored', 'A link-schedule action with a type.', rule([cond('description', 'is')], [{ op: 'link-schedule', value: 'schedule-1', type: 'id' }]));
add('action-split-fixed-amount', 'action-stored', 'A fixed-amount split allocation.',
  rule([cond('description', 'is')], [{ op: 'set-split-amount', value: 1000, options: { method: 'fixed-amount', splitIndex: 1 } }]));
add('action-split-fixed-percent', 'action-stored', 'A fixed-percent split allocation.',
  rule([cond('description', 'is')], [{ op: 'set-split-amount', value: 50, options: { method: 'fixed-percent', splitIndex: 1 } }]));
add('action-split-fixed-percent-text', 'action-stored', 'A fixed-percent split allocation holding text.',
  rule([cond('description', 'is')], [{ op: 'set-split-amount', value: '25.5', options: { method: 'fixed-percent', splitIndex: 1 } }]));
add('action-split-remainder', 'action-stored', 'A remainder split allocation.',
  rule([cond('description', 'is')], [{ op: 'set-split-amount', value: null, options: { method: 'remainder', splitIndex: 2 } }]));
add('action-split-with-fields', 'action-stored', 'Split allocations with a category set on each split.',
  rule([cond('description', 'is')], [
    { op: 'set-split-amount', value: 1000, options: { method: 'fixed-amount', splitIndex: 1 } },
    { ...setAction('category', 'cat-1'), options: { splitIndex: 1 } },
    { op: 'set-split-amount', value: null, options: { method: 'remainder', splitIndex: 2 } },
    { ...setAction('category', 'cat-2'), options: { splitIndex: 2 } },
  ]));
add('action-split-formula', 'action-stored', 'A formula split allocation.',
  rule([cond('description', 'is')], [{ op: 'set-split-amount', value: null, options: { method: 'formula', formula: '=amount / 2', splitIndex: 1 } }]));
add('action-split-no-method', 'action-stored', 'A split allocation with no method.',
  rule([cond('description', 'is')], [{ op: 'set-split-amount', value: 1000, options: { splitIndex: 1 } }]));
add('action-split-unknown-method', 'action-stored', 'A split allocation with a method Actual does not have.',
  rule([cond('description', 'is')], [{ op: 'set-split-amount', value: 1000, options: { method: 'half', splitIndex: 1 } }]));
add('action-unknown-op', 'action-stored', 'An action with an operation Actual does not have.', rule([cond('description', 'is')], [{ op: 'rename', value: 'x' }]));
add('action-two', 'action-stored', 'Two actions on the parent.', rule([cond('description', 'is')], [setAction('category', 'cat-1'), prepend('A: ')]));
add('action-same-field-twice', 'action-stored', 'Two set actions on the same field.', rule([cond('description', 'is')], [setAction('category', 'cat-1'), setAction('category', 'cat-2')]));

const ACTION_START = [
  ['set-category', setAction('category', 'cat-1')],
  ['set-notes', setAction('notes', 'memo')],
  ['set-amount', setAction('amount', 2500)],
  ['prepend', prepend('A: ')],
  ['append', append('Z')],
  ['delete', { op: 'delete-transaction' }],
];
for (const [name, action] of ACTION_START) {
  for (const target of ACTION_OPS) {
    if (target === action.op) continue;
    add(`action-op-${name}-to-${target}`, 'action-change', `Change a ${name} action's operation to ${target}.`,
      rule([cond('description', 'is')], [action]), [actionOpStep(0, target), SAVE]);
  }
}
for (const from of ['category', 'notes']) {
  for (const to of [...ACTION_FIELDS, 'payee_name']) {
    if (to === from) continue;
    add(`action-field-${from}-to-${to.replace('_', '-')}`, 'action-change', `Change a set ${from} action's field to ${to}.`,
      rule([cond('description', 'is')], [setAction(from, SET_VALUE[from])]), [actionFieldStep(0, to), SAVE]);
  }
}
add('action-field-same', 'action-change', 'Choose the same set field again.',
  rule([cond('description', 'is')], [setAction('notes', 'memo')]), [actionFieldStep(0, 'notes'), SAVE]);
add('action-field-internal-payee', 'action-change', 'A set action stored as description changed to notes.',
  rule([cond('notes', 'is')], [{ op: 'set', field: 'description', value: 'payee-1', type: 'id' }]), [actionFieldStep(0, 'notes'), SAVE]);
add('action-op-then-back', 'action-change', 'Set to prepend-notes and back to set clears the value.',
  rule([cond('description', 'is')], [setAction('notes', 'memo')]), [actionOpStep(0, 'prepend-notes'), actionOpStep(0, 'set'), SAVE]);
add('action-choices', 'action-choices', 'The operation and field selects of a set action.',
  rule([cond('description', 'is')], [setAction('notes', 'memo')]), [SAVE], { choices: 'action' });
add('action-choices-split', 'action-choices', 'The field select of a set action on a split.',
  rule([cond('description', 'is')], [{ ...setAction('notes', 'memo'), options: { splitIndex: 1 } }]), [SAVE], { choices: 'action' });
add('action-choices-prepend', 'action-choices', 'The operation select of a prepend-notes action.',
  rule([cond('description', 'is')], [prepend('A')]), [SAVE], { choices: 'action' });

// --- Several edits in one session -----------------------------------------------------------

add('session-payee-to-amount-between', 'session', 'Change a payee condition to amount, then to isbetween, then save.',
  rule([cond('description', 'is')], defaultActions), [fieldStep(0, 'amount'), opStep(0, 'isbetween'), SAVE]);
add('session-between-and-back', 'session', 'amount is to isbetween and back to gt.',
  rule([cond('amount', 'is', 7000)], defaultActions), [opStep(0, 'isbetween'), opStep(0, 'gt'), SAVE]);
add('session-oneof-roundtrip', 'session', 'payee is to oneOf and back to is.',
  rule([cond('description', 'is')], defaultActions), [opStep(0, 'oneOf'), opStep(0, 'is'), SAVE]);
add('session-two-conditions', 'session', 'Edit the second of two conditions.',
  rule([cond('description', 'is'), cond('amount', 'gt', 5000)], defaultActions), [opStep(1, 'isbetween'), SAVE]);
add('session-two-actions', 'session', 'Edit the second of two actions.',
  rule([cond('description', 'is')], [setAction('category', 'cat-1'), setAction('notes', 'memo')]), [actionOpStep(1, 'append-notes'), SAVE]);
add('session-unavailable-then-valid', 'session', 'A step that cannot be taken, then a valid one.',
  rule([cond('notes', 'is', 'rent')], defaultActions), [opStep(0, 'oneOf'), opStep(0, 'contains'), SAVE]);
add('session-save-twice', 'session', 'Save, change the operator, save again.',
  rule([cond('notes', 'is', 'rent')], defaultActions), [SAVE, opStep(0, 'contains'), SAVE]);

export const CASES = cases;

// Direct calls to Actual's shared functions and label tables; recorded once, compared with Actualist's
// own tables where it has one.
export const SHARED_FIELDS = [
  'imported_payee', 'payee', 'payee_name', 'date', 'notes', 'amount', 'category', 'category_group', 'account', 'cleared',
  'reconciled', 'saved', 'transfer', 'parent', 'memo',
];
export const SHARED_OPS = [
  'is', 'isNot', 'oneOf', 'notOneOf', 'contains', 'doesNotContain', 'matches', 'hasTags', 'hasAnyTag', 'gt', 'gte', 'lt', 'lte',
  'isapprox', 'isbetween', 'onBudget', 'offBudget', 'and', 'startsWith',
];
export const LABEL_FIELDS = [
  'imported_payee', 'payee_name', 'account', 'category', 'category_group', 'date', 'payee', 'notes', 'amount', 'amount-inflow',
  'amount-outflow', 'cleared', 'reconciled', 'transfer',
];
export const LABEL_OPS = [
  'is', 'isNot', 'oneOf', 'notOneOf', 'contains', 'doesNotContain', 'matches', 'hasTags', 'hasAnyTag', 'gt', 'gte', 'lt', 'lte',
  'isapprox', 'isbetween', 'onBudget', 'offBudget',
];
export const LABEL_ACTIONS = ['set', 'prepend-notes', 'append-notes', 'delete-transaction', 'link-schedule', 'set-split-amount'];
export const PARSE_ITEMS = [
  { type: 'number', value: 5 },
  { type: 'number', value: null },
  { type: 'number', value: { num1: 1, num2: 2 } },
  { type: 'string', value: null },
  { type: 'string', value: 'x' },
  { type: 'string', value: ['a'] },
  { type: 'boolean', value: null },
  { type: 'boolean', value: true },
  { type: 'id', value: 'x' },
  { type: 'date', value: '2026-10-15' },
  { type: 'date', value: null },
  { type: 'string', value: 'x', error: 'no-null', inputKey: 'k' },
  { op: 'set-split-amount', value: 5, options: { method: 'fixed-amount', splitIndex: 1 } },
  { op: 'set-split-amount', value: '12.5', options: { method: 'fixed-percent', splitIndex: 1 } },
  { op: 'set-split-amount', value: null, options: { method: 'remainder', splitIndex: 1 } },
  { op: 'set-split-amount', value: 0, options: { method: 'fixed-percent', splitIndex: 1 } },
];
export const MAKE_VALUE_ITEMS = [
  [5, { op: 'is', type: 'number' }],
  [null, { op: 'is', type: 'number' }],
  [null, { op: 'is', type: 'string' }],
  [null, { op: 'oneOf', type: 'id' }],
  ['a', { op: 'oneOf', type: 'id' }],
  [['a'], { op: 'oneOf', type: 'id' }],
  [null, { op: 'notOneOf', type: 'string' }],
  ['x', { op: 'is', type: 'string' }],
  [0, { op: 'is', type: 'id' }],
];
export const FIELD_ERROR_TYPES = [
  'date-format', 'no-null', 'no-empty-array', 'no-empty-string', 'not-string', 'not-boolean', 'not-number', 'invalid-field',
  'invalid-template', 'internal', 'unknown-type',
];
export const SORT_NUMBERS = [[1, 2], [2, 1], [3, 3], [-5, 5], [5, -5], [0, -1], [0.5, 0.25]];
export const DESERIALIZE_FIELDS = ['amount-inflow', 'amount-outflow', 'amount', 'payee'];
export const RANGE_VECTORS = [
  { type: 'number', value: 5 }, { type: 'number', value: null }, { type: 'number', value: { num1: 3 } },
  { type: 'number', value: { num2: 4 } }, { type: 'number', value: { num1: '3', num2: 9 } }, { type: 'number', value: { num1: 9, num2: 3 } },
  { type: 'number', value: undefined }, { type: 'date', value: '2026-01-01' }, { type: 'date', value: null }, { type: 'date', value: { num1: '', num2: '2026-02-02' } },
  { type: 'date', value: { num1: '2026-03-03' } }, { type: 'date', value: { num2: '2026-04-04' } }, { type: 'date', value: { num1: 5, num2: 6 } },
  { field: 'date', value: '2026-05-05' }, { field: 'amount', value: 8 }, { value: 8 },
];

// Cases made of direct calls to shared functions or label tables; generate.mjs fills their records.
export const SHARED_CASES = [
  { id: 'shared-type-table', description: "FIELD_TYPES, getValidOps and isValidOp for every field and operator." },
  { id: 'shared-parse-unparse', description: 'parse and unparse of condition and action items.' },
  { id: 'shared-make-value', description: 'makeValue for each operator and type.' },
  { id: 'shared-field-errors', description: 'getFieldError for each error type the server returns.' },
  { id: 'shared-sort-numbers', description: 'sortNumbers.' },
  { id: 'shared-deserialize-field', description: 'deserializeField for the amount direction fields.' },
  { id: 'shared-ranges', description: 'rangeForCondition and normalizeConditionRange for half-formed isbetween values.' },
  { id: 'labels-fields', description: "The editor's label for each condition field (mapField)." },
  { id: 'labels-ops', description: "The editor's label for each operator (friendlyOp), and its date wording." },
  { id: 'labels-actions', description: "The editor's label for each action (friendlyOp)." },
];

const sharedReason = 'Actualist has no counterpart function: the editor state is a Codable draft. The same behavior is replayed by the ops-, op-, field-, load- and stored- cases, which go through the real editor.';
export const ORACLE_ONLY = [
  ...CASES.filter(item => item.family === 'action-choices').map(item => ({
    id: item.id,
    reason: "Actualist's action operation and field lists are literals in RuleActionEditor's SwiftUI body, with no production seam to read them from.",
  })),
  { id: 'shared-type-table', reason: sharedReason },
  { id: 'shared-parse-unparse', reason: sharedReason },
  { id: 'shared-make-value', reason: sharedReason },
  { id: 'shared-field-errors', reason: 'Actualist shows no per-row validation message: Save is disabled while a rule cannot be saved. The saved- blocking states are compared instead.' },
  { id: 'shared-sort-numbers', reason: sharedReason },
  { id: 'shared-deserialize-field', reason: sharedReason },
  { id: 'shared-ranges', reason: sharedReason },
  ...SHARED_CASES.filter(item => item.id.startsWith('labels-')).map(item => ({
    id: item.id,
    reason: 'Rule editor wording is not a parity contract. The field, operator and action values are replayed elsewhere.',
  })),
];
