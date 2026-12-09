# Sync timestamp parity harness

Oracle for the timestamps Actual's sync protocol is built on: `Timestamp.parse` and `toString`,
the hash the merkle inserts, `send` and `recv` of the hybrid logical clock, `since`,
`makeClientId`, and the check the sync server runs on every new message. Generated from Actual's
own code at the pinned release (`config/parity/oracle-pin.json`, v26.12.0). Actualist's
counterparts are `SyncTimestamp` (`parse`, `validateRemoteBatch`, `clampedSince`),
`HybridLogicalClock` (`next`, `observe`, `makeClientID`) and `MerkleHash` (`canonical`, `hash`).

Domain: `sync-timestamp` in `config/parity/domains.json`. Fixture:
`ActualistTests/Fixtures/ActualCore26_12_0/SyncTimestamp/` (`sync-timestamp-contract.json`,
`sync-timestamp-manifest.json`). It is a separate domain from `sync-merkle`: that generator runs
upstream's whole `_fullSync` against a mock server and never calls `Timestamp` directly.

```sh
ACTUALIST_PARITY_ORACLE_ROOT=<clean checkout of the pinned tag> node scripts/sync-timestamp-parity/generate.mjs [--check]
node scripts/sync-timestamp-parity/verify.mjs
```

Two runs, about 1.5 seconds in all:

- `crdt-runner.template` runs under the crdt package's own vitest config and calls the real
  `Timestamp` class (`packages/crdt/src/crdt/timestamp.ts`). `Date.now` is replaced by each
  operation's wall clock and uuid's `v4` by each client id case's fixed value (uuid is random).
- `server-runner.template` runs under the sync-server package and calls the server's own message
  store, `sync()` in `packages/sync-server/src/sync-simple.js` (the function behind
  `POST /sync/sync`), on a fresh SQLite group database per case, with `Date.now` replaced per
  step. Its `getTimestampError` is not exported; calling `sync()` runs it as shipped.

Each runner is copied into a git-ignored folder of its package
(`scripts/parity/lib/oracle-scratch.mjs`) and removed afterwards; the oracle checkout is checked
clean before and after. `TZ=UTC`. Synthetic data only.

## Cases (210: 203 replayed, 7 oracle-only)

- **parse (97)**: strings given to `Timestamp.parse`: well formed (counters `0000` to `FFFF`,
  nodes of 1 to 16 characters in either case, leap days, the epoch and `9999`), malformed (missing
  or extra parts, counters past `FFFF`, years before 1970 or past 9999, months, days, hours and
  seconds out of range, Actualist's own `actualist-pending-*` drafts), and the same fields in
  other spellings that `Date.parse` and `parseInt` read (no milliseconds, date only, offsets, a
  space for `T`, short counters, `0x`-prefixed counters, nodes with punctuation or accents). Each
  records millis, counter, node, the canonical `toString()` and `hash()` (the unsigned murmur
  value; the merkle inserts it as `hash | 0`).
- **nonString (6, oracle-only)**: `null`, `undefined`, a number, an object, an array and an
  already parsed `Timestamp` given to `parse`. Actualist reads only Swift strings.
- **order (15)**: pairs compared with `<` and `>` on the parsed objects (their `valueOf` is the
  canonical text): millis, counter, node tiebreak, node case, zero padding, lower-case counters,
  `Timestamp.zero` and `Timestamp.max`.
- **since (3)**: `Timestamp.since(iso)`, compared with `SyncTimestamp.clampedSince` at the drift
  ceiling and with nothing stored.
- **clientIDs (5)**: `makeClientId()` for fixed uuids.
- **clocks (54)**: sequences of `send`, `recv`, a receive of raw text and a receive of a batch
  (upstream receives the batch's latest timestamp, `receiveInTransaction` in loot-core
  `sync/index.ts`; the runner reproduces that selection) from a fresh clock or a given initial
  timestamp: stutter, regression, the drift limit at exactly 300000 ms and 300001 ms, counter
  overflow at `FFFF` (and 65537 sends from zero), the node a clock writes, a receive at the limits
  (including into a clock already at `FFFF`), and the write after a receive.
- **servers (30)**: batches posted to the sync server's store: valid, at and past the drift
  limit, malformed, lenient spellings, batches with the bad timestamp first or last, a rejected
  batch followed by a good one (nothing is stored), and a timestamp the server already stores.

## Swift replay

`ActualistTests/SyncTimestampOracleReplayTests.swift` (helpers in
`SyncTimestampOracleReplaySupport.swift`, case ids in `SyncTimestampOracleCaseIDs.swift`). No
database is involved.

- parse: `SyncTimestamp.parse`, plus `MerkleHash.canonical` and `MerkleHash.hash(of:)`.
- order: parsed timestamps compared by `MerkleHash.canonical`.
- since: `SyncTimestamp.clampedSince`.
- clientIDs: `HybridLogicalClock.makeClientID(uuid:)`.
- clocks: a `HybridLogicalClock` seeded like `Timestamp.init`. A send is `next(now:)`, compared
  by its text or its refusal (`storedChangeDatedInFuture` is Actual's `ClockDriftError`,
  `hybridLogicalClockOverflow` its `OverflowError`). A receive is
  `SyncTimestamp.validateRemoteBatch(receivingFrom:)` with the clock's timestamp and then
  `observe`, compared by outcome only: Actualist
  has nothing that returns what `recv` returns, so its effect shows only in the next send.
- servers: `SyncTimestamp.validateRemoteBatch` on each posted batch, against the server's
  `invalid-timestamp` and `clock-drift` verdicts. This is the check Actualist runs on a batch it
  pulls, so it must refuse what the server refuses and accept what the server accepts.
  `SyncTimestampRejectionTests` already pins how Actualist words the server's 400 bodies; this
  fixture pins which timestamps the server refuses.

## Oracle-only

The six non-string `parse` inputs, and `server-duplicate-of-stored-skips-validation` (the server
skips the check for a timestamp it already stores; Actualist's batch check has no stored set).

## Not compared

- What `recv` returns, and the rolled-back clock after a refused batch beyond the next send.
- The server's stored list after a rejected batch (recorded, not compared).
- The merkle trie itself (`sync-merkle`) and the 400 body wording (`SyncTimestampRejectionTests`).
- What Actual does with a pulled message whose timestamp does not parse. Its decoder yields
  `null` and the caller then fails on `null.millis()`; Actualist rejects the batch with
  `invalidSyncTimestamp`. Both refuse, so it is not compared.

## Differences found

Recorded as `OP-228` to `OP-233` and `OP-235` in `config/parity/known-divergences.json`: four ways a
timestamp that Actual parses is refused by Actualist (node text, counter text, wall-time spelling,
rolled-forward dates), a write after a receive one counter lower, and two node rewrites in the clock (case, zero padding). None
is reachable with timestamps Actual's own clients write.
