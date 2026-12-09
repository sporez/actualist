# Uncategorized count parity harness

Oracle for which transactions Actual counts as uncategorized: the count in its title bar and the
Uncategorized transaction list (`/categories/uncategorized` on the desktop, the Uncategorized page on
mobile). Generated from Actual's own code at the pinned release (`config/parity/oracle-pin.json`,
v26.12.0). Actualist's counterpart is the Budget screen's count
(`TransactionReadSQL.fetchUncategorizedTransactionCount`) and the Uncategorized sheet
(`TransactionWorkflows.uncategorizedTransactions`).

Domain: `uncategorized-count` in `config/parity/domains.json`. Fixture:
`ActualistTests/Fixtures/ActualCore26_12_0/UncategorizedCount/`
(`uncategorized-count-contract.json`, `uncategorized-count-manifest.json`).

```sh
ACTUALIST_PARITY_ORACLE_ROOT=<clean checkout of the pinned tag> node scripts/uncategorized-count-parity/generate.mjs [--check]
node scripts/uncategorized-count-parity/verify.mjs
```

The oracle checkout must be at the pinned commit with a clean tree and `yarn install` done. It is checked
before and after the run. Each runner and its config go into a git-ignored folder of its package
(`scripts/parity/lib/oracle-scratch.mjs`) and are removed afterwards. The shared run, contract and
manifest plumbing is `scripts/parity/lib/oracle-harness.mjs`. Synthetic data only.

## What runs

1. **Queries** (`queries-runner.template`, desktop-client): the serialized queries Actual's code builds:
   `bindings.uncategorizedCount` and `uncategorizedBalance` (`spreadsheet/bindings.ts`, bound by
   `Titlebar`'s `UncategorizedButton`), the mobile list (`UncategorizedTransactions`, with
   `splits: 'inline'`) and the desktop list (`queries.transactions('uncategorized')`).
2. **Counts** (`count-runner.template`, loot-core): one synthetic world (five accounts: on-budget,
   a second on-budget, off-budget, closed, deleted; transfer payees to each and to an account with
   no row, one merged payee;
   live, deleted-with-transfer and deleted categories) seeded through `db.insert*` on an offline
   database, then 28 transactions, one per situation (see `cases.mjs`). Each query runs with `aqlQuery`;
   for every transaction the count query is narrowed to that row's id, which gives its membership.

## Cases

28 transaction cases (`counted`, `listedMobile`, `listedDesktop`, the stored category and payee) and two
totals. `total-count` is the count over the whole world with the two lists. `total-balance` is the sum
Actual's mobile list header shows; Actualist shows no total, so it is oracle-only (manifest).

## Swift replay

`UncategorizedCountOracleReplayTests` seeds the contract's `world` (the tables Actual's handlers left)
into a starter-schema budget and compares, per transaction, whether the Uncategorized sheet's list
holds it with Actual's `counted` and `listedMobile`, and for `total-count` the Budget count SQL and the
sorted list with Actual's count and mobile list. The desktop list is recorded, not compared: it is the
grouped register, where a split parent is listed and its children are not.
