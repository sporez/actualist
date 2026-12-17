// CSV batch settings and row choices use the same synthetic budget and rule builders as Bank Sync.
export function addCSVChoiceCases(add, { call, csvTx, row, world, deletedPref, rule, condition, set }) {
  const date = '2026-10-10';
  const amount = -1500;
  const market = 'Synthetic Market';
  const existing = row('ex-1', { date, amount });
  add({
    id: 'named-force-add-transaction',
    description: 'forceAddTransaction inserts even when a row matches',
    setup: world({ transactions: [existing] }),
    call: call('csv', [csvTx(date, amount, market, { forceAddTransaction: true })]),
    tags: ['force-add'],
  });
  add({
    id: 'named-force-add-duplicate',
    description: 'Force a new row for an identical cleared purchase that would otherwise be ignored',
    setup: world({ transactions: [{ ...existing, payee: 'pay-store', imported_payee: market }] }),
    call: call('csv', [csvTx(date, amount, market, { forceAddTransaction: true })]),
    tags: ['force-add'],
  });
  add({
    id: 'named-skip-reserves-match',
    description: 'Skipping the first purchase keeps its match reserved when the second purchase arrives',
    setup: world({ transactions: [{ ...existing, payee: 'pay-store', cleared: false }] }),
    call: call('csv', [
      csvTx(date, amount, market, { skipTransaction: true, notes: 'first' }),
      csvTx(date, amount, market, { notes: 'second' }),
    ]),
    tags: ['skip-transaction'],
  });
  add({
    id: 'named-csv-merge-off',
    description: 'Without merging, a matching purchase runs rules with the original payee spelling',
    setup: world({ transactions: [existing] }),
    rules: [rule('rule-imported', null, [condition('imported_payee', 'is', 'CITY MARKET')], [set('category', 'cat-groceries')])],
    call: call('csv', [csvTx(date, amount, 'CITY MARKET')], { reconcile: false }),
    mustNotLearnRules: true,
    tags: ['no-merge', 'imported-payee-rule'],
  });
  add({
    id: 'named-csv-reimport-off-no-id',
    description: 'An explicit false overrides a true preference, but a CSV row without an ID has no deletion identity',
    setup: world({ transactions: [{ ...existing, payee: 'pay-store', tombstone: true }], prefs: deletedPref('true') }),
    call: call('csv', [csvTx(date, amount, market)], { reimportDeleted: false }),
    tags: ['reimport-deleted'],
  });
}
