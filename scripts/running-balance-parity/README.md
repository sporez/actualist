# Running balance parity harness

Oracle for the running balance column of an account and the preference that turns it on. Generated
from Actual's own code at the pinned release (`config/parity/oracle-pin.json`, v26.11.0).

Domain: `running-balances` in `config/parity/domains.json`. Fixture:
`ActualistTests/Fixtures/ActualCore26_11_0/RunningBalances/` (`running-balance-contract.json`,
`running-balance-manifest.json`).

```sh
ACTUALIST_PARITY_ORACLE_ROOT=<clean checkout of the pinned tag> node scripts/running-balance-parity/generate.mjs [--check]
node scripts/running-balance-parity/verify.mjs
```

The oracle checkout must be at the pinned commit with a clean tree and `yarn install` done. It is
checked before and after the run. The runner and a config wrapping the package's own (with
`include` widened to the runner, and the connection module aliased to upstream's own
`mocks/connection.ts`) go into a git-ignored folder under `packages/desktop-client/test-results/`
(`scripts/parity/lib/oracle-scratch.mjs`), removed afterwards. Synthetic data only.

## Actual's rule

- Mobile web account page (`components/mobile/accounts/AccountTransactions.tsx`): balances are shown
  when `show-balances-<accountId>` is `"true"` and nothing is searched. `useTransactions` then runs
  `calculateRunningBalancesTopDown` over every loaded page, starting from the account's balance cell
  (zero when it has no value): the first row carries it and each next row is the row above minus the
  amount above. Split children are not in the sequence.
- Mobile web's toggle (`modals/AccountMenuModal.tsx`) writes only `show-balances-<accountId>`.
- Desktop table (`hooks/useTransactionTableColumns.ts`): the layout in
  `transaction-table-columns-<accountId>`, else `transaction-table-columns`, decides; an empty string
  counts as unset; with neither, `show-balances-<accountId>`. Layouts are read by
  `parseTransactionTableColumns` (`components/transactions/table/columns.ts`). Its save writes only
  the layout.

## Files

- `cases.mjs`: the pure plan.
- `runner.template`: a vitest file copied into `packages/desktop-client`. Balance cases render the
  real `AccountTransactions` page, with only the connection mocked and the page's list component
  replaced by a recorder of the props it receives (whether balances are shown, the rows listed, the
  balance map), after the case's `loadMore` calls and search. Parse cases call
  `parseTransactionTableColumns`. Preference cases run the same page, the real
  `useTransactionTableColumns` (reading, then `saveColumns` for the view with the balance column
  flipped) and the real `AccountMenuModal` toggle row (its sheet chrome replaced by its children),
  recording every `preferences/save`.
- `generate.mjs`: pins the Actual sources by sha256, runs the runner, checks the author's intended
  states, and writes the contract and manifest. `--check` regenerates into a temporary directory and
  diffs against the committed fixture. A leading byte order mark is recorded as a `byteOrderMark`
  flag, because Foundation's JSON reader drops one.
- `verify.mjs`: the no-oracle check of pins, hashes, case identity, shape and intent.

## Cases

145: 59 balance cases (35 written, 24 seeded), 58 stored layouts and 28 preference combinations.

| Group | Pins |
| --- | --- |
| simple-list to large-amounts, one-cent-rows, seeded | The sequence: starting balance (zero, negative, unrelated to the rows, missing), tied dates, list order, negative, zero and very large amounts, transfers, cleared, reconciled and future rows. |
| split-*, starting-balance-row* | Split parents and children, children that do not add up, a Starting Balance row. |
| preference-*, search-* | The gate: only `"true"` shows balances; none while searching. |
| pages-* | 120 rows in pages of 50 with a split across the first boundary; one page only; exactly one page. |
| parse | Absent, empty, malformed and odd JSON; unknown, duplicate and locked columns; hidden payment and deposit; missing columns inserted at their default position. |
| preference | Every mix of view layout, budget-wide layout and `show-balances`, including empty and unreadable values. |

## Swift replay

`RunningBalancesOracleReplayTests.replaysRunningBalanceCase`:

| Producer | Entry point | Compared with |
| --- | --- | --- |
| `numeric` | `AccountRunningBalances` | The page's balance per row |
| `projection` | `AccountTransactionFeedProjection.displayState` | Whether balances show, and each row's text |
| `columns` | `RunningBalancePreference.parseColumns` | `parseTransactionTableColumns` |
| `isShownDesktop`, `isShownMobile` | `RunningBalancePreference.isShown` | The desktop hook's and the mobile page's reading |
| `desktopToggleWrites`, `mobileToggleWrites` | `RunningBalancePreference.writes` | Each client's saves for the state its toggle moves to |
| `storeDesktopToggle`, `storeMobileToggle` | `TransactionWorkflows.setShowsRunningBalance` on a starter-schema budget | The preference rows new or changed against those saves |

Actualist has one reading and one toggle where Actual's two web clients differ; each difference is
attributed with `withKnownIssue("OP-nn: …")` and listed in `config/parity/known-divergences.json`.

## Limits

- The mocked transactions query returns the case's rows a page at a time and applies no filter, so
  the query's ordering, the search filter and the hide-reconciled filter are not exercised.
- No schedules are seeded, so preview rows and their balances (`useAccountPreviewTransactions`,
  `calculateRunningBalancesBottomUp`) are not compared.
- The desktop account page (`components/accounts/Account.tsx`) is not rendered: its own balance
  calculation, column manager modal and apply-to-all save are not reached. The runner stands in for
  the modal by flipping the balance column the hook returned.
- The replay builds the loaded page from the rows Actual listed. Actualist's pagination, database
  balance read, setting read (`TransactionQuerySQL.fetchAccountTransactionQueryPage`) and date
  grouping are not compared. A missing balance cell is replayed as a zero balance.
- Actualist also hides balances under a status or condition filter, which has no case here.
