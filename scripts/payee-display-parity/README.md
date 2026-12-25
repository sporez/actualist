# Payee display parity harness

Oracle for the name Actual shows for a payee: which payees its screens are given at all, the name
each carries, the desktop table's and mobile list's payee text per transaction (splits included),
and the rules and schedules screens' text per payee. Generated from Actual's own code at the pinned
release (`config/parity/oracle-pin.json`, v26.12.0). Actualist's counterparts are
`PayeeDisplayName`, the transaction name maps and read joins, and `TransactionRowSemantics`.

Domain: `payee-display` in `config/parity/domains.json`. Fixture:
`ActualistTests/Fixtures/ActualCore26_12_0/PayeeDisplay/` (`payee-display-contract.json`,
`payee-display-manifest.json`).

Replay: `PayeeDisplayOracleReplayTests` replays the name maps, read joins, review names,
rule editor choices, payee list, editor names and row text.

```sh
ACTUALIST_PARITY_ORACLE_ROOT=<clean checkout of the pinned tag> node scripts/payee-display-parity/generate.mjs [--check]
node scripts/payee-display-parity/verify.mjs
```

Two runs: `data-runner.template` in loot-core seeds the synthetic budget (`cases.mjs`) and records
`payees-get`, `accounts-get` and the transactions query; `screen-runner.template` in desktop-client
renders `useDisplayPayee`, `TransactionListItem`, the rules list's `Value` and `DisplayId` on that
data. Only the one-line text component is replaced, by a marked span, so the mobile row's payee
line can be read back.

The oracle checkout must be at the pinned commit with a clean tree and `yarn install` done. It is
checked before and after the run. Each runner and a config wrapping the package's own go into a
git-ignored folder under the package's `test-results/` (`scripts/parity/lib/oracle-scratch.mjs`),
removed in a `finally`, at exit and on SIGINT or SIGTERM. Synthetic data only.
