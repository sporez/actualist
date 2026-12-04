# Budget goal status parity harness

Oracle for how Actual colors a budget row's balance by the category's stored template goal: red
when overspent, gray at zero, the normal color when there is no goal, green when the goal is met
and orange when it is not. Generated from Actual's own code at the pinned release
(`config/parity/oracle-pin.json`, v26.12.0).

Domain: `budget-goal-status` in `config/parity/domains.json`. Fixture:
`ActualistTests/Fixtures/ActualCore26_12_0/BudgetGoalStatus/` (`budget-goal-status-contract.json`,
`budget-goal-status-manifest.json`).

```sh
ACTUALIST_PARITY_ORACLE_ROOT=<clean checkout of the pinned tag> node scripts/budget-goal-status-parity/generate.mjs [--check]
node scripts/budget-goal-status-parity/verify.mjs
```

The oracle checkout must be at the pinned commit with a clean tree and `yarn install` done. It is
checked before and after the run and is written to only by two git-ignored scratch folders
under the packages' `test-results/` (`scripts/parity/lib/oracle-scratch.mjs`) that hold the two
temporary runners and their vitest configs and are removed afterwards. Synthetic data only.

## Actual's rule

- `packages/desktop-client/src/components/budget/util.ts`, `makeBalanceAmountStyle(value,
  goalValue, budgetedValue)`, decides the color.
- `packages/desktop-client/src/components/budget/BalanceWithCarryover.tsx` is its only caller and
  passes `isGoalTemplatesEnabled ? goal : null` and `long_goal === 1 ? balance : budgeted`.
- Every amount is first rounded to the displayed precision with
  `currencyToAmount(integerToCurrency(value))` from `loot-core/src/shared/util.ts`. That always
  divides by 100, whatever the currency, rounds half away from zero to 2 decimals (0 with Hide
  decimal places), and reads "-0" as 0.

## Files

- `cases.mjs`: the pure plan. Tone cases (value tuples crossed with settings) and sequence cases
  (a synthetic world, stored editor templates, steps, and the states the author intends).
- `tone-runner.template`: a vitest file copied into `packages/desktop-client`. It renders
  `BalanceWithCarryover` with the case's sheet values through a mocked `useSheetValue` (as
  upstream's `EnvelopeBalanceMenuModal.test.tsx` does), the bindings
  `mobile/budget/BalanceCell.tsx` picks, and the flag and number format in the synced prefs. A
  wrapper around `makeBalanceAmountStyle` records the arguments it received and the theme color it
  returned; the original function decides.
- `sequence-runner.template`: a vitest file copied into `packages/loot-core`. It seeds each case's
  world, stores its templates as the automation editor does (`goal_def` with
  `template_settings.source = "ui"`), sends each step to the handler the budget screen uses
  (`budget/overwrite-goal-template`, `budget/apply-goal-template`, `budget/budget-amount`), and
  records each month's cells after every step.
- `generate.mjs`: pins the Actual sources by sha256, runs the sequence runner, colors every recorded
  state with the tone runner, checks the author's intended states, and writes the contract and
  manifest. `--check` regenerates into a temporary directory and diffs against the committed fixture.
- `verify.mjs`: the no-oracle check of pins, hashes, case identity and shape.

## Tone cases

30 value tuples (the displayed balance, the budgeted amount, the goal, the long goal) under six
settings (flag on and off, each with and without Hide decimal places, dot-comma with Hide
decimal places, and a yen budget, whose amounts round to whole yen), and once more on a tracking
row: 210 cases. The tuples cover a negative, zero and
positive balance with and without a goal; a goal met, short and over; a zero balance with a goal met
and short; a goal of 0 and a negative goal; a carried-in balance large enough to cover the goal while
the budgeted amount is short; long goals short, met, over and overspent; `long_goal = 0` (cleanup)
compared like a template goal; sub-unit gaps that vanish or flip with Hide decimal places (99.60
against 100.00, 2.50 against 3.00, ±0.40, −0.50); amounts in the hundreds and thousands; and income
rows, whose cell is the amount received.

Each record keeps its input, what `BalanceWithCarryover` passed (`passed`), and the state:
`negative`, `zero`, `noGoalPositive`, `funded` or `underfunded`. States, not colors: Actualist's
palette differs (it shows a positive balance without a goal in green).

## Sequence cases

Each records the world it starts from, its steps with the handler result, the state before and
after each step for 2026-10 to 2026-12 (To Budget or total saved, and per category the budget, goal,
long goal, displayed value and tone), and the budget rows at the end. The clock is 2026-11-15 and
`global.currentMonth` is 2026-11.

| Case | Pins |
| --- | --- |
| refill-short | A refill to 200 with 150 carried in and 20 to budget stores goal 50 and budgets 20: underfunded. |
| refill-short-no-carry-in | The same with nothing carried in and 120 to budget: goal 200, budget 120. |
| refill-priority-zero | A priority-0 refill is never clamped: budget = goal, funded, To Budget negative. |
| fixed-short-priority | A priority-2 fixed amount behind a priority-1 one gets what is left: underfunded. |
| fixed-with-cap-short | A fixed 100 capped at 150 with 80 carried in stores goal 70 (after the cap) and budgets 30. |
| manual-edit-after-apply | A budget typed after the Apply keeps the stored goal: lower stays short, the goal amount turns funded. |
| next-month-before-apply | The month after an Apply has no goal until Apply runs there. |
| never-applied | Templates that were never applied store no goal. |
| fill-empty-skips-budgeted | Fill Empty writes no goal for a category budgeted by hand. |
| remainder-only | A remainder-only category stores no goal. |
| remainder-plus-template | A fixed amount plus a remainder stores only the fixed part. |
| long-goal | A long-term goal compares the balance: short at 300 carried in, met once budgeted up to 1,500. |
| long-goal-with-funded-monthly | A long-term goal with a fully funded monthly template is still short: the target decides. |
| save-by-date-funded | Save by Date compares this month's budget with this month's share: funded. |
| save-by-date-short | The same with too little to budget: underfunded. |
| tracking-income-template | A tracking budget's income template stores its goal; the row shows the amount received. |

## Swift replay

`BudgetGoalStatusOracleReplayTests`:

- `replaysToneCase` compares `BudgetGoalFundingStatus.state` with every tone case's state. Actualist
  ignores the goal templates flag, so a flag-off case is held to its flag-on twin, and where the flag
  changes Actual's state the flag-off state is the intended difference OP-129.
- `replaysSequenceCase` seeds each world, runs each step through `applyBudgetTemplateAndRefresh`
  (Overwrite or Fill Empty) or `assignCategoryBudgetAndRefresh`, and after each step reads every month
  through `BudgetMonthSQL.fetchBudgetSnapshot` plus the stored `goal` and `long_goal`. It compares To
  Budget or total saved, and per category the budget, goal, long goal, displayed value and state.
