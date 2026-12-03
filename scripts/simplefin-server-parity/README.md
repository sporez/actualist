# SimpleFIN server parity harness

Actualist downloads SimpleFIN transactions two ways: through the Actual
server's `POST /simplefin/transactions`, `/accounts` and `/status`
(`ActualServerSimpleFINClient`), or, when the server does not host SimpleFIN,
straight from the SimpleFIN Bridge with a token claimed on the device
(`SimpleFINBridgeClient`). Both feed the same `BankSyncDownloadPreparation`.
This harness records what Actual's own server code answers at the pinned
release (`config/parity/oracle-pin.json`), so both clients are tested against
what Actual does with a bridge answer rather than against hand-written
responses.

- `scenarios.mjs`: the plan. Each scenario is a request a client sends, the
  stored secrets, and the raw SimpleFIN Bridge answers (the claim and the
  account list), shaped per the simplefin.org protocol. Pure data with
  synthetic values; nothing in it is an expected value.
- `oracle-runner.template`: the vitest test copied into a git-ignored folder of
  the oracle's sync-server package for one run and removed afterwards.
- `shape.mjs`: file names, the pinned source hashes, and the author's
  structural expectations (a download map, an error envelope, an account
  list, a status), never a computed value.
- `generate.mjs`: runs the runner under vitest and writes the fixture.
  `--check` regenerates into a temporary directory and diffs against the
  committed fixture.
- `verify.mjs`: checks the committed fixture against the manifest and the
  plan. Needs no oracle.
- Fixture: `ActualistTests/Fixtures/ActualCore26_12_0/SimpleFINServer/`
  (`simplefin-server-contract.json`, `simplefin-server-manifest.json`).

```sh
ACTUALIST_PARITY_ORACLE_ROOT=<clean checkout of the pinned tag> node scripts/simplefin-server-parity/generate.mjs [--check]
node scripts/simplefin-server-parity/verify.mjs
```

The oracle checkout must be at the pinned commit with a clean tree and
`yarn install` done. It is checked before and after the run. The runner goes
into a git-ignored folder under `packages/sync-server/test-results/`
(`scripts/parity/lib/oracle-scratch.mjs`), so a verify running at the same time
never sees it; the folder is removed in a `finally`, at exit and on SIGINT or
SIGTERM.
The run uses its own vitest config without upstream's global setup, which
migrates an account database these routes never open.

## What runs and what is replaced

Runs as shipped: the Express routes in `app-simplefin.js` (`/status`,
`/accounts`, `/transactions`), the per-budget credential selection, access-key
parsing, the setup-token claim, `getAccountResponse` (booked and pending,
dates, payee, notes, balances, the start-date filter, `ACCOUNT_MISSING` and
`ACCOUNT_NEEDS_ATTENTION`), `invalidToken`, `serverDown` and the shared
`handleError` wrapper.

Replaced at the edges only:
- `undici` `fetch`: a POST (the claim) and a GET (the account list) answer
  with the scenario's bridge payloads; each call's method, path, query and
  whether it carried credentials are recorded (`bridgeCalls`).
- `secrets-service`: the scenario's access key and setup token, global or for
  the budget's file only.
- `user-service`, `util/middlewares`: file access and the session pass.
- `util/ssrf`: the address check passes; the rest of the module is real.

`Date` is faked to `today` (`2026-10-15`, noon UTC) and the run uses `TZ=UTC`.
Every request carries `X-Actual-File-Id: budget-file-1`, as Actualist sends.

## Scenarios

`scenarios.mjs` holds 79. Beside single-account basics (booked and pending
rows, payees, extra fields, start-date filtering, missing accounts, connections
needing attention, errlist, non-USD, numeric amounts, a pending array, repeated
and missing ids, bridge failures, claims, account lists, status), they cover:

- Several accounts: three at two banks with their own start dates; one fine,
  one needing attention and one unlisted in one request; a request order other
  than the bridge's; one account requested twice with two start dates; a bridge
  answer listing no account; a notice that is not about attention.
- Request parameters: every bridge call records its `start-date`, `end-date`,
  `pending` and `account` parameters, so the replay compares all of them.
- Conversion types and shapes: a missing account beside a listed account
  without `org`, numeric ids, a numeric `posted` string beside `transacted_at`
  `"0"`, null payee, description and amount, `transactions` as a string,
  notices that are not strings, a JSON array or `null` answer, an unreadable
  start date, and `/accounts` answers with a 403 or no `accounts` key.
