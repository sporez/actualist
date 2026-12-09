# Rule editor parity harness

Oracle for the rule editor: which operators and fields it offers, what changing a condition's field or
operator or an action's operation or field does to the rule, which stored rules it opens or refuses, and
what it saves. Generated from Actual's own `RuleEditor` component, shared rule functions and rule handlers
at the pinned release (`config/parity/oracle-pin.json`, v26.12.0). Actualist's counterpart is the rule
editor sheet, driven through `RuleEditorDraftState`, `RuleCondition`/`RuleAction` and `RuleSQL`.

Domain: `rule-editor` in `config/parity/domains.json`. Fixture:
`ActualistTests/Fixtures/ActualCore26_12_0/RuleEditor/` (`rule-editor-contract.json`,
`rule-editor-manifest.json`).

It is a domain of its own rather than part of `rules` because the two run different Actual code. The `rules`
fixture replays `runRules` (evaluation) in loot-core's database; this one renders the desktop client's
`RuleEditor` in jsdom and needs its own runner, source hashes and manifest.

```sh
ACTUALIST_PARITY_ORACLE_ROOT=<clean checkout of the pinned tag> node scripts/rule-editor-parity/generate.mjs [--check]
node scripts/rule-editor-parity/verify.mjs
```

The oracle checkout must be at the pinned commit with a clean tree and `yarn install` done. It is checked
before and after the run. Each runner and its config go into a git-ignored folder of its package
(`scripts/parity/lib/oracle-scratch.mjs`) and are removed afterwards. Synthetic data only. Generation takes
about a minute.

## What runs

1. **Load** (`server.template`, loot-core): each case's stored rule (the conditions and actions text a
   budget file holds, with the internal field names `description`, `acct`, `imported_description`) goes
   through `ruleModel.toJS`, the `Rule` constructor and `Rule.serialize`, which is what budget load and
   `rules-get` do. `makeRule` also migrates ids through the payee mapping table, which a synthetic budget
   has no rows in, so that one step is left out. A rule whose constructor throws a `RuleError` is not loaded
   by Actual at all, and is recorded as not editable.
2. **Client** (`client.template`, desktop-client): Actual's real `RuleEditor`, the component the desktop rule
   modal and the mobile rule page both render, is mounted with that rule. Each step is taken through the
   editor's own controls (the field, operator, any/all selects, the stage buttons and Save; the selects are
   opened and the entry pressed by its label). What the editor shows is read from its DOM: each condition's
   field, operator and the operators its select offers, each action's operation and field, and the field
   lists when a case asks. The labels are turned back into keys through the editor's own `mapField`,
   `friendlyOp` and `getAllocationMethods`. A rule the editor cannot render (it throws) is recorded as not
   editable. Only the connection is mocked; `rule-add` and `rule-update` record the rule the editor sends.
   The shared functions (`getValidOps`, `isValidOp`, `parse`, `unparse`, `makeValue`, `getFieldError`,
   `sortNumbers`, `deserializeField`, `rangeForCondition`, `normalizeConditionRange`) and the label tables
   are also called directly.
3. **Finish** (`server.template`): each rule the editor sent goes through the `rule-validate` handler, which
   `rule-add` and `rule-update` run first, the message the editor shows for each error type
   (`getFieldError`), and `serializeConditionsOrActions`, which is what is written to the budget file. A save
   is blocked when the handler returns an error or the rule model rejects it.

`cases.mjs` is the plan. Each case is a stored rule and the steps a person takes, named by the editor's own
keys (`payee`, `account`, `amount-inflow`).

## Cases

