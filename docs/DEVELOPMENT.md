# Development

Actualist is a SwiftUI app for iPhone and iPad, targeting iOS 26+.
Use macOS and Xcode 26 or later.

## Build and run

Open `Actualist.xcodeproj`, select the `Actualist` scheme, and run in Xcode.

The command-line helpers resolve their simulator through `scripts/lib/simulator.sh`.
It looks for an available simulator matching `ACTUALIST_SIMULATOR_NAME`,
`ACTUALIST_SIMULATOR_DEVICE_TYPE` and `ACTUALIST_SIMULATOR_RUNTIME`, and creates
one when none exists, so deleted simulators come back on the next run.
`ACTUALIST_SIMULATOR_ID` pins a specific simulator while it exists. Set any of
these in `scripts/lib/destinations.sh` (copied from
`scripts/lib/destinations.example.sh`; machine-specific and gitignored).

```sh
scripts/run-ios-simulator.sh --boot
```

The helper builds, installs, and launches the app. `--no-launch` builds and
installs without launching; `--help` lists the options.

## Side-by-side development app

Use the shared `Actualist Dev` scheme for a development build that can be
installed beside the regular app:

```sh
ACTUALIST_SCHEME='Actualist Dev' scripts/run-ios-simulator.sh --boot
```

The Dev scheme uses the `Dev` build configuration for every action, including
Archive. It builds `com.sporez.actualist.dev` with the display name
`Actualist Dev`, the Dev app icon, a separate widget identifier, and the
`group.com.sporez.actualist.dev` App Group. The regular `Actualist` scheme and
its Debug and Release identities remain the defaults.

Physical-device installation requires an Apple developer account in Xcode and
provisioning for both `com.sporez.actualist.dev` and
`com.sporez.actualist.dev.widgets`, each using the Dev App Group. A wildcard
profile cannot authorize App Groups. Select `Actualist Dev` and automatic
signing with your team to create the separate profiles; keep the regular app's
identifiers and App Group unchanged.

Only the regular app requests FinanceKit financial data access. It retains
the transaction picker entitlement for compatibility. The Dev app and both
widgets omit both entitlements. Use the demo Bank Sync preview for synthetic
UI checks. Real Wallet access needs an eligible device and a provisioning
profile that authorizes the regular app’s FinanceKit entitlements.

Select the same scheme explicitly when running tests against the Dev app:

```sh
ACTUALIST_SCHEME='Actualist Dev' scripts/test.sh unit BankSyncReconcilerTests
```

`ACTUALIST_SCHEME` accepts only `Actualist` and `Actualist Dev`. The simulator
helper derives the matching bundle identifier and refuses conflicting bundle
or configuration overrides before uninstalling or installing an app.

## Apple Watch

The iPhone app embeds `ActualistWatch`, a watchOS 26 app, and its complication
extension `ActualistWatchWidgets`. Building the iPhone app therefore needs the
watchOS platform: install it in Xcode → Settings → Components, or run
`xcodebuild -downloadPlatform watchOS`.

Run the watch app alone with the `Actualist Watch` scheme. Its Dev configuration
builds `com.sporez.actualist.dev.watchkitapp`. Pair a watch simulator with an
iPhone simulator (`xcrun simctl pair <watch> <phone>`) to exercise the
connection between the two apps.

Without a phone, Debug and Dev builds can show a made-up budget for screenshots:

```sh
xcrun simctl launch <watch> com.sporez.actualist.dev.watchkitapp \
  -actualist-watch-sample -actualist-watch-open spending
```

`-actualist-watch-open` takes `overview`, `budget`, `spending`, `accounts`, a
sample category ID such as `dining`, `log`, `log-payee`, `log-review`,
`log-category`, `log-account`, `log-saved` or `log-waiting`. Add
`-actualist-watch-theme emberAmber` for another theme or `-actualist-watch-text 8`
for a larger text size, from 0 to 11.

Apple Watch Series 8 and older run `arm64_32`, where Swift's `Int` is 32 bits.
Simulators are 64-bit and never show the difference. The phone therefore sends
the watch display text instead of stored amounts, and shared files must not use
larger `Int` literals. Compile for the device after changing one:

```sh
xcodebuild -project Actualist.xcodeproj -scheme 'Actualist Watch' \
  -configuration Release -destination 'generic/platform=watchOS' \
  -derivedDataPath .derivedDataWatch build CODE_SIGNING_ALLOWED=NO
```

A physical install needs provisioning for the `.watchkitapp` and
`.watchkitapp.widgets` identifiers, both with the app's App Group.

## Demo budgets

Use the bundled offline demo for UI checks:

```sh
scripts/run-ios-simulator.sh --boot --reset --demo --screen budget --screenshot
```

For a tracking budget, replace `--demo` with `--tracking-demo`.
**`--reset` uninstalls the simulator app and removes its local data.** Run this
example only on a confirmed disposable installation. Without reset, a demo
flag preserves an existing real selected budget, which can resume normal
server sync and appear in screenshots. Once entered, the bundled demos
themselves are offline; a demo flag alone does not guarantee demo mode.

