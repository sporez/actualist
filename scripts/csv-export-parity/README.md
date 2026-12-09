# CSV export parity harness

Oracle for the account CSV export: the file Actual writes when a user chooses Export on an account
page, against the file Actualist's Export CSV sheet writes for the same rows. Generated from Actual's
own code at the pinned release (`config/parity/oracle-pin.json`, v26.12.0).

Domain: `csv-export` in `config/parity/domains.json`. Fixture:
`ActualistTests/Fixtures/ActualCore26_12_0/CSVExport/` (`csv-export-contract.json`,
`csv-export-manifest.json`).

```sh
ACTUALIST_PARITY_ORACLE_ROOT=<clean checkout of the pinned tag> node scripts/csv-export-parity/generate.mjs [--check]
node scripts/csv-export-parity/verify.mjs
```

The oracle checkout must be at the pinned commit with a clean tree and `yarn install` done. It is
checked before and after the run. Each runner and its config go into a git-ignored folder of its
package (`scripts/parity/lib/oracle-scratch.mjs`) and are removed afterwards. Synthetic data only.

This is a separate domain from `csv-import-export`, whose opt-in harness
(`scripts/parity/csv-export-interop/`, frozen at v26.11.0) feeds Actualist's exported file to Actual's
parser and runs only on request. This harness compares the two files themselves, runs in the normal
Swift suite, and needs no Actual checkout to replay.

## What Actual runs

The desktop account page's `Account.onExport` sends `transactions-export-query` with the page's
current query (`this.currentQuery.serialize()`). `exportQueryToCSV` (`loot-core`
`server/transactions/export/export-to-csv.ts`) reruns that query with `splits: 'all'`, so a split's
parent and children are separate rows sorted by their own date, `starting_balance_flag`, `sort_order`
and `id`, then writes `Account, Date, Payee, Notes, Category_Group, Category, Amount, Split_Amount,
Cleared` with csv-stringify, a byte order mark, `(SPLIT INTO n)` / `(SPLIT i OF n)` notes and a
leading `'` on any string starting with `= + - @ \t \r`.

| Export | Query | Actualist |
| --- | --- | --- |
| Account page | `queries.transactions(accountId)` | the Export CSV sheet: whole account, replayed |
| All Accounts, On Budget, Off Budget, Closed pages | `queries.transactions()` or `('onbudget')` etc. | none; oracle-only |
| Search box | `queries.transactionsSearch` | none; oracle-only |
| Filters | `rootQuery.filter({ $and: filters })` | none; oracle-only |
| Column sort | `orderBy` then `sort_order` | none; oracle-only |
| API `transactions-export` | rows handed in by the caller; a different layout | none; oracle-only |

## What runs

1. **Seed** (`server.template`, loot-core, offline database): the shared world (accounts, category
   groups, categories, payees; payee merges and category, payee, group and account deletions through
   upstream's `db.mergePayees`, `deleteCategory`, `deletePayee`, `delete_`, `deleteAccount`) and each
   case's rows through `db.insertTransaction`, a split parent's error by `recalculateSplit`. A column
   the case sets to `null` that upstream's insert would default (`cleared`, `reconciled`, `amount`,
   `sort_order`) is written as NULL afterwards, as an older or imported file can hold it. It records
   the stored tables as Actual wrote them, and for a filtered case the filters `make-filters-from-conditions`
   returns.
2. **Client** (`client.template`, desktop-client): the account page's own `queries.transactions` and
   `queries.transactionsSearch`, with the filter, sort and search composition from `Account.tsx`
   (`applyFilters`, `applySort`, `applySearch`), serialized.
3. **Export** (`server.template`): each case reseeded and the real `transactions-export-query` handler
   (`transactions-export` for the API case) run with that query. The CSV is recorded with its byte order
   mark as a flag, and the rows upstream's own csv-parse reads from it.

`cases.mjs` is the plan. The contract keeps each case's stored rows, the query, and the file.

## Swift replay

`CSVExportOracleReplayTests` (through `CSVExportOracleReplay`) seeds the world's tables and the case's
rows exactly as Actual stored them into a starter-schema budget, runs `TransactionCSVExportWorkflow`
(the Export CSV sheet's view model, which chooses the scope) against `store.transactionCSV`, reads the
file with `CSVExportOracleText`, and compares:

- the byte order mark, the header and the record separators and the final newline;
- every cell of every row, in file order (expected: Actual's csv-parse rows);
- which cells are quoted.

`textParserReadsEveryRecordedFileLikeActualsReader` holds the replay's own parser to csv-parse on all
91 recorded files. For cases where a difference only reorders rows, the rows and their quoting are also
compared without their order.

Not compared: the file name, the exported-count summary of the sheet, and anything of the share sheet.

## Cases

91: 77 replayed, 14 oracle-only (all accounts, on budget, off budget, closed accounts, three searches
and a search with no match, three filters, two sorts, the API export).

| Group | Pins |
| --- | --- |
| plain-*, amounts-*, cleared-states, dates-edge-days | Row order by date, amounts of every length (also near the JavaScript limit and NULL), the three Cleared texts and NULL flags, edge dates. |
| notes-*, payee-*, category-*, account-*-name | Quoting of commas, quotes, CR, LF and CRLF; formula-trigger prefixes in every string column; Unicode; empty, deleted, merged, missing and transfer payees; deleted, transferred, missing, hidden and orphaned categories. |
| split-* | Parent and child rows, markers, children without notes, unbalanced, transfer, reconciled, ordering of children and of plain rows between them, orphans, a parent with no children. |
| transfer-*, account-* | Transfers to open, off-budget and deleted accounts; off-budget, closed, empty and all-deleted accounts; other accounts' rows left out. |
| order-*, schedule-linked, currency-zero-decimal, preferences-format-ignored, realistic-month | Ties and NULL in `sort_order`, ids, the starting-balance flag, ten seeded orderings, schedule links, a zero-decimal budget currency and number format preferences (neither changes either file). |

The intended difference is recorded in `config/parity/known-divergences.json`
(OP-198): the CSV preserves exact cents on very large amounts.
