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
- `oracle-runner.template`: the vitest test copied into the oracle's
  `packages/sync-server/src/app-simplefin/` for one run and removed afterwards.
- `shape.mjs`: file names, the pinned source hashes, and the author's
  structural expectations (a download map, an error envelope, an account
  list, a status), never a computed value.
- `generate.mjs`: runs the runner under vitest and writes the fixture.
  `--check` regenerates into a temporary directory and diffs against the
  committed fixture.
- `verify.mjs`: checks the committed fixture against the manifest and the
  plan. Needs no oracle.
- Fixture: `ActualistTests/Fixtures/ActualCore26_11_0/SimpleFINServer/`
  (`simplefin-server-contract.json`, `simplefin-server-manifest.json`).

```sh
ACTUALIST_PARITY_ORACLE_ROOT=<clean checkout of the pinned tag> node scripts/simplefin-server-parity/generate.mjs [--check]
node scripts/simplefin-server-parity/verify.mjs
```

The oracle checkout must be at the pinned commit with a clean tree and
`yarn install` done. It is checked before and after the run and is never
written to except for the temporary runner, which is removed in a `finally`.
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

## Record shape

Each scenario records `route`, `secrets`, `requestBody`, `bridge` (the raw
answers), `bridgeCalls`, `storedSecrets` and `response`: `status`,
`contentType`, `bodyText` (byte-for-byte what the server wrote) and `body`.

## Swift replay

`SimpleFINServerOracleReplayTests`:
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

The direct path differs from Actual's server in eight ways, each an open
divergence on `bridgeClientMatchesTheServerPath` with the cases it affects:
a row without a `pending` key is not booked (OP-131); notes come from
`extra.notes`, not the description (OP-132); the payee falls back to
`extra.payee` and the description (OP-133); an `errlist` entry fails the
account (OP-134); a separate `pending` array is imported (OP-135); a repeated
id keeps only the first row (OP-136); rows carry the account currency, not
USD (OP-137); numeric amounts are read where the server fails (OP-138).
