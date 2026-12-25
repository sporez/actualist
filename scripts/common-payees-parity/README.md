# Common payees parity harness

Oracle for Actual's `common-payees-get` handler (`getCommonPayees`, loot-core `db/index.ts`): which
payees the payee autocomplete suggests first, and in what order. Generated from Actual's own handlers
at the pinned release (`config/parity/oracle-pin.json`, v26.12.0). Actualist's counterpart is the order
`PayeeSQL.fetchPayees` gives the payee picker.

Domain: `common-payees` in `config/parity/domains.json`. Fixture:
`ActualistTests/Fixtures/ActualCore26_12_0/CommonPayees/`
(`common-payees-contract.json`, `common-payees-manifest.json`).

```sh
ACTUALIST_PARITY_ORACLE_ROOT=<clean checkout of the pinned tag> node scripts/common-payees-parity/generate.mjs [--check]
node scripts/common-payees-parity/verify.mjs
```

The oracle checkout must be at the pinned commit with a clean tree and `yarn install` done. The runner
lives in a git-ignored scratch folder of the loot-core package and is removed afterwards
(`scripts/parity/lib/oracle-scratch.mjs`, `scripts/parity/lib/oracle-harness.mjs`). Synthetic data only.

## What runs

`oracle-runner.template` seeds each case's accounts, payees and transactions through upstream's db
functions on an offline database, then calls the real `common-payees-get` and `payees-get` handlers.
`getCommonPayees` counts a payee's live transactions dated after 12 weeks before today (any account,
split parents and children included, payee merges followed), skips payees with an empty name (one space counts), orders by
count, then transfer payees, then name, and returns ten. Under `IS_TESTING` Actual's clock is
2017-01-01, so seeded dates are offsets from that day; the replay dates its rows from the real day
by the same offsets (`offsets` in each case).

20 cases (19 replayed, one oracle-only): frequency order, ties (by name, by id against name, by case, at the tenth place), the
window edge (83, 84 and 85 days), counts that only recent use changes, the limit of ten, a transfer
payee, a space as a name, deleted payees and transactions, a merged payee, a split, off-budget and
closed accounts, future dates, transactions without a payee. `favorite-ignored` is oracle-only: the
handler ignores the favorite flag and Actual's autocomplete puts favorites first in client code
(`getPayeeSuggestions`).

## Swift replay

`CommonPayeesOracleReplayTests` seeds the case's tables and compares the order `PayeeSQL.fetchPayees`
returns with Actual's common payees followed by the remaining listed payees in `payees-get` order. The
picker is the whole list, so a payee Actualist ranks that Actual does not, or the reverse, shows as a
different order. The picker's 5-suggestion cap and name sort of the suggestions are client code in
Actual and are not compared. Difference from Actual: OP-254.
