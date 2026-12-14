# Category learning parity harness

Compares the payee category rules Actualist learns after a transaction write with what the pinned
Actual (`config/parity/oracle-pin.json`) learns for the same call: `updateCategoryRules` and
`getProbableCategory` in `transaction-rules.ts`, reached through `batchUpdateTransactions`.
Actualist's counterpart is `CategoryLearningSQL.categoryLearningRuleMessages`, which
`ActionLogSQL.finishActionLogCommit` runs for the rows an editor or single-row categorize write
names.

Domain: `category-learning` in `config/parity/domains.json`. Fixture:
`ActualistTests/Fixtures/ActualCore26_12_0/CategoryLearning/`
(`category-learning-contract.json`, `category-learning-manifest.json`).

```sh
set -a; . scripts/lib/lab.env; set +a
node scripts/category-learning-parity/generate.mjs           # regenerate the fixture
node scripts/category-learning-parity/generate.mjs --check   # fail on drift
node scripts/category-learning-parity/verify.mjs             # no oracle needed
scripts/test.sh unit CategoryLearningOracleReplayTests
```

## What runs upstream

`oracle-runner.template` is written into a git-ignored scratch folder of the oracle's loot-core
package (`scripts/parity/lib/oracle-scratch.mjs`), run once with vitest on an offline in-memory
database, and removed. For each case in `cases.mjs` it seeds one world (an on-budget main and target
account, an off-budget, a closed and a deleted account, payees including one with `learn_categories`
off and a transfer payee to the off-budget account, five categories), then the case's transactions
(through `insertTransaction`; a transfer through the `added` handler so Actual makes the second
leg), rules (`Rule.serialize()` into `insertRule`) and schedules (`createSchedule`), and applies
deletions and merges (`deleteCategory` with a transfer, `deletePayee`, `mergePayees`, `deleteRule`).
It then makes the client's call and records the `rules` CRDT messages, the seeded tables before and
the transaction and rule rows after.

`learnCategories` is what the desktop table and the mobile editor send: the `learn-categories`
preference, true when unset (`TransactionList.tsx`, `TransactionEdit.tsx`). A case may store the
preference as `false`. The reconciliation adjustment (`reconciliation.ts`) and the schedule post
(`postTransactionForSchedule`) send none. The `categorize-many` case sends the preference for
several rows, as the API and the importers do; the desktop batch menu sends none for any row, and
the transactions domain checks that Actualist's batch categorize learns nothing.

| Call | Handlers |
| --- | --- |
| `add` | `transactions-batch-update` `added` |
| `update`, `categorize`, `split-child` | `transactions-batch-update` `updated` |
| `categorize-many` | `transactions-batch-update` `updated`, several rows |
| `delete` | `transactions-batch-update` `deleted` |
| `split-add` | the family `shared/transactions` `splitTransaction` builds, added |
| `split-edit` | `transactions-batch-update` `updated` with the changed fields of a stored family, and `added` for a new line |
| `reconcile-adjustment` | `rules-run` then `transactions-batch-update` `added` |
| `schedule-post` | `schedule/post-transaction` |

Dates: the oracle's test clock is 2017-01-01, so rows sit in 2016. A `todayRelative` case moves every
day by the distance from 2017-01-01 to the replay's today, because the window's upper bound and the
adjustment's date are taken from today.

## Normalization

Minted ids (`id1`, ...) are renamed by role: a seeded transfer's second leg `<row id>-pair`, a
seeded schedule's rule `rule-<schedule id>` and next-date row `<schedule id>-next`, a rule the call
creates `rule-new-<payee id>`, a transaction the call mints `txn-paired` (`txn-new` for a posted
schedule). Amounts and dates are never normalized.

## Swift side

`CategoryLearningOracleReplayTests` (with `CategoryLearningOracleReplaySupport`) seeds a starter
budget with exactly the rows, rules and preferences Actual held before the call, opens a
`LocalFirstActualStore` on it and runs the production path:

| Call | Production path |
| --- | --- |
| `add`, `split-add` | `TransactionEditorViewModel` as the Add Transaction sheet drives it (a payee pick runs the rule preview, a split goes through `beginSplit` and the split rows), saved with `createTransactionAndRefresh` |
| `update`, `split-child` | the same view model on the stored row, saved with `updateTransactionAndRefresh` |
| `categorize` | `categorizeTransactionAndRefresh` (the Uncategorized list) |
| `categorize-many` | no screen learns from several rows; the rows are named to the write core (`commitUserActionPlan`) every learning write goes through |
| `delete` | `deleteTransactionAndRefresh` |
| `reconcile-adjustment` | `ReconciliationWorkflows.createReconciliationAdjustmentAndRefresh` |
| `split-edit` | the view model on the stored parent: line amounts, an added line or the parent's payee, saved with `updateTransactionAndRefresh` |
| `schedule-post` | `SchedulePostingSQL.postScheduleOccurrence` with the draft the schedule workflow builds, as a manual post (the workflow itself needs a server sync first) or, with `automatic`, as the daily run |

Transactions are seeded in the case's own order, as Actual inserted them (the fixture lists them by
id), so a read that left rows tied on date and sort order in scan order would not match Actual.

Compared, strictly: the stored rules (stage, join, conditions and actions as parsed JSON,
tombstone), the effective rule writes (the last value per cell, only where it differs from the
seeded cell), and the transaction rows (account, date, amount, payee, category, tombstone, parent
and child flags). Differences are registered in `config/parity/known-divergences.json`
(OP-156 and OP-266). OP-156 is intended: learning never counts a payee "is not" rule,
which Actual rewrites. Learning skips rules that Actualist cannot round-trip. A category setter
with `splitIndex: 0` is supported. The `rule-action-options-kept` case checks preservation of an
empty options object. It does not exercise an explicit split index.

## Coverage of the upstream branches

Every branch of `getProbableCategory` and `updateCategoryRules` is reached by a case except:

- `getIsSetterRules` with `condValue` or `actionValue` undefined, and `getOneOfSetterRules` with
  `actionValue` or `condValue` null: `updateCategoryRules` always passes both.
- `winner` is never null in `getProbableCategory`: the function is only called with a non-empty
  list.

V8 coverage could not be collected: the oracle checkout has no `@vitest/coverage-v8`.

## Not in the fixture

- Bank Sync and import (`addTransactions` with `learnCategories`, `api/transactions-add`, the YNAB
  importers): no Actualist path sends it. Bank Sync is the bank-sync-matching domain.
- Learning from a transaction the rules turn into a split; the splits domain owns rule splits.
