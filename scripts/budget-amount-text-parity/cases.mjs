// The budget-amount-text plan: the headline amount of a budget month and how the money format is set.
// Pure input, no expectations; the runner renders Actual's own mobile budget page header and records the
// label and amount text it shows. Sources are listed in README.md.
export const TIME_ZONE = 'UTC';

// `offset`: months from the current month (0 is the current month, -1 the previous one). Actual shows
// the projected savings for the current month and later, the saved or overspent total before it.
const envelope = (id, toBudget, { hideFraction = false, numberFormat = 'comma-dot', offset = 0, currencyCode } = {}) => ({
  id, kind: 'envelope', input: { budgetType: 'envelope', toBudget, hideFraction, numberFormat, offset,
    ...(currencyCode === undefined ? {} : { currencyCode }) },
});

const tracking = (id, amount, { offset, hideFraction = false, numberFormat = 'comma-dot' }) => ({
  id, kind: 'tracking', input: { budgetType: 'tracking', amount, hideFraction, numberFormat, offset },
});

export const CASES = [
  envelope('envelope-positive', 123456),
  envelope('envelope-zero', 0),
  envelope('envelope-negative', -5000),
  envelope('envelope-one-cent', 1),
  envelope('envelope-minus-one-cent', -1),
  envelope('envelope-large', 123456789),
  envelope('envelope-large-negative', -123456789),
  envelope('envelope-past-month', 20000, { offset: -2 }),
  envelope('envelope-hide-fraction-positive', 123456, { hideFraction: true }),
  envelope('envelope-hide-fraction-rounds-up', 123499, { hideFraction: true }),
  envelope('envelope-hide-fraction-small-negative', -40, { hideFraction: true }),
  envelope('envelope-hide-fraction-small-positive', 40, { hideFraction: true }),
  envelope('envelope-hide-fraction-half', 150, { hideFraction: true }),
  envelope('envelope-hide-fraction-negative-half', -50, { hideFraction: true, numberFormat: 'dot-comma' }),
  envelope('envelope-dot-comma', 123456, { numberFormat: 'dot-comma' }),
  envelope('envelope-space-comma', 123456789, { numberFormat: 'space-comma' }),
  envelope('envelope-apostrophe-dot', 123456789, { numberFormat: 'apostrophe-dot' }),
  envelope('envelope-indian-grouping', 123456789, { numberFormat: 'comma-dot-in' }),
  envelope('envelope-yen', 12345678, { numberFormat: 'dot-comma', currencyCode: 'JPY' }),
  envelope('envelope-yen-rounds-to-zero', -49, { currencyCode: 'JPY' }),
  tracking('tracking-projected-positive', 50000, { offset: 0 }),
  tracking('tracking-projected-negative', -50000, { offset: 0 }),
  tracking('tracking-projected-zero', 0, { offset: 0 }),
  tracking('tracking-future-projected', 30000, { offset: 2 }),
  tracking('tracking-saved-positive', 50000, { offset: -1 }),
  tracking('tracking-overspent', -50000, { offset: -1 }),
  tracking('tracking-saved-zero', 0, { offset: -1 }),
  tracking('tracking-saved-one-cent', 1, { offset: -1 }),
  tracking('tracking-overspent-one-cent', -1, { offset: -1 }),
  tracking('tracking-overspent-hide-fraction-small', -40, { offset: -1, hideFraction: true }),
  tracking('tracking-saved-hide-fraction-small', 40, { offset: -1, hideFraction: true }),
  tracking('tracking-projected-hide-fraction', 123456, { offset: 0, hideFraction: true }),
];
