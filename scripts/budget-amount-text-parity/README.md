# Budget amount text parity harness

Oracle for the headline of a budget month on Actual's mobile budget page: the label (To Budget or
Overbudgeted for an envelope budget; Projected savings, Saved or Overspent for a tracking budget) and the
amount text, including the number format and Hide decimal places settings. Generated from Actual's own
components at the pinned release (`config/parity/oracle-pin.json`, v26.12.0). Actualist's counterpart is
`BudgetGridPresentation.Month.summary`.

Domain: `budget-amount-text` in `config/parity/domains.json`. Fixture:
`ActualistTests/Fixtures/ActualCore26_12_0/BudgetAmountText/`
(`budget-amount-text-contract.json`, `budget-amount-text-manifest.json`). The split editor's "Amount
left" footer is read as a number by the `split-editor` domain.

```sh
ACTUALIST_PARITY_ORACLE_ROOT=<clean checkout of the pinned tag> node scripts/budget-amount-text-parity/generate.mjs [--check]
node scripts/budget-amount-text-parity/verify.mjs
```

The oracle checkout must be at the pinned commit with a clean tree and `yarn install` done. The runner
lives in a git-ignored scratch folder of the desktop-client package and is removed afterwards
(`scripts/parity/lib/oracle-scratch.mjs`, `scripts/parity/lib/oracle-harness.mjs`). Synthetic data only.

## What runs

`header-runner.template` renders Actual's real `BudgetTable` (empty category list) with the real
providers, the case's synced preferences (budget type, number format, Hide decimal places) and number
format global, and a stand-in for `useSheetValue` that answers each binding by name
(`envelopeBudget.toBudget`; `trackingBudget.totalBudgetedSaved` and `totalSaved`). The header's summary
button text is the label and the amount. Under test Actual's current month is 2017-01: the
projected headline shows for that month and later, Saved or Overspent before it.

29 cases: envelope amounts (positive, zero, negative, one cent, large, a past month), Hide decimal places
(rounding up, half, under one unit either way), each number format, and tracking headlines.

## Swift replay

`BudgetAmountTextOracleReplayTests` builds a loaded month with the case's amount in a currency-neutral
budget with the case's settings and compares `BudgetGridPresentation(...).months[0].summary` (title and
text, with Actual's current month) with the recorded label and amount. The amount text follows the
device locale; the replay assumes English (United States). Differences from Actual: OP-261 to OP-264.