| Family | Count | What it checks |
| --- | --- | --- |
| `ops-*` | 18 | The operators offered for a stored condition on each field, with and without the inflow/outflow option, with a recurring date and with oneOf, and the rule saved unchanged. |
| `field-*` | 75 | Changing a condition's field from six starting conditions to each of the 11 fields the editor offers, plus the field list itself. |
| `op-*` | 60 | Changing a condition's operator for id, string, number and date fields, including operators the select does not offer. |
| `load-*` | 15 | Stored isbetween values that are bare, null, half-formed, text, reversed or fractional. |
| `stored-*` | 90 | Stored shapes: missing or wrong type, public field names, unknown fields and operators, options, text and null values, partial dates, regexes, empty sides. |
| `rule-*` | 14 | Stage and any/all, stored and changed, and unknown stages. |
| `action-*` | 91 | Stored action shapes (set for each field, prepend, append, delete, link-schedule, split allocations, formulas, templates), changing an action's operation or field, and the action selects. |
| `session-*` | 7 | Several steps in a row, an unavailable step, saving twice. |
| `shared-*`, `labels-*` | 10 | Direct calls to the shared functions and the editor's label tables. |

## Swift replay

`RuleEditorOracleReplayTests` (through `RuleEditorOracleReplay`) seeds each stored rule into a starter
database, reads it with `RuleSQL.fetchRules`, takes the case's steps the way the editor views do and saves
through `RuleSQL.updateRuleMessages`, then compares:

- **`editable`**: Actual opened the rule in its editor; Actualist produced an editable draft. A rule that
  is view-only in Actualist has nothing else to compare.
- **`states`**, on opening and after every step: each condition's field, operator and offered operators
  (`RuleCondition.selectedFieldChoice`, `selectedOperationChoice` and `offeredOperations`, with a blank
  field read as null and a blank operator as `?`), the condition field list when asked, and each action's
  operation and field.
- **`unavailable`**: steps whose choice the control does not offer (an operator not in the list, a field
  not in the list).
- **`saves`**: whether Save is blocked (`canRoundTripAndEvaluate`) and, when it is not, the stored stage,
  match mode, conditions and actions text.
- **`labels-*`** are oracle-only: the replay checks field, operator and action values, without
  comparing the words shown in the editor.

An editable rule is opened as the sheet opens it, through `RuleEditorDraftState.openedDraft`. A field or
operator change is applied as `RuleConditionEditor` applies it: the picker writes its binding and
`onChange(of: operation)` then runs `RuleEditorDraftState.valueForChangedOperation`. An action's operation
and field go through `RuleEditorDraftState.action(afterOperationChange:from:)` and
`action(afterFieldChange:from:)`, and the set-field list is `RuleAction.setFields(splitIndex:)`.

### Oracle-only cases

Thirteen cases are oracle-only, with the reason in the manifest. Three read the action operation and field lists
of `RuleActionEditor`, which are literals in a SwiftUI body with no production seam to read them from. The
shared-function vectors (`shared-type-table`, `shared-parse-unparse`, `shared-make-value`,
`shared-sort-numbers`, `shared-deserialize-field`, `shared-ranges`) have no Swift counterpart function; the
editor cases cover the same behavior. `shared-field-errors` has none because Actualist shows no per-row
message: Save is disabled. Three `labels-*` cases record wording, which is outside the Swift replay.

### Not compared

- The value inputs: the editor is driven through its selects, stage buttons and Save, not through its
  value controls. A value is compared where a step carries it into the saved rule (a range seeded from an
  amount or a date, a list wrapped or unwrapped, a value cleared).
- The add-condition and add-action buttons, the split controls, the formula and template buttons, and
  deleting a row. Actualist's add-condition default is a literal in `RuleEditorView`.
- The rules page's text for a stored rule (`ConditionExpression`, `ActionExpression`), the match preview
  and the schedule picker.
- `RuleValueEditor`'s amount text state.
- A rule Actual's loader drops (an unknown field or operator, a wrong value type) is recorded as not
  editable. Actualist lists it view-only; the rules list is not compared.

### Known differences

`config/parity/known-divergences.json` (`rule-editor` domain) lists each difference with
its cause and fixture cases. They are marked with `withKnownIssue` around the one case's comparison.
