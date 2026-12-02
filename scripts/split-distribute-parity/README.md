# Split Distribute parity harness

Oracle for how Actual fills a split transaction's remainder when Distribute is pressed: which
splits get the remainder and how the odd cents fall. Generated from Actual's own code at the pinned
release (`config/parity/oracle-pin.json`, v26.11.0). Actualist's counterpart is Fill Remaining in
the split editor, `TransactionSplitEditorState.autoDistribute`.

Domain: `split-distribute` in `config/parity/domains.json`. Fixture:
`ActualistTests/Fixtures/ActualCore26_11_0/SplitDistribute/` (`split-distribute-contract.json`,
`split-distribute-manifest.json`).

```sh
ACTUALIST_PARITY_ORACLE_ROOT=<clean checkout of the pinned tag> node scripts/split-distribute-parity/generate.mjs [--check]
node scripts/split-distribute-parity/verify.mjs
```

The oracle checkout must be at the pinned commit with a clean tree and `yarn install` done. It is
checked before and after the run. The runner and a config wrapping the package's own (with
`include` widened to the runner) go into a git-ignored folder under
`packages/desktop-client/test-results/` (`scripts/parity/lib/oracle-scratch.mjs`), so a verify
running at the same time never sees them; the folder is removed in a `finally`, at exit and on
SIGINT or SIGTERM. Synthetic data only.

The target is the desktop Distribute. Actual's mobile transaction editor has a
"Use remaining" button instead (`FillRemainingButton` in
`mobile/transactions/TransactionEdit.tsx`, shown only with the
`mobileCalculator` feature flag, which is off by default). It sets the focused
split to the whole remaining difference rather than spreading it, and is
deliberately not compared.

## Actual's rule

`onDistributeRemainder` in
`packages/desktop-client/src/components/transactions/TransactionsTable.tsx`, behind the
Distribute button the table shows while a split does not add up (the parent's error from
`recalculateSplit` in `packages/loot-core/src/shared/transactions.ts`):

- With empty splits (amount 0), each gets `Math.floor(remainder / count)` and the first
  `remainder - share * count` of them one more cent. Entered splits are not saved.
- With none empty, each split gets `Math.floor(amount / total * remainder)` more, and the cents
  still missing are added or taken one at a time from the first split onward. Every split is saved.
- With none empty and splits that cancel out, `amount / total` divides by zero and the cent loop
  never ends: the click never returns.

## Files

- `cases.mjs`: the pure plan. 26 named cases (empty and proportional branches, deposits and
  payments, odd cents, floating-point products just below a whole number, amounts near Actual's
  `MAX_SAFE_NUMBER`, cancelling splits) and 200 seeded ones (mulberry32, seed 20261201; one to six
  splits, mostly shares of the parent). Seeded cases never cancel out with none empty; the named
  cases cover that.
- `runner.template`: a vitest file copied into a git-ignored folder of `packages/desktop-client`. It renders
  `TransactionTable` with the case's split, using the harness of upstream's
  `TransactionsTable.test.tsx` (providers, mocked hooks, an `onSave` that updates the list through
  `updateTransaction`), presses `distribute-split-button`, and records every saved split. It marks
  each case in a progress file before the click.
- `generate.mjs`: pins the Actual sources by sha256 and runs the runner in its own process group.
  A click still running after 30 seconds is recorded as `nonTerminating`; the group is killed and
  the runner restarted on the remaining cases. Writes the contract and manifest. `--check`
  regenerates into a temporary directory and diffs against the committed fixture.
- `verify.mjs`: the no-oracle check of pins, hashes, case identity, input and shape.

Each record keeps the input (`parent`, `children`: signed amounts as stored), the `outcome`
(`distributed` or `nonTerminating`), the saves in order (`saves`: split index and amount) and the
resulting split amounts (`amounts`).

## Swift replay

`SplitDistributeOracleReplayTests.replaysDistributeCase` loads each case's splits into
`TransactionSplitEditorState`, calls `autoDistribute(parentSignedAmount:)`, and compares the split
amounts with `amounts`. Where Actual never returns, Actualist lets the last split take the
difference and the transaction balances; that is the intended difference OP-130. `partitionsEveryFixtureCase` checks that every
fixture case is replayed and that the cases Actual never returns from are the registered ones.
