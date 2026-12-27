# Bank Sync durable status parity harness

Generates the BankSyncStatus fixture from Actual's own bank-sync handlers at the pinned release
(`config/parity/oracle-pin.json`, v26.12.0): which `accounts.bank_sync_status` each provider answer or
failure leaves, how a status is kept, replaced and cleared across syncs, and how a stored value reads as
needs-attention. This directory holds only the generator side; the Swift replay is separate.

Why its own domain: `bank-sync-matching` compares the rows a download imports and, for a few recorded
server answers, the account cells after them. Its plan is already over 1,700 lines. This domain is the error
to status mapping and the status lifecycle, which that plan has no room for. It does not repeat what
`bank-sync-matching` and `simplefin-server` compare: rows, payees, balances, the first sync, and the
raw bridge answer.

- `generate.mjs`: runs the plan inside the oracle checkout under vitest and writes the fixture.
  `--check` regenerates into a temporary directory and diffs against the committed fixture.
- `verify.mjs`: checks the committed fixture against the manifest and the plan. Needs no oracle.
- `cases.mjs`: the plan. Pure data, no expectations.
- `oracle-runner.template`: the vitest test copied into a git-ignored folder of the oracle's loot-core
  package for one run (`scripts/parity/lib/oracle-scratch.mjs`) and removed afterwards.
- Fixture: `ActualistTests/Fixtures/ActualCore26_12_0/BankSyncStatus/`
  (`bank-sync-status-contract.json`, `bank-sync-status-manifest.json`).

```sh
ACTUALIST_PARITY_ORACLE_ROOT=<clean checkout of the pinned tag> node scripts/bank-sync-status-parity/generate.mjs [--check]
node scripts/bank-sync-status-parity/verify.mjs
```

Generation takes about 4 seconds.

## What the oracle runs

`getBankSyncStatusFromError` is not exported, so it is never called on its own: every status in the
fixture is what a real handler wrote.

- **Sync cases.** Accounts are seeded linked the way the web app links them (a `banks` row, `account_id`,
  `account_sync_source`), with a stored `bank_sync_status`, a stored `last_sync` and an old transaction,
  so no download is a first sync. Upstream's own handlers then run over a mocked provider (the server's
  `post`): `simplefin-batch-sync` for SimpleFIN, `accounts-bank-sync` for every other provider (it also
  visits and skips an account without a link), `simplefin-accounts-link` for a relink, `account-unlink`.
  After every step the fixture records each account's stored `bank_sync_status` and whether `last_sync`
  was kept or replaced (`kept` / `stamped`; the stamp is the wall clock, so its value is never recorded)
  and, as `threw`, what the handler threw.
- **Display cases.** The desktop client's own `isAccountFailedSync` and `getFailedSyncError`
  (`accounts/syncStatus.ts`) read a stored status.

A step is `{ op: 'sync', response }` (the provider's whole answer), `{ op: 'sync', failure }` (a `post` that
throws, `postError` being what loot-core's `post` throws and `actualist` the failure Actualist's client
reports for the same transfer), `{ op: 'sync', answers }` (per account, for the providers synced one at a
time), `{ op: 'relink', ... }` or `{ op: 'unlink', account }`.

## Cases

206 cases: 181 replayed sync cases, 19 display cases, 6 oracle-only sync cases.

- **Mapping (111 + 12).** 37 (error type, error code) pairs: every pair with a rule in
  `getBankSyncStatusFromError`, pairs that match only by type or only by code (including
  `GOCARDLESS_NOT_CONFIGURED`), NORDIGEN_ERROR, ACCOUNT_LOCKED, INTERNAL_ERROR, INVALID_INPUT, NOT_FOUND, an
  unknown pair, UNAUTHORIZED and INVALID_CREDENTIALS, and lower-case spellings. Each pair is delivered as a
  SimpleFIN per-account error (`errors[account]`), a SimpleFIN whole-request error and an Enable Banking
  error. Six request failures (timeout, offline, HTTP 500, HTTP 401, unreadable answer, rejected answer)
  for each of SimpleFIN and Enable Banking.
- **Lifecycle (50).** Failed then good clears and stamps `last_sync`; failed twice; a different code;
  a stored `reauth-required`, `attention-required`, `timed-out`, `server-down`, `account-missing`,
  `not-configured`, `pending`, `sync-requested`, an empty and an unknown status replaced; two accounts in
  one request (one failing, a whole-request failure, each its own error, the first error winning, an error
  beside rows); an account the bridge did not answer for, including a null entry beside a valid account;
  an unreadable row beside a valid row on both providers, with a good peer on SimpleFIN;
  an empty answer; an error type without a code and an empty code with and without a transaction
  collection; an account without a link; unlink after a failure; relink after a failure.