Screens include `budget`, `spending`, `accounts`, `reports`, `settings`, and
`uncategorized`. Settings paths can be nested, such as `settings/appearance`.
Screenshots are saved under `.artifacts/screenshots/`.

Debug and Dev builds never ask for an App Store rating. Add
`--review-prompt-now` (launch argument `-actualist-review-prompt-now`) to ask
after every successful budget assignment, Move Money, Apply Templates or saved
transaction, demo included. A development build always shows Apple's prompt,
with Submit disabled.

Regenerate both offline demos from the repository root with Python 3.10 or later.

```sh
python3 scripts/generate-demo-budget/generate_demo_budget.py
```

The generator reads New Budget’s `ActualStarterSchema.sql` raw literal and
pinned migration list, then populates fictional data through
`DemoBudget.fixtureMonth`. It updates the envelope archive’s SHA-256 and byte
count in Swift and increments `DemoBudget.fileID` only when the digest changes.
With the same inputs and SQLite and compression versions, repeat runs produce
identical archives. Use `--output` with a different path for a standalone
envelope zip without changing the bundled demos or Swift constants.

The tracking fixture contains July–September 2026. Past months show Saved or
Overspent and current/future months show Projected Savings.

## Checks

Run the mechanical check and tests appropriate to the change:

```sh
scripts/check.sh

# Affected unit suite
scripts/test.sh unit BankSyncReconcilerTests

# All unit tests
scripts/test.sh unit

# Affected UI test
scripts/test.sh ui AdaptiveSettingsUITests/testCompactSettingsCategoriesOpenByTappingRows

# Full unit and UI suites
scripts/test.sh all
```

Use focused tests for contained changes, full unit coverage for shared money,
database, or sync changes, and inspect affected screens for UI changes. Releases
require full unit and UI coverage. Documentation-only changes need no app tests.
Avoid repeating passing checks when the relevant code is unchanged.

Helpers use the resolved simulator's UDID and `.derivedData`.
`scripts/test.sh --dry-run unit` prints the command without running Xcode.

