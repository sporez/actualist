# Split editor parity harness

Oracle for the split editor's actions: splitting a transaction, adding and deleting splits,
deleting the whole transaction, changing a split transaction's payee, account, cleared state or
note, and editing splits (including transfers). It records what Actual shows after each action and
what it stores. Generated from Actual's own code at the pinned release
(`config/parity/oracle-pin.json`, v26.12.0). Actualist's counterpart is
`TransactionEditorViewModel` with `TransactionSplitEditorState`.

Domain: `split-editor` in `config/parity/domains.json`. Fixture:
`ActualistTests/Fixtures/ActualCore26_12_0/SplitEditor/` (`split-editor-contract.json`,
`split-editor-manifest.json`). The `splits` domain compares the `shared/transactions` functions on
their own, and `split-distribute` the Distribute button; neither is repeated here.

```sh
ACTUALIST_PARITY_ORACLE_ROOT=<clean checkout of the pinned tag> node scripts/split-editor-parity/generate.mjs [--check]
node scripts/split-editor-parity/verify.mjs
```

The oracle checkout must be at the pinned commit with a clean tree and `yarn install` done. It is
checked before and after the run. Each runner and its config go into a git-ignored folder of its
package (`scripts/parity/lib/oracle-scratch.mjs`) and are removed afterwards. Synthetic data only.

## Which client runs which function

| Action | Mobile web (`TransactionEdit`) | Desktop register |
| --- | --- | --- |
| Split | `splitTransaction` with `makeEmptySplitSubtransactions`; saved with the page's save | the category list's Split entry, `TransactionList.onSplit`, the same call, saved at once |
| Add split | the footer's "Add new split", `addSplitTransaction`; offered only while the splits do not add up and none is empty | the Add Split button or Enter, `TransactionList.onAddSplit`, the same call |
| Delete a split | "Delete split", `deleteTransaction`; the deletion is sent at once, the parent's change with the save | a selected row's Delete, `useTransactionBatchActions().onBatchDelete`, the same function, all sent at once |
| Delete the transaction | "Delete transaction", `deleteTransaction` | the same batch delete |
| Unsplit | delete every split | also the Unsplit menu, `makeAsNonChildTransactions` |

Both clients keep a split with one split when one of two is deleted: `deleteTransaction` unsplits
only when the last split goes.

The mobile page offers no save while the splits do not add up; the desktop register stores the
split with its error. The mobile page offers Split for a transfer or off-budget transaction; the
register's category cell is read-only there, so it offers none.

## What runs

1. **Seed** (`server.template`, loot-core, offline database): the world and each case's rows
   through `db.insert*`, a split parent's error by `recalculateSplit`; it records the rows and what
   the client's reads return (`get-categories`, `payees-get`, accounts, the grouped transaction
   query).
2. **Client** (`client.template`, desktop-client): mobile cases render the real `TransactionEdit`
   page and use its own controls. Pickers and confirmations are modals, answered through the
   callbacks the page put on them. Desktop cases call `onBatchDelete`. Only the connection is
   mocked; `rules-run` returns the transaction unchanged. Every `transactions-batch-update` is
   recorded.
3. **Persist** (`server.template`): each case reseeded, the recorded calls sent to the real handler,
   the rows recorded.

`cases.mjs` is the plan and `normalize.mjs` turns what was recorded into the comparison form; the
manifest lists the normalizations.

## Swift replay

`SplitEditorOracleReplayTests` (through `SplitEditorOracleReplay`) seeds the same rows, drives
`TransactionEditorViewModel` with the intents each control calls and saves through the store. A stored
transaction is opened from the Spending feed (`AccountTransactionsViewModel.showEditor`), so the replay
covers the category text the feed hands the editor. The world has a category named Uncategorized, the
label of a row without one: `notes-edit-without-category` edits only the note of such a row, and
`category-named-uncategorized-chosen` picks that category. It compares:

- **States** (mobile cases), on opening and after every step: whether the transaction is split,
  each split's amount, payee, category and note, the payee and category shown, the account, the
  amount left and whether Split is offered. An attempted save of an unbalanced split is
  unavailable; the draft stays open and the persisted rows remain unchanged.
- **Stored rows** of every case ending in a save or a delete: every transaction row's account,
  date, amount, payee, category, note, cleared, reconciled, starting balance flag, parent and child
  flags, parent link, transfer link, split sort order, presence of a sort order on new transfer legs,
  split error and deletion; whether the last
  step saved, and whether a reconciled warning was shown.

A mobile whole-transaction delete uses `deleteTransactionAndRefresh`. Desktop deletes
use the batch review and commit, which can leave the remaining split lines unbalanced.

Not compared: a parent's stored category (Actual's views read null), the parent's `sort_order`
(Actual's clock), CRDT message order and rewritten unchanged values, the order of confirmations,
the footer wording or when Add Split is offered, rules run
while editing, History and undo, the desktop table's own split controls (same functions), the Unsplit
menu (no Actualist counterpart), and Fill Remaining (`split-distribute`).

The retained new-transaction save difference is registered in `config/parity/known-divergences.json` (OP-185).
