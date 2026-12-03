# Overspent categories parity harness

Oracle for the set of overspent categories Actual's budget screen derives for a month: the
categories behind the "Overspent" banner and the cover list. Generated from Actual's own code at the
pinned release (`config/parity/oracle-pin.json`, v26.11.0).

Domain: `overspent-categories` in `config/parity/domains.json`. Fixture:
`ActualistTests/Fixtures/ActualCore26_11_0/Overspent/` (`overspent-contract.json`,
`overspent-manifest.json`).

```sh
ACTUALIST_PARITY_ORACLE_ROOT=<clean checkout of the pinned tag> node scripts/overspent-parity/generate.mjs [--check]
node scripts/overspent-parity/verify.mjs
```

The oracle checkout must be at the pinned commit with a clean tree and `yarn install` done. It is
checked before and after the run and is written to only by two git-ignored scratch folders
under the packages' `test-results/` (`scripts/parity/lib/oracle-scratch.mjs`) that hold the two
temporary runners and their vitest configs and are removed afterwards. Synthetic data only.

## Actual's rule

`packages/desktop-client/src/hooks/useOverspentCategories.ts`, `useOverspentCategories({ month })`
(its only caller is the mobile budget page, `mobile/budget/BudgetPage.tsx`):

- Binds, for every category of `useCategories()` (the `get-categories` payload), the `leftover`
  cell (`catBalance`) and the `carryover` cell (`catCarryover`) of the month's sheet, through the
  budget type's bindings (`envelopeBudget` or `trackingBudget`, from the `budgetType` synced
  preference, envelope when unset).
- A category is overspent when its balance is below zero. One whose carryover flag is on is left
  out. Income categories (`category.is_income`) are left out.
- Only in a tracking budget, a hidden category (`category.hidden`) or a category in a hidden group
  is also left out. An envelope budget lists hidden overspent categories.
- On a month change the two maps are emptied and the new month's cells bind again.
- The result is `categories` (in the order of the payload's list), `amountsByCategory` and
  `totalAmount` (the sum of the amounts).

## Files

- `cases.mjs`: the pure plan. A synthetic world per case (groups, categories with their `hidden` and
  deleted flags, budget rows with carryover flags, transactions), the budget type, the months the hook
  is asked for in turn, and the author's intended cell states (`reaches`).
- `budget-runner.template`: a vitest file copied into `packages/loot-core`. It seeds each world through
  upstream's db functions on an in-memory database, builds the budget sheets with `budget/createBudget`
  (the clock frozen at 2026-11-15, sheets 2026-09 to 2026-12), and records the `get-categories`
  handler's payload and every category's `leftover` and `carryover` cell for each asked month, read
  the way the `get-cell` handler reads them. It also dumps the world's tables, which the Swift replay
  seeds.
- `hook-runner.template`: a vitest file copied into `packages/desktop-client`. It runs Actual's real
  `useOverspentCategories` under `renderHook` with the real `SpreadsheetProvider`, `useCategories`
  (react-query) and synced-preference store (`mergeSyncedPrefs`). Only the connection is mocked, as
  upstream's hook tests do: `get-categories` and `get-cell` answer with the recorded values and
  `create-query` with nothing. The hook is rerendered through each case's months and records
  `categories`, `amountsByCategory` and `totalAmount` once the cells have arrived. The generator
  never evaluates the rule itself.
- `generate.mjs`: pins the Actual sources by sha256, runs the two runners, checks the author's
  intended states, and writes the contract and manifest. `--check` regenerates into a temporary
  directory and diffs against the committed fixture.
- `verify.mjs`: the no-oracle check of pins, hashes, case identity, shape and intent.

The mocked connection answers with loot-core's own payload and cells, so the tombstone filter (a
deleted category or group is not in `get-categories`) and the sheet values come from Actual, not from
the harness.

## Cases

68 cases: 34 worlds, each once as an envelope and once as a tracking budget.

| Group | Pins |
| --- | --- |
| balance-negative, -zero, -positive, -one-cent-over, -one-cent-left, -large, no-activity, negative-budgeted-amount | The sign test: below zero lists, zero and above do not; one minor unit either side; a large balance; no budget row. |
| carryover-on-negative, -off-negative, -on-positive, -on-zero, -mixed | Carryover on drops an overspent category; a stored flag of 0 does not; the flag on a positive or zero balance changes nothing; two overspent categories, one with carryover on. |
| carryover-previous-month-only, -this-month-only | Last month's flag does not exempt this month; this month's flag does. |
| hidden-category, hidden-group, hidden-category-in-hidden-group, hidden-and-visible-mix, hidden-with-carryover | Hidden overspent categories: listed in an envelope budget, dropped in a tracking budget. Carryover on a hidden category. |
| income-spending, income-hidden-group, income-negative-budgeted, income-received-under-budget | Income categories and groups beside overspent expense categories. An envelope sheet has no `leftover` cell for income; a tracking sheet has one (here negative in one case), and the hook leaves it out. |
| several-with-total, several-all-fine, empty-budget | Three overspent categories across groups and their total; none overspent; no categories. |
| deleted-category, deleted-group | A deleted category, and a category in a deleted group, that still hold an overspent budget row and spending. They are absent from `get-categories`. |
| month-changes, overspending-not-carried, carry-in-still-negative, month-without-sheet | The hook rerendered through several months, back and forth; an overspent month followed by a funded one; a carried negative balance that this month does not clear; a month outside the sheets (every cell is null) and one inside them with no rows. |
| group-order | Overspent categories in two groups: the list follows the groups, then the categories. |

## Swift replay

`OverspentCategoriesOracleReplayTests.replaysOverspentCase` seeds each world into a starter-schema
budget and reads every asked month through each producer, comparing with the hook's result:

| Producer | Entry point | Compared |
| --- | --- | --- |
| `balances` | `BudgetMonthSQL.fetchBudgetSnapshot` through `LocalFirstActualStore.readBudgetMonth` | Each expense category's balance with the sheet's `leftover` (the seeded world stands for the oracle's) |
| `storeAlert` | `LocalFirstActualStore.overspendingAlert` through `readBudgetMonth`; what Shortcuts' Get Budget Alerts and the first Budget screen read | The count |
| `widget` | `WidgetSourceWorkflows.fetchWidgetSource`, the Needs Attention widget's source | The ids |
| `shortcuts` | `ShortcutsBudgetSession.overspentCategories` (Get Overspent Categories) | The ids, amounts and total |
| `options` | `BudgetOverspendingPresentation.options`, what `BudgetViewModel.overspentCategoryOptions` and the Overspent sheet list, with the Include rollover categories setting off (the default) | The ids, amounts and total |
| `uiCount` | `BudgetMonthSummaryPresentation.overspentCount`, the Budget screen's alert count, same setting | The count |
| `cover` (envelope only) | `OverspentCoverSelectionWorkflow.coverCommands` with every option selected | The covered ids and amounts |

Not compared, and why: `BudgetOverspentCategoriesView` and `BudgetMonthPrivacyProjection` render the
`options` list and have no selection of their own; `WidgetFinancialSnapshotBuilder` copies the
widget ids (and empties them for Sample Values); `BudgetViewModel` is a thin memo over
`options`, and needs an `AppState`. The Include rollover categories setting turned on is Actualist's
own addition and has no Actual counterpart.

Each difference is attributed with `withKnownIssue("OP-nn: …")` in the test (one block per
difference); `config/parity/known-divergences.json` names the cases.
