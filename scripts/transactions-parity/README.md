# Transactions parity harness (creation and edits)

Compares what Actualist writes when it **creates**, **updates** or **deletes** a
transaction with what the pinned Actual (`config/parity/oracle-pin.json`) writes
for the same action. Split families belong to the splits domain.

## What runs upstream

`oracle-runner.template` is written into a git-ignored scratch folder of the oracle's
loot-core package (`scripts/parity/lib/oracle-scratch.mjs`), run once with vitest on an
offline in-memory database, and removed. For each case in
`matrix.json` it seeds one shared world (two on-budget accounts, two off-budget
accounts, their transfer payees, expense and income categories including
`Starting Balances`) and calls the handlers a client calls:

| Kind | Handlers |
| --- | --- |
| `manual` | `payee-create` (when the case types a new payee) + `transactions-batch-update` `added` |
| `transfer` | `transactions-batch-update` `added` with a transfer payee (transfer.ts adds the paired leg) |
| `import` | `transactions-import` (`reconcileTransactions` insert; CSV and Bank Sync share the insert) |
| `starting-balance` | `account-create` with a balance (account and its transfer payee are dropped; Starting Balance payee and opening row are kept) |

The messages are read back from `messages_crdt`, in write order.

### Edit cases (`editCases`)

Each edit case adds one category (`category-fun`) and one payee (`payee-second`)
to the world. Optional `rules` go through Actual's `insertRule` and the replay
seeds their stored rows so both sides evaluate the same rules. The runner
then inserts its `seed` rows: a plain row through upstream's
`insertTransaction`, a `transfer` row through `transactions-batch-update` `added`
so Actual makes the second leg (`pairReconciled` then reconciles it). It records
the rows, makes the call, and records the messages and the rows again.

| Kind | Call |
| --- | --- |
| `update` | `transactions-batch-update` `updated: [{id, ...changed fields}]` with `learnCategories: true`, as the desktop table and mobile editor send with the default preference; `payee-create` first for a new payee |
| `delete` | `transactions-batch-update` `deleted: [{id}]` |
| `batch` | The diff `useTransactionBatchActions` builds from the selected rows with `shared/transactions`: `categorize` (None is sent as `''`), `clear` (clears all if any is uncleared, skipping reconciled rows) or `delete`. `make-transfer` is the hook's `onSetTransfer` after its reconciled confirmation: both whole rows with each other's transfer payee and link, `runTransfers: false`, and no category when both accounts are on or both off budget. The hook reads the rows with a query that resolves references, so it also stores a deleted schedule or category as null and a merged category as its target; a case's `references` seeds those. No `learnCategories`, as the hook sends none |

The two clients' rules are mirrored in the runner; the manifest hashes the client
sources so a re-pin shows when they change. Learning cases use 2016 dates, because
Actual's test clock is 2017-01-01 and its learning window ends 180 days later.

## Normalization

- Minted ids (`id1`, `id2`, ...) are renamed by role: `txn-paired`, `txn-new`,
  `payee-new`, `acct-new`. The new transaction of a manual or transfer case is
  the explicit id `txn-new`.
- `sort_order` is `<sort-order>` when Actual writes it (its value is the frozen
  clock); only presence is compared.
- Amounts, dates and every other value are never normalized.
- Edit cases: a seeded transfer's second leg is `<row id>-pair`; what the call
  mints is `txn-paired`, `payee-new` or `rule-new`.

## Swift side

`ActualistTests/TransactionCreateOracleReplayTests.swift` (+ `...Support.swift`)
builds a starter budget seeded with the same world and runs the production
writers (`resolveOrCreatePayeeMessages`, `createSimpleTransactionMessages`,
`createTransferTransactionMessages`, `makeBankSyncOpeningBalanceMessages`),
mirroring the store's payee resolution and the import insert draft, then compares
the cells as a multiset. Each difference is attributed to a registered divergence
(`config/parity/known-divergences.json`, OP-86 (intended)); unattributed differences
fail strictly.

The editor rule that an off-budget account carries no category is applied before
the writer, because the editor owns it.

## Swift side, edits

`TransactionEditOracleReplayTests` (replaying through `TransactionEditOracleReplay`)
seeds the world with exactly the payees and transactions Actual held before the
call, opens a `LocalFirstActualStore` on it and runs the production paths:

| Case | Production path |
| --- | --- |
| `update` | `TransactionEditorViewModel`: load the stored row, apply each changed field (a payee change also runs the rule preview), `submit`, and `confirmReconciledMutation` when the save asks for it; it saves through `updateTransactionAndRefresh` |
| `delete` | `deleteTransactionAndRefresh`, with the reconciled review's authorization |
| `batch`, `path: uncategorized` | `categorizeTransactionsAndRefresh` (the Uncategorized list) |
| `batch`, otherwise | `reviewTransactionBatch` and `commitTransactionBatch` (a selection) |

Compared, strictly:

- **Rows** after the call: every transaction (account, date, amount, payee,
  category, notes, cleared, reconciled, transfer link, schedule, tombstone, parent and
  child flags, starting balance flag, imported payee text) and every payee (name,
  transfer account, tombstone). This is the state a user sees. `sort_order` is not
  a row field here: Actual's is its frozen clock.
- **Effective writes**: the last value per cell, kept only where it differs from
  the seeded cell; every cell of a row the call creates starts null. Actual's
  handlers rewrite unchanged cells (`updateTransfer` writes the whole other leg),
  and Actualist writes only what changed, so raw messages are not compared. This
  still catches a missing or extra change, and shows rules and payee mappings the
  call adds. `sort_order` compares by presence, and a rule's `conditions` and
  `actions` compare as parsed JSON.

`update-notes-null` is oracle-only: no Actualist path sends a null note for an
edit.

Not compared: History records, undo, messages that rewrite an unchanged value,
and the order of writes.

## Not in the fixture

- **Schedule posts** (`schedule/post-transaction`): the harness could not make
  the handler resolve the schedule's account in a bare test database, so no
  cells were captured. Posting is covered by the schedules domain
  (`ScheduleOracleReplayTests`, `post-transaction-*`).
- **Bank Sync opening balance with a first download**: replayed through the
  `starting-balance` cases (same `insertTransaction` cells as `account-create`);
  the download-derived amount and date belong to bank-sync-parity.
- **Rule-learning writes on create**: creation cases request no `learnCategories`;
  the edit cases cover learning from an update.
- **Split families**: the splits domain.

## Commands

```sh
set -a; . scripts/lib/lab.env; set +a
node scripts/transactions-parity/generate.mjs           # regenerate the fixture
node scripts/transactions-parity/generate.mjs --check   # fail on drift
node scripts/transactions-parity/verify.mjs             # no oracle needed
scripts/test.sh unit TransactionCreateOracleReplayTests TransactionEditOracleReplayTests
```