- **Batch, transfer, first sync and investment (8).** `batch-source-first` and `batch-destination-first` (both sides of
  a transfer in one request, in either order), `first-sync-future-only` and `first-sync-future-only-zero`
  (an empty account that downloads the same future-dated row twice, with and without a balance to open),
  `transfer-deleted` and `transfer-closed` (a rule points at a
  deleted or closed destination), `investment-first` and `investment-established` (an investment account
  with transaction imports disabled, on its first sync and on a later one).
- **Display (19).** Every status of Actual's union, a status Actual never writes, an empty and a missing
  one, for each provider where it changes the reason, and a failure on an account without a link.
- **Oracle-only (6).** GoCardless, Pluggy.ai and Akahu accounts: Actualist cannot sync them, so only
  Actual's own writes are recorded (manifest `oracleOnly`).

## Swift replay

`BankSyncStatusOracleReplayTests` (with `BankSyncStatusOracleReplaySupport`, `BankSyncStatusOracleCaseIDs`)
replays the 200 other cases.

- **Sync cases** run twice, through the reviewed Bank Sync run of the store (`downloadBankSyncRun`, then
  `applyBankSyncPlan` for each plan) and through `backgroundBankSyncApply`. The server's SimpleFIN and
  Enable Banking routes answer with the recorded provider answer wrapped in the server's envelope and
  decoded by the production `ActualServerSimpleFINClient` and `ActualServerEnableBankingClient`; a failure
  becomes the `ActualAPIError` the client reports for the same transfer. A starter database is seeded with
  the case's accounts. Relink and unlink call `linkBankAccount` and `unlinkBankAccount`.
  Compared after each step: every account's `bank_sync_status` and whether `last_sync` was kept or
  replaced. For transfer and investment cases the replay also compares selected transaction fields and
  current account balances.
- **Display cases** compare whether the account is flagged (`ActualAccount.bankSyncState == .failed`
  against `isAccountFailedSync`) and the reason shown, as a class both sides share: Actual's is the
  `getFailedSyncError` type and Actualist's is the text `BankSyncCopy.statusText` gives. The two small
  tables that turn them into classes are in the support file.
- **Not compared.** The handler's error messages, the exact `last_sync` stamp, the
  wording of the status text. Providers other than SimpleFIN and Enable Banking.
- **Intended differences.** OP-243 through OP-245, OP-248, OP-251, OP-267 and OP-273
  (`config/parity/known-divergences.json`), each scoped to its cases.
- **Open difference, not approved.** OP-277, for the two `first-sync-future-only` cases. The replay still
  compares every status, last sync, row and balance there; it lists the values it expects to differ.

## Upstream facts worth knowing

Recorded as oracle behavior, not decided here.

- The status is chosen from the error's **type**: `ACCOUNT_NEEDS_ATTENTION`, `RATE_LIMIT_EXCEEDED`,
  `TIMED_OUT`, `SERVER_DOWN`, `ACCOUNT_MISSING` and `INVALID_ACCESS_TOKEN` map by type alone;
  `ITEM_LOGIN_REQUIRED` needs the type `ITEM_ERROR`, a code `INVALID_ACCESS_TOKEN` needs the type
  `INVALID_INPUT`; `NOT_CONFIGURED` and `GOCARDLESS_NOT_CONFIGURED` map from the type or the code.
  Everything else, including an unknown pair, lower case and a `post` that threw, stores `failed`.
- Only a good download (or a link that downloads) stores `ok` and stamps `last_sync`; a failure never
  touches `last_sync`.
- In the SimpleFIN batch the first listed error of an account decides; an error beside rows still fails the
  account; an entry without a `transactions` list, or no entry, is `account-missing`; an empty answer is
  `NO_DATA` and stores `failed`; any request that throws is `TIMED_OUT` for every SimpleFIN account. A
  whole-request error marks every SimpleFIN account.
- An empty error code is falsy. A complete download imports; in SimpleFIN a
  batch error entry with no corresponding account also gets a synthetic empty
  transaction list, so a blank code in that entry can stamp `last_sync`.
- The other providers' accounts are synced one at a time; an account without a link is skipped and keeps
  its stored status. A request that throws is a `PostError`, so `failed`, a timeout included.
- Unlinking sets the status to null; linking an existing account downloads at once and stores `ok`.
- `pending` and `sync-requested` are in the union but no loot-core code writes them; the desktop client
  does not count either as a failure. Any other stored string, an empty one included, counts as failed and
  reads as a plain sync error.
