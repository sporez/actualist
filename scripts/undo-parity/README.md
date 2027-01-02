# Undo parity harness

Generates the Undo fixture from Actual's own handlers and `undo()` at the pinned release
(`config/parity/oracle-pin.json`, v26.12.0). This directory holds only the generator side.
`UndoOracleReplayTests` replays every case through the production store and History undo.

- `generate.mjs`: runs the plan inside the oracle checkout under vitest and writes the fixture.
  `--check` regenerates into a temporary directory and diffs against the committed fixture. The
  Actual sources it depends on are pinned by sha256 in the file.
- `verify.mjs`: checks the committed fixture against the manifest and `cases.mjs`, and that the
  Payees undo lists partition the Payees fixture. Needs no oracle.
- `cases.mjs`: the seed world, the 37 case ids with their user input, and the Payees undo lists.
  Pure input, no expectations.
- `oracle-runner.template`: the vitest test copied into a git-ignored folder of the oracle's
  loot-core package for one run (`scripts/parity/lib/oracle-scratch.mjs`), with the package's
  vitest config widened to it, and removed afterwards.
- Fixture: `ActualistTests/Fixtures/ActualCore26_12_0/Undo/` (`undo-contract.json`, `undo-manifest.json`).

```sh
ACTUALIST_PARITY_ORACLE_ROOT=<clean checkout of the pinned tag> node scripts/undo-parity/generate.mjs [--check]
node scripts/undo-parity/verify.mjs
```

The oracle checkout must be at the pinned commit with a clean tree and `yarn install` done. It is
checked before and after the run and is never written to except for a git-ignored
scratch folder under `packages/loot-core/test-results/`
(`scripts/parity/lib/oracle-scratch.mjs`) that holds the temporary runner, config and data
directory and is removed in a `finally`. Synthetic
data only.

## What a case is

The world is an envelope budget seeded through upstream's db functions with explicit ids: accounts
`acct-checking` and `acct-card`, an expense group with `cat-groceries`, `cat-dining` and `cat-bills`
(plus an empty income group, which Actual's envelope summary needs to build the sheet), payee
`payee-grocer` and the two transfer payees, 2026-09 budgets (groceries 40000, dining 10000) and the
transactions `t-simple`, `t-uncat`, `t-split` (children `t-split-1` and `t-split-2`) and the transfer
pair `t-xfer` (checking leg) and `t-xfer-card`. A second split, `t-mixed`, has an ordinary child
and a transfer child linked to `t-mixed-card`. The clock is frozen at 2026-09-15.

Each case builds the payload the mobile UI sends, calls the real handler through `runHandler`, then
calls `undo()` once per undoable call:

| Case | Actual source | Sent |
| --- | --- | --- |
| assign | `mobile/budget/BudgetCell.tsx` -> `budget/mutations.ts` `useBudgetActions` | `budget/budget-amount {month, category, amount}` |
| move | `mobile/budget/ExpenseCategoryListItem.tsx` -> `useBudgetActions` | `budget/transfer-category {month, amount, from, to, currencyCode}` |
| create | `mobile/transactions/TransactionEdit.tsx` (`onSave`, `realizeTempTransactions`, `diffItems`) | `transactions-batch-update {added, deleted, updated, learnCategories: true}` |
| edit | `PayeeAutocomplete.tsx` (`handleSelect`), `payees/mutations.ts`, then `TransactionEdit.tsx` `onSave` | `payee-create {name}`, then `transactions-batch-update {updated: [{id, amount, payee}], learnCategories: true}`; two undo steps |
| edit-to-transfer | `TransactionEdit.tsx` `onSave` after an account is picked as the payee, on a plain row with a category, without one, with a merged one (`input.references`), and with the other account off budget (`input.offBudget`) | `transactions-batch-update {updated: [{id, payee}], learnCategories: true}`; `transfer.ts` adds the other leg |
| delete | `TransactionEdit.tsx` `onDelete` (`deleteTransaction` from `shared/transactions.ts`) | `transactions-batch-update {deleted}` (a split sends parent and children) |
| categorize | `TransactionEdit.tsx` `onSave` | `transactions-batch-update {updated: [{id, category}], learnCategories: true}` |
| batch-delete | `hooks/useTransactionBatchActions.ts` `onBatchDelete`, used by `mobile/transactions/TransactionList.tsx` | `transactions-batch-update {added, deleted, updated}` |
| batch-categorize | `useTransactionBatchActions.ts` `onBatchEdit` (`category`) | `transactions-batch-update {added, deleted, updated}` |
| make-transfer | `useTransactionBatchActions.ts` `onSetTransfer`, on two rows that `input.prior` unlinks first: a split line with a deposit, and rows that point at a deleted, merged or unmapped category or a deleted schedule (`input.references`), that `onBatchEdit` left without a category (`input.uncategorize`, stored as `''`) or whose flags are stored as text (`input.flags`) | `transactions-batch-update {updated, runTransfers: false}` with both whole rows |
| reconcile | `mobile/accounts/AccountTransactions.tsx` (`onCreateReconciliationTransaction`, `onDoneReconciling`), `accounts/reconciliation.ts` and `TransactionEdit.tsx` `onSave` | adjust: `rules-run`, then `transactions-batch-update {added, deleted}`; Done: `transactions-batch-update {updated}` when nothing is left over, then `account-update {...account, last_reconciled}`; unlock: `transactions-batch-update {updated}`; edit: `transactions-batch-update {updated, learnCategories: true}` |
| template-apply | `modals/EnvelopeBudgetMonthMenuModal.tsx` -> `useBudgetActions`; a category's Apply from `mobile/budget/BudgetCell.tsx` | `budget/overwrite-goal-template {month}` (Overwrite), `budget/apply-goal-template {month}` (Fill Empty) or `budget/apply-single-template {month, category}` (one category) |

The template cases use stored editor templates in the world (`categories.goal_def` with
`template_settings.source = "ui"`): Groceries and Bills have a priority-1 fixed amount, Dining only a
long-term goal, and Misc no template but a stored 2026-09 goal. The world has no income, so To Budget
is negative and the fixed amounts are clamped: the stored goal is the full demand and the budget what
fit. 2026-09 has rows for Groceries, Dining and Misc and none for Bills; 2026-10 has no rows.
- `template-overwrite-month-with-rows`: Overwrite 2026-09. Pins the goals Apply writes (clamped
  amounts, Dining's long goal with its amount kept, Misc's orphan goal cleared, a new Bills row) and
  that the undo puts every goal back (NULL, and 7000 for Misc) along with the amounts.
- `template-overwrite-month-without-rows`: Overwrite 2026-10. Every row is created by the Apply; the
  undo still clears their goals, because Actual's `setBudgets` batch creates the rows before its
  `setGoals` batch writes the goals. Misc, with no template and no goal, gets an empty row.
- `template-fill-empty`: Fill Empty 2026-09. Only Bills (empty) is applied and Misc's orphan goal is
  cleared; the undo restores both.
- `template-single-goal-only`: Dining's Apply moves no money (its long-term goal keeps the amount) and
  writes only its goal; the undo clears it. Actual records it as one undoable call.
- `template-single-orphan-only`: Misc's Apply only clears its orphan goal (Actual answers
  `templates-up-to-date`); the undo brings 7000 back.

