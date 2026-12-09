# Budget notes parity harness

Oracle for category, category group, account and budget-month notes: saving a note and whether a stored
note counts as present. Generated from Actual's own handlers and its notes button at the pinned release
(`config/parity/oracle-pin.json`, v26.12.0). Actualist's counterpart is
`EntityNoteWorkflows.setEntityNoteAndRefresh` with `EntityNoteSQL`, and `ActualNoteBody`.

Domain: `budget-notes` in `config/parity/domains.json`. Fixture:
`ActualistTests/Fixtures/ActualCore26_12_0/BudgetNotes/`
(`budget-notes-contract.json`, `budget-notes-manifest.json`). Template note directives (`#template`,
`#goal`, `#cleanup`) have their own domain, `template-notes`; here they only show how notes are saved.

```sh
ACTUALIST_PARITY_ORACLE_ROOT=<clean checkout of the pinned tag> node scripts/budget-notes-parity/generate.mjs [--check]
node scripts/budget-notes-parity/verify.mjs
```

The oracle checkout must be at the pinned commit with a clean tree and `yarn install` done. Each runner
lives in a git-ignored scratch folder of its package and is removed afterwards
(`scripts/parity/lib/oracle-scratch.mjs`, `scripts/parity/lib/oracle-harness.mjs`). Synthetic data only.

## What runs

- **Write cases** (`write-runner.template`, loot-core): a small budget (one account, one group, a live
  and a deleted category) seeded through upstream's db functions; the stored note, if any, is inserted;
  the runner sends what Actual's notes modal sends (`NotesModal`: `notes-save` `{id, note}` only when the
  edited text differs from the stored note, null without a row) to the real handler, with sync in offline
  mode so every CRDT message is recorded. Ids are the ones the UI saves under: the category or group id,
  `account-<id>`, `budget-<month>`.
- **Read cases**: the AQL read `useNotes` runs (`q('notes').filter({id}).select('*')`) and `notes-get`; then
  Actual's real `NotesButton` (`button-runner.template`, desktop-client) is rendered with those rows as
  the query data (only `#hooks/useQuery` is replaced, so the real `useNotes` and button decide). The
  button leaves off its `hover-visible` class exactly when the note counts as present; that is `hasNotes`.

Each write case has the text Actual's editor holds (`typed`, the whole note) and what the same edit
leaves in Actualist's editor (`userBody`), which hides the `#template`, `#goal` and `#cleanup` lines.

## Swift replay

`BudgetNotesOracleReplayTests` seeds the case's tables (`before`) into a starter-schema budget, saves the
note through `setEntityNoteAndRefresh` and compares the net CRDT writes, the notes rows and whether the
save was refused; read cases compare `ActualNoteBody.hasUserNote` of the production read with `hasNotes`.
Differences from Actual: OP-257 to OP-260.
