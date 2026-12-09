# Cleanup groups parity harness

Oracle for the cleanup groups a budget keeps: which groups Actual tombstones as orphans after cleanup
definitions change (`tombstoneOrphanCleanupGroups`, loot-core `budget/cleanup-groups.ts`, called by
`storeTemplates` and the cleanup note store) and how it resolves a group name (`createCleanupGroup`).
Generated from Actual's own functions at the pinned release (`config/parity/oracle-pin.json`, v26.12.0).
Actualist's counterpart is the orphan tombstoning in `TemplateApplySQL` that runs when a template is
applied.

Domain: `cleanup-groups` in `config/parity/domains.json`. Fixture:
`ActualistTests/Fixtures/ActualCore26_12_0/CleanupGroups/`
(`cleanup-groups-contract.json`, `cleanup-groups-manifest.json`). The `categories` domain covers category
and group deletion with a transfer, and `apply-templates` the engine; neither compares `cleanup_groups`.

```sh
ACTUALIST_PARITY_ORACLE_ROOT=<clean checkout of the pinned tag> node scripts/cleanup-groups-parity/generate.mjs [--check]
node scripts/cleanup-groups-parity/verify.mjs
```

The oracle checkout must be at the pinned commit with a clean tree and `yarn install` done. The runner
lives in a git-ignored scratch folder of the loot-core package and is removed afterwards
(`scripts/parity/lib/oracle-scratch.mjs`, `scripts/parity/lib/oracle-harness.mjs`). Synthetic data only.

## What runs

`oracle-runner.template` seeds one group, two live categories and a deleted one, and four cleanup groups
(three live, one already deleted), stores each case's `cleanup_def` text, and calls the real function.
Actual's function writes with plain SQL, so it records no sync message; the rows are what is compared.

18 orphan cases: references from live and deleted categories, shared and multiple references, a deleted
or unknown group referenced, entries without a group id, empty lists, and definitions that are not JSON
(Actual errors with `malformed JSON`, and the update does not happen). Four resolve cases (a new name, a
name with other case and padding, a deleted group's name which is revived, a blank name) are oracle-only:
Actualist never creates cleanup groups.

## Swift replay

`CleanupGroupsOracleReplayTests` seeds the case's tables, gives one category a stored template, applies it
(`TemplateApplySQL.budgetTemplateApply`, committed through the outbox), and compares the
`cleanup_groups` rows and whether the step failed. Unreadable definitions refuse the apply, leave the
groups intact, and queue no Actualist writes.