The reconcile cases are sequences (`input.steps`, with the clock moving a minute per step) that start
from an account's earlier reconciliation (`input.prior`: its date and the rows it locked). `undo()` runs
once per undoable call, and `undoSteps` records the writes, transactions, accounts and balances after
each. What Actual does:
- After a Done, the first undo restores the earlier `last_reconciled` (null when there was none), the
  next unlocks only the rows that Done locked, and the next deletes the adjustment.
- A Done that locks nothing, and a Done with a difference left, are one step: the date. The empty lock
  call leaves nothing to undo, so the last `undo()` of `reconcile-nothing-to-lock` writes nothing.
- An unlock is a step of its own, and its undo locks the rows again.

`accounts/reconciliation.ts` cannot be imported from loot-core, so the runner makes its calls in its
order with the same shared helpers; the client files are pinned by hash. The handlers and `undo()` are real.

The mobile payloads are built with the client's own shared helpers (`updateTransaction`,
`deleteTransaction`, `diffItems`, `applyChanges`, `realizeTempTransactions`). The mobile new-transaction
screen also calls `rules-run` per field; the world has no rules, so that call is not made.

Per case the contract records `handlerCall` (the ordered list of calls sent), `handlerResults`,
`handlerError` (an observation), `messages` and net `writes` for the action, `undoCalls`,
`undoMessages` and net `undoWrites`, and `rowsBefore`, `rowsAfterAction` and `rowsAfterUndo`. Rows:
`transactions` (the physical columns the transaction-command harness records), `zero_budgets` for
2026-09 and 2026-10 (with `goal` and `long_goal`), `payees` and `payee_mapping`. Minted ids (`id1`, ...) are `uuid-N` by first appearance.

## Swift replay

`UndoOracleReplayTests` seeds `world`, performs the action through the production store write the UI
uses, undoes the newest History record with `undoBudgetActionAndRefresh(actionID:budgetID:)` and
compares `outcome` (`applied` or `blocked`), `rowsBefore`, `rowsAfterAction`, the net `undoWrites`
(outbox messages the undo appended) and `rowsAfterUndo`. `sort_order` is not compared.