- Balances: `-250.75`, `1234.5`, `10.125`, `0.00`, `1234567.89`, `+50.00`,
  `-0.5`, `""`, `1,234.56`, `100`, an `available-balance` that differs, and
  numeric amounts beside a string balance. Actual's `startingBalance` is
  `amountToInteger(balance)`, `Math.round(Number(balance) * 100)`.
- Rows: `pending` as `"false"`, `0`, `null`, `1`, `"true"`; `posted` as `"0"`;
  `transacted_at` as `0` and `"0"`; amounts with `+`, spaces, many decimals, no
  decimals, `-0.00` and a thousands separator; rows out of date order and on the
  same second; rows whose transacted, posted, payee, description and memo
  differ, for the server keys a custom mapping reads (`date`, `postedDate`,
  `transactedDate`, `payeeName`, `notes`).
- Non-USD: EUR, GBP, JPY and CAD accounts in one request.
- An answer shaped like SimpleFIN's demo key: `errors` carrying the 90-day cap
  and 45-day range warnings (not about attention, so the server ignores them),
  rows without a `pending` key, string amounts, a payee and `transacted_at` on
  every row.
- Answers outside the spec that Actual's server fails with `INTERNAL_ERROR`: a
  booked row without `posted`, a pending row without `transacted_at`, no
  `errors`, an account without `org` beside a notice (without a notice it
  passes), no `accounts`, an account without `transactions` or with
  `transactions: null`, no `balance-date`.
- HTTP and credentials: 500 and 402 with JSON bodies, 500 with text, a stored
  key that is malformed or a Forbidden message, a redirect within the bridge's
  origin and one to another origin (Actual drops the credentials there), and
  for the account list: a numeric balance and an account without `org`, the
  bridge unreachable, a claim that cannot connect, a token that is not a URL,
  and a claim answering text that is not a key.

`expectError` in the plan marks the scenarios the author expects to end in an
error envelope; the generator refuses to write a fixture that misses one.

The bank-sync-matching domain imports 27 of these answers through Actual's
`simpleFinBatchSync` (its `sfs-` cases), so the whole chain from the raw
bridge answer is Actual's own.

## Record shape

Each scenario records `route`, `secrets`, `requestBody`, `bridge` (the raw
answers), `bridgeCalls`, `storedSecrets` and `response`: `status`,
`contentType`, `bodyText` (byte-for-byte what the server wrote) and `body`.

## Swift replay

`SimpleFINServerOracleReplayTests`:
- Conversion: `SimpleFINConversionOracleReplayTests` feeds each raw bridge
  answer to `SimpleFINServerConversion` and compares the bridge request, the
  `data` value for value (booleans distinct from numbers; only the engine text
  in `INTERNAL_ERROR` is skipped) and the download `SimpleFINDownloadDecoder`
  reads from it. Scenarios whose request never reaches the bridge (stored
  credentials, the claim, a failed connection) are listed there.
- Server path: `ActualServerSimpleFINClient` is served each recorded
  response. It must send the request the oracle answered (path, body, token,
  file ID) and decode every account's error, balance, starting balance and
  rows (id, day, amount, payee, notes, booked, currency) as Actual's server
  wrote them. Account lists and status are compared too.
- Direct path: `SimpleFINBridgeClient` is served the raw bridge answer the
  server got. Its download must equal the server path's, since both feed the
  same preparation step: payees compared as that step reads them (trimmed,
  empty is none), booked as `booked == true`, plus the `start-date` and
  `pending` the bridge was asked for. Where the server reports a bridge
  failure, the direct client must fail too.

Row order and the raw fields custom mappings read are not compared.

The direct path's differences from Actual's server are open divergences on
`bridgeClientMatchesTheServerPath` (and, where they change an import, on
`SimpleFINDirectImportOracleTests`), each with the cases it affects: a row
without a `pending` key is not booked (OP-131); notes come from `extra.notes`,
not the description (OP-132); the payee falls back to `extra.payee` and the
description (OP-133); an `errlist` entry fails the account (OP-134); a separate
`pending` array is imported (OP-135); a repeated id keeps only the first row
(OP-136); rows carry the account currency, not USD (OP-137); a numeric balance
is read where the server fails (OP-138); the request names no account and ends
now (OP-141); rows keep the bridge order (OP-142); pending and posted edge
values read differently (OP-143); answers the server fails on download
(OP-144); an account requested twice keeps its first start date (OP-145); and a
custom mapping naming server keys falls back (OP-147).