UI tests run in parallel on four clones of the configured simulator
(`ACTUALIST_UI_TEST_WORKERS` changes the count), and the
suites listed in `serial_ui_suites` at the top of `scripts/test.sh` run after
them in a serial pass. `ACTUALIST_TEST_PARALLEL=0` forces one serial pass for
diagnosis. On the first launch of a demo UI test, pass
`-actualist-replace-demo-for-ui-testing` to reset preferences and install
the archived dates. Only tests that need dates relative to today should
also pass `-actualist-demo-current-dates` on that launch, even when it just
sets up the theme. Omit both flags on relaunch to keep the installed data.
Detailed agent verification rules live in
[AGENTS.md](../AGENTS.md#testing-scope-and-reuse).

## Parity oracles

The parity harnesses run real Actual code to produce the expected values that
Actualist's oracle tests compare against.

- **Pin:** `config/parity/oracle-pin.json` names the pinned Actual release
  (tag, full commit, package version, fixture folder). No harness keeps its
  own copy.
- **Domains:** `config/parity/domains.json` maps each Actual-compatible area to
  its production paths, harness, fixture folder, Swift oracle suites and
  coverage status.
- **Fixtures:** generated fixtures live in one folder per pin, such as
  `ActualistTests/Fixtures/ActualCore26_12_0/`. Their expected values are never
  edited by hand.

### Oracle checkout

Clone Actual at the pinned tag outside this repository, run
`yarn install --immutable`, and point the harnesses at it:

```sh
export ACTUALIST_PARITY_ORACLE_ROOT=/path/to/actual
```

`scripts/parity.sh` also reads it from the gitignored `scripts/lib/lab.env`
(copied from `scripts/lib/lab.example.env`) when it is not already set.
Running a generator directly still needs the variable in the environment.

Every generator refuses to run unless that checkout is at the pinned commit
and tag with a clean tree, and checks again afterwards. Generators that write
into the checkout need their own clone when run in parallel. Nothing in
`scripts/check.sh` needs the oracle, so a clone without one still passes.

### Everyday use

```sh
scripts/parity.sh status            # domains, coverage, open divergences
scripts/parity.sh touched           # domains the working tree touches
scripts/parity.sh touched main..HEAD
scripts/parity.sh verify tracking   # hash check, regenerate-and-diff, Swift suites
scripts/parity.sh --dry-run verify tracking
scripts/parity.sh verify-all        # every domain, one Swift test run
scripts/parity.sh upstream          # is there an Actual release newer than the pin?
```

`verify` runs the domain's fixture hash check. When
`ACTUALIST_PARITY_ORACLE_ROOT` is set, it then regenerates the fixture into a
temporary folder and diffs it against the committed copy. Finally it runs the
domain's Swift oracle suites through `scripts/test.sh`. Without the oracle it
says the regenerate step was skipped.

`verify-all` runs every domain's hash check and regenerate-and-diff in turn,
then one `scripts/test.sh` run with all of their Swift oracle suites, so Xcode
starts once. A failing suite fails every domain in that run; use `verify
<domain>` to find which one. It is for a re-pin or a release check. For an
ordinary change, run `verify` for each touched domain.

`upstream` lists Actual's release tags with `git ls-remote` and reports any
newer than `config/parity/oracle-pin.json`. It exits 1 when one exists and 2
when it cannot reach GitHub. `verify` and `verify-all` print the same line as
a notice and never fail on it, so a run offline still works.

### Checking transaction file imports

Use `scripts/parity.sh verify file-import` for parsing and column mapping.
Use `scripts/parity.sh verify bank-sync-matching` for the matching logic
shared with Bank Sync. Run the relevant checks for the code you changed.

`scripts/test.sh ui TransactionCSVImportUITests` stages synthetic files in
the simulator's demo budget. It exercises settings, review, saving and repeat
imports. Test the system picker separately by opening an account and choosing
**… → Import / Export → Import Transactions…** with a file saved in Files.

The opt-in [live interoperability check](../scripts/parity/live-lab-file-interop/README.md)
compares CSV imports and ZIP round trips against a disposable Actual server.
Both importers select the same category column explicitly. This check covers
the stored and synced rows. The file-import oracle covers automatic selection.

### Known divergences

When an oracle test finds that Actualist differs from Actual and the fix is not
done yet:

1. Add an entry to `config/parity/known-divergences.json` with its `OP-nn`, domain,
   test cases, summary, opened date and review-by date. When one parameterized
   test carries several divergences, each entry also lists its `fixtureCases`.
   These are the fixture case IDs it covers, and two entries can't claim the
   same one.
2. Wrap that case's comparison in `withKnownIssue("OP-nn: ...")`.
   `isIntermittent` is not allowed. When the fix lands the test fails until the
   marker and the entry are removed together.

When the maintainer decides to keep a difference, its entry gets
`"status": "intended"`, a `decided` date and a `reason`, and keeps its marker. If
Actualist's behavior later changes, the test goes red.

`scripts/lint-known-divergences.sh`, run by `scripts/check.sh`, enforces this
and lists open and intended entries. `scripts/parity.sh gate <range>` fails while an open
entry sits in a domain the range touches, unless it is acknowledged with
`--ack OP-nn`; intended entries never block. The TestFlight release script and the dev-to-main merge use it.

### Adding a harness

Each harness has:

- a generator that takes the oracle only from `ACTUALIST_PARITY_ORACLE_ROOT`
  through `scripts/parity/lib/oracle-pin.mjs`, writes the fixture plus a manifest
  (pin, oracle source hashes, generator hash, seed, case count, fixture hashes),
  and supports `--check` (regenerate into a temp folder and diff);
- a `verify.mjs` that checks the manifest and hashes without the oracle;
- a README that lists every normalization rule (only IDs, timestamps and
  ordering Actual leaves unspecified; never amounts);
- one Swift oracle suite that replays every case through production code and
  compares the whole normalized output;
- an entry in `config/parity/domains.json`.

### Moving to a new Actual release

1. Clone Actual at the new tag and run `yarn install --immutable`.
2. Update `config/parity/oracle-pin.json`, then `git mv` the fixture folder to
   the new name so the regenerated diff stays reviewable.
3. Run each harness's `generate` command from `config/parity/domains.json`.
   The csv-export-interop source-freeze hashes need recomputing.
4. If an upstream source a generator reads has moved, update its source list.
5. Run `scripts/check.sh`, then `scripts/parity.sh verify <domain>` for each
   covered or partial domain.
6. Review every changed expected value. Each one is either an upstream change
   Actualist already matches or a divergence: record it as an `OP-nn` finding
   and fix it separately. Map changed case IDs; never drop them.

## Code basics

Keep reads and writes behind `LocalFirstActualStore`, financial logic outside
SwiftUI views, and stored money in integer minor units. Use native SwiftUI
controls and Liquid Glass. New Swift files inside the existing synchronized
Xcode groups are picked up automatically.

Use synthetic or throwaway budgets for testing, and keep credentials and
personal financial data out of the repository.

## TestFlight

Build highlights come from `TestFlight-Note` commit trailers. The trailer
format is documented in [AGENTS.md](../AGENTS.md#commit-and-testflight-notes).

The generated What to Test text is only this build's changes: up to three
headings (`New`, `Fixed`, `Changed`), each with `- ` bullets, and nothing else.
It has no app name, version, build number, intro, previous build, closing text
or support text. `scripts/testflight-release.sh notes` writes a draft from the
newest note per topic since the last released tag, one bullet per sentence.
Most testers barely skim, so shorten the draft to one short line per bullet,
leading with what the tester notices and leaving out how it works. Put a
warning the tester must act on in the bullet it concerns, and aim for 15
bullets or fewer. The upload and the GitHub prerelease use the file as is.

Do not prepare or bump a release just to validate documentation.