| Case | Store entry point |
| --- | --- |
| assign | `assignCategoryBudgetAndRefresh` |
| move | `moveMoneyAndRefresh` with `BudgetMoveMoneyCommand.move` |
| create, edit, edit-to-transfer | `TransactionDraftBuilder.makeSubmissionDraft`, then `createTransactionAndRefresh` / `updateTransactionAndRefresh` |
| delete | `deleteTransactionAndRefresh` |
| categorize | `categorizeTransactionAndRefresh` |
| batch-delete, batch-categorize, make-transfer | `reviewTransactionBatch`, then `commitTransactionBatch` |
| template-apply | `applyBudgetTemplateAndRefresh` with `BudgetTemplateCommand.overwrite`, `.fillEmpty` or `.category(id)` |

Undoing an edit that made a transfer restores the cells that changed on the edited row and deletes the added
one. Actual also writes the category back where it was empty before and after (`edit-to-transfer-uncategorized`,
OP-285).

The make-transfer cases also compare the raw messages of the link and of its undo
(`makeTransferSendsExactlyTheCellsThatChange`, `MakeTransferWriteAudit`). Actual sends all 20 columns of both
rows; Actualist sends the ones that change (OP-279, intended). The audit requires every omitted cell to be one
Actual sends once with the value it already holds, and compares `sort_order` and repeats too.

- Actual's undo takes a row's old category through `category_mapping` (`sync/index.ts`, `fetchAll`), so a merged
  category comes back as its target, a deleted one as stored, and `''` or one without a mapping row as null.
- Actual's query reads a flag stored as text as false. Its link stores 0 on the two rows and its undo puts the
  text back. Actualist writes neither, so its rows after the link keep the text. The audit pins each of those
  writes (`coercedFlags`), and the split's other rows stay as they are in both apps.

The reconcile cases go through `UndoReconcileOracleReplay`: each step through the store method its
button calls, then one History undo per recorded `undo()`. Two tests compare them:

- `replaysReconcileCaseUndoByUndo` compares the state after each undo: its outcome, every transaction,
  every account's name, group and `last_reconciled`, the working and cleared balances, and the cells
  the undo changed, read from the outbox. It runs once with the budget open throughout and once
  reopening it before every undo.
- `reconcileUndoSendsOnlyTheWritesItNeeds` compares every net write of each undo, unfiltered. Actual also
  sends cells that already hold the value, 98 of its 158 writes in these cases, and Actualist does not
  (OP-278, intended). `account-update` is sent the whole account, so the date's undo writes its name and
  group too. `transfer.ts` (`updateTransfer`, `clearCategory`, `removeTransfer`) rewrites the other leg of
  each locked transfer, both legs' category and a split parent's transfer link, so the lock's undo writes
  those too. `omittedUndoWrites` lists those cells for each undo. Only the comparison with Actual's whole
  list is a known issue, and only for a listed undo. Checked strictly outside it: the listed cells are
  exactly the ones Actual sent unchanged, and Actualist's writes are Actual's others with the same values.
  An undo without listed cells, such as `reconcile-unlock-simple`, must match Actual's whole list.

Those writes are not neutral. Actual's `undo()` sends the values from before the action whatever the
cells hold by then. To reproduce it, take `reconcile-both-transfer-accounts` after its first Done and
call loot-core's `applyMessages` with a new name for the checking account and a new amount and note for
the other leg `t-xfer-card`: the first `undo()` brings the old name back, and the second the leg's old
amount and note. That stands in for a sync with synthetic messages in one budget, not a second client,
and it is not a recorded case.
`ReconciledRowUndoTests.undoingAReconciliationKeepsAnotherDevicesAccountNameAndTransferLeg` does the same
with synthetic messages through the app's own sync apply and expects all three to stay.

The writes of Done, Exit and Unlock themselves are not compared.

The store stamps the real time, so each date a step stored is renamed to that step's fixture time, and
an adjustment dated today gets the fixture's day.

The Payees fixture's recorded `undo` is replayed too (no new generation): the Payees suite's own
seeding and command, then History's `undoBudgetActionAndRefresh`, compared on the undo's net writes and the
rows after it. The manifest's `payeeUndo` lists the Payees case ids replayed and the ones not, with
reasons (no call sent, Actualist refuses the command, or Actual's undo failed: `learn-global-off`
throws `SyncError: invalid-schema`).

## Not covered

- Duplicate and merge: `TransactionCommandOracleReplayTests` already replays them against Actual's undo.
- Categories and account groups: Actualist has no undo for them.
