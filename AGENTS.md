# AGENTS.md

Guidance for coding agents working on Actualist.

## Project Intent

Actualist is a native iOS 26+ local-first client for Actual Budget. It talks to
the normal Actual server sync API, stores an imported SQLite budget locally,
applies CRDT messages, and renders from the local database. The app no longer
relies on the sibling `actual-http-api` package or its REST/OpenAPI contract.

Preserve the visual direction: dark, compact, rounded, money-forward, Liquid
Glass-aware, and optimized for repeated budget review.

## Current References And Applicability

- Development pipeline: `docs/DEVELOPMENT.md`.
- Mechanical gate: `scripts/check.sh`. Run it before handing off a change, or
  reuse an applicable result when its relevant inputs are unchanged. It covers
  whitespace, Liquid Glass, UIKit views, date ownership, tombstone messages, the server token header, owned patterns, central-type extension files, structure ownership (central-type members, `+X` files, store conformances, requirement defaults, size-exception lengths and size reviews), code citations in docs, the privacy policy's Effective date against its last text change, sheet detents, reference plan links, concurrency escape hatches (`@unchecked Sendable`,
  `nonisolated(unsafe)`, `Task.detached`, `try? await Task.sleep` need an adjacent
  `// Invariant:` comment), private identifiers (patterns from an optional
  gitignored list), TestFlight trailers when present in the unpushed range or
  fallback HEAD commit, internal IDs in unpushed commit messages, per-commit test caps and oracle-gap comments on unpushed commits
  (`scripts/lint-test-commits.sh`), parity domain validation and fixture hashes, the
  known-divergence registry, Actual ports outside every parity domain,
  presence of a synchronized-root marker and app, unit and widget path strings
  in the project, and file-size signals. It also reports touched parity domains and test growth (net @Test and test lines, store or database fixtures added) without failing on them.
  It does not replace tests. Review target membership separately, including
  the UI-test target. The touched-file failure at 1,000 lines applies to
  unlisted Swift files under `Actualist/`. The 800-line review check covers
  app and widget production files.
- Parity oracles: `scripts/parity.sh` and `config/parity/domains.json`; see
  Parity Oracles under Testing Scope And Reuse.
- Architecture guidance: `.agents/skills/actualist-architecture/SKILL.md`.
  Skill-aware clients expose it as `skill://actualist-architecture`.
- See [Build and run](docs/DEVELOPMENT.md#build-and-run) for machine-specific
  destinations, the optional simulator pin and automatic creation. Follow
  [Simulator Builds And Visual Verification](#simulator-builds-and-visual-verification).
- Optional maintainer guidance: a gitignored local overlay may supplement this
  file. Private planning references and machine-specific procedures belong
  there.

Apply explicit task scope and verification authorization before default workflow
preferences. A read-only audit or planning request is not implementation
authorization. Do not commit, push, publish, or perform unrelated cleanup unless
the task authorizes it.

The local overlay supplements this file; it should not maintain a competing
test-execution or recovery policy. Missing private references must not block an
ordinary public-clone task. If a request specifically depends on an unavailable
private reference, report that limitation.

Preserve pre-existing working-tree changes. Inspect the actual current files and
diff rather than assuming that HEAD or a previously published snapshot includes
all local work.

Report material contradictions among task instructions, repository guidance,
scripts, and observed behavior. Do not silently choose whichever interpretation
permits more work or easier validation.

## Phased Plans And Worker Delegation

- Prefer bounded worker delegation for substantial, self-contained work that can
  be handed back with concise findings or a focused diff. This includes
  read-only codebase research, test/fixture inventories, targeted review, and
  implementation—not only parallel coding. A worker can finish a sequential
  task before the main agent continues; independence from other workers is not
  required. Worker-model and cost preferences belong in the local overlay, not
  in repository-wide requirements.
- The main agent owns the plan, architecture decisions, dependency ordering,
  progress tracker, integration, and user communication.
- Give each worker a precise scope, relevant foreseeable edge cases, constraints,
  expected deliverables, and verification commands with explicit run limits.
- The verification budget is shared across the main agent and all workers.
  Delegating work does not create another budget.
- A plan states each phase's test budget: the expected net tests, with the
  edge cases that justify them (Test Economy). Progress reports give the
  phase's net tests from `scripts/lint-test-growth.sh --base <commit before the
  phase>`. If a phase exceeds its budget after excluding uncapped scenarios
  (Test Economy), stop and report the overrun without raising the budget.
- Parallel implementation does not authorize overlapping Xcode builds, test
  invocations, simulator launches, or other operations sharing the same
  simulator or DerivedData. Coordinate those operations through one owner.
- Require workers to report files changed, checks run, evidence locations,
  failures, blockers, and decisions needed.
- Inspect worker diffs and confirm required evidence before integration or a
  dependent phase. Do not rerun passing checks merely because a worker handed
  off, a phase ended, or a commit is being prepared.
- Implement small or tightly coupled changes directly when delegation would add
  more coordination or repeated investigation than it saves. Do not delegate
  merely to create a worker task or duplicate analysis already completed.
- Explicit instructions for a single-agent diagnostic take precedence over
  delegation preferences.

## Architecture At A Glance

- `Actualist/App/`: app entry, session lifecycle, background work, and app-wide
  coordination. `AppState` publishes app-wide session, settings, and routing;
  `AppSessionRecovery` owns credential availability, restoration, discovery,
  and stale-session identity without caching credential bytes.
- `Actualist/Features/`: screens, feature view models, focused coordinators,
  presentation models, and feature-local pure logic.
  Budget's `BudgetHoldViewModel` owns the shared compact/wide hold/release review;
  its sheet stays presentation-only and writes through the repository seam.
- `Actualist/Repositories/`: dependency-injection protocols and domain/display
  models. Production injects the store's `<Domain>Workflows` collaborators
  (`localFirstStore.budget`, `.transactions`, ...); Bank Sync receives its
  account/write, download, SimpleFIN, and Enable Banking seams separately.
  Reconciled-row review and unlock use `.reconciliation`; Wallet import uses
  `.walletImport` for Apple Wallet access, linking and imports. There are no concrete repository structs.
- `Actualist/LocalFirst/`: the observable store, cached local source of truth,
  CRDT write orchestration, sync, imports, and connection lifecycle.
- `Actualist/LocalFirst/Database/`: GRDB/SQLite reads, schema compatibility,
  calculations close to stored data, and atomic local write/outbox transactions.
- `Actualist/LocalFirst/Network/` and `LocalFirst/Sync/`: HTTP/wire transport,
  protocol decoding, sync abstractions, and CRDT message construction.
- `Actualist/Shared/`, `Models/`, `Persistence/`, `Security/`, and
  `DesignSystem/`: cross-feature domain helpers, shared models, app preferences,
  credentials/transport security, and visual primitives respectively.
- `Actualist/Widgets/` owns app-side widget snapshots and shared widget models;
  `ActualistWidget/` owns the extension UI and timelines.
- `Actualist/Watch/` owns the contract between the phone and watch apps and the
  phone's side of the connection. `ActualistWatch/` is the watchOS app and
  `ActualistWatchWidgets/` its complications. The phone holds the only database
  and does all money math. The watch receives display text, tones and ratios,
  never minor units: `Int` is 32 bits on Apple Watch Series 8 and older, and no
  simulator shows a value that does not fit. Compile for a device after changing
  a file the watch shares ([Apple Watch](docs/DEVELOPMENT.md#apple-watch)).
- `ActualistTests/` is a flat unit/integration suite named by production type or
  workflow; `ActualistUITests/` is grouped by visible surface.

Normal flow is View -> feature view model/coordinator -> repository protocol ->
`LocalFirstActualStore`, which orchestrates `BudgetDatabase` and sync/network
clients. Screens never read from network clients.

For unfamiliar or cross-layer work, load the architecture skill before choosing
an implementation seam.

## Local-First Backend

- The app connects to a normal Actual server, not the `actual-http-api` REST
  wrapper.
- Sync traffic uses Actual's `/sync/sync` protocol and local CRDT message storage.
- Reads must come from `LocalFirstActualStore` and `BudgetDatabase`, not from
  HTTP REST endpoints.
- Writes must generate Actual-compatible CRDT messages, apply them to SQLite,
  enqueue them in `actualist_outbox`, then reload local caches and
  opportunistically flush.
- Do not commit sync tokens, passwords, encryption keys, budget IDs, imported
  databases, or personal financial data.
- Test data must never name a real server. Use `example.com`-style hostnames
  and reserved documentation addresses (`192.0.2.x`, `198.51.100.x`,
  `2001:db8::`). When a test needs a private-network address, use `10.0.0.x`
  or `172.16.x.x`, never an address copied from a real network. Unit tests
  never connect to an address taken from test data. Live-server tests are
  opt-in and target only a disposable test server.

## Development Defaults

- Use Swift and SwiftUI only for app UI.
- Do not introduce UIKit UI code. One exception:
  `Features/Transactions/TransactionShareSheet.swift` wraps
  `UIActivityViewController`, because only it lets an app hand Messages a
  finished link preview (`LPLinkMetadata`); SwiftUI `ShareLink` sends a bare
  link. `scripts/lint-uikit-views.sh` keeps UIKit views out of every other file.
- Use a standard Xcode SwiftUI app project unless the user explicitly changes
  direction.
- Target iOS 26+.
- Enforce iOS 26 Liquid Glass for all glass-like controls, buttons, toolbars,
  floating navigation, and panels. Use only public SwiftUI Liquid Glass APIs:
  - `.buttonStyle(.glass)`
  - `.buttonStyle(.glassProminent)`
  - `.buttonStyle(.glass(...))`
  - `.glassEffect(_:in:)`
- Liquid Glass must be system-owned wherever SwiftUI provides native chrome.
  Do not wrap native toolbar buttons, tab bars, navigation bars, sheets, alerts,
  or menus in custom glass containers.
- Do not apply `.buttonStyle(.glass)`, `.buttonStyle(.glassProminent)`, or
  `.buttonStyle(.glass(...))` to buttons inside a SwiftUI `.toolbar`. Let the
  toolbar render its own Liquid Glass button chrome. Toolbar labels should
  usually be plain `Button` views with SF Symbols and optional font/control-size
  adjustments only.
- The main app navigation must use native `TabView` with `.tabItem`. Do not
  recreate the tab bar with custom `HStack`, `ZStack`, `safeAreaInset`, overlay,
  capsule, or `FloatingTabBar` views.
- Never place a glass-styled button inside a view that already has `.glassEffect`,
  and never place a `.glassEffect` wrapper around a native glass button. This
  creates the visible "button inside button" defect on device.
- Use `.glassEffect(_:in:)` only for standalone non-control panels or custom
  surfaces that are not themselves native SwiftUI chrome. If the element is
  clickable and should look like a button, prefer the appropriate native
  `Button` style rather than wrapping it in another glass shape.
- Do not use `GlassEffectContainer` in this app until it has been explicitly
  re-tested on a physical iOS 26 device. The first physical-device run after
  adding it crashed before app code with a system
  `OS_dispatch_mach_msg _setContext:` selector failure.
- Do not fake Liquid Glass with `.regularMaterial`, `.thinMaterial`,
  `.ultraThinMaterial`, `.thickMaterial`, blur overlays, translucent hand-rolled
  capsules, or custom material-backed toolbar containers.
- Row hit areas may still use `.buttonStyle(.plain)` when they should look like
  list rows instead of controls.

### Liquid Glass Examples

Toolbar buttons must be plain toolbar content. The toolbar supplies the glass.

```swift
ToolbarItem(placement: .topBarTrailing) {
    Button {
        Task { await load() }
    } label: {
        Image(systemName: "arrow.clockwise")
    }
    .font(.body.weight(.semibold))
    .controlSize(.small)
}
```

The main app tab bar must be native `TabView`, not a custom floating glass
control.

```swift
TabView(selection: $selectedTab) {
    BudgetView()
        .tabItem {
            Label("Budget", systemImage: "list.bullet.rectangle.portrait.fill")
        }
        .tag(AppTab.budget)
    // Add Spending, Accounts, and Reports with the same native structure.
}
```

Glass panels are allowed only for non-native, non-toolbar surfaces. Do not put
glass-styled buttons inside glass panels.

```swift
GlassPanel {
    HStack {
        Text("Server")
        Spacer()
        Text(status)
    }
}
```

Prominent standalone actions may use native glass button styles when they are
not inside native toolbar/tab chrome and not inside another glass surface.

Right:

```swift
Button {
    Task { await connect() }
} label: {
    Text("Connect")
        .frame(maxWidth: .infinity)
}
.buttonStyle(.glassProminent)
```

Pre-handoff visual rule: if any control looks like a smaller rounded rectangle
or capsule sitting inside a larger rounded rectangle or capsule, it is wrong.
Remove one layer of glass before handing off.

### State And Data Ownership

- Keep sync transport, SQLite/CRDT models, domain/display models, view models,
  and views separated.
- Keep SwiftUI views layout-focused. Do not put API composition, loading/error
  workflows, budget derivation, input interpretation/math, write orchestration,
  or screen state machines directly in views.
- SwiftUI views may format layout, bind controls, show state already prepared
  for display, and call view-model intent methods. They must not compute final
  money amounts, decide API payload values, mutate model state beyond local
  presentation toggles, or contain business rules hidden in button
  actions/gestures.
- Route reads and writes through the stable repository collaborators of
  `LocalFirstActualStore`. The store coordinates sync and local writes.
  Its current `BudgetSession` owns the database and the observable caches
  for that opening. Screens must never call transports directly or maintain
  a second source of truth for budget data.
- Show the current opening's cached snapshot immediately and refresh in the
  background when appropriate. Apply writes locally, enqueue outbox messages
  and reload affected caches before returning, then opportunistically flush.
  A budget switch replaces the session and its caches. A connection reset
  also discards discovery results, transports and provider state.
- Inject the production collaborators described in
  [Domain Ownership And Central Types](#domain-ownership-and-central-types)
  and inject fakes through the same repository protocols in tests.
- Put feature screen state, loading/error handling, expansion/selection state,
  submission state machines, and derived display logic in feature view models.
- Put reusable pure calculations or draft input interpretation in explicit
  value types/helpers owned by the feature or domain layer, then unit test
  them. Views should consume the resulting display state; repositories should
  receive the already-decided command values.
- `AppState` should coordinate app-wide session/settings/routing only. Do not
  grow it into a catch-all feature view model.
- Keep design values in a small theme/design-system layer instead of scattering
  colors and dimensions through views.
- Treat write actions as explicit flows with confirmation or clear review
  states; this app controls real budget data.
- Decode Actual sync metadata and local SQLite values defensively. Actual budget
  files may have schema differences across versions and migrated data.
- Store sync tokens and encryption keys in Keychain and never log them.
- Do not commit real server hostnames, sync tokens, passwords, encryption keys,
  budget IDs, imported databases, or personal financial data.
- Keep dependencies minimal. Prefer Apple frameworks before adding packages.

## Commit And TestFlight Notes

Commit messages read like a developer wrote them. State what changed and why,
as facts about the code and the product.

- Never narrate the conversation or who decided. No "the user chose", "the user
  asked", "per the user", "User decision <date>", "as requested", "we agreed",
  "I", or "the agent".
- A kept difference or deliberate trade-off states the reason itself.
  Wrong: `Actual imports 1.00 there and Actualist 0.00; the user chose to keep
  Actualist's behavior (2026-11-10).`
  Right: `Actual imports 1.00 there and Actualist 0.00. Keep 0.00: only a
  hand-edited mapping can reach this field.`
- No session dates, plan or tracker names, private references, or verification
  diaries ("ran the suite twice, 18 passed") in the message.
- Write for a developer outside the project. Every sentence must make sense to
  someone who knows Swift and Actual but has never read this repository's
  internal records. Describe the behavior itself. Never let an internal ID
  stand in for it: no divergence IDs (`OP-124`), Decision Register entries
  (`D9`), phase or finding numbers, or oracle case names. Type and member
  names from the code are fine, because a reader can find them.
  Wrong: `settle OP-124 and OP-126`, `The first-sync date joins OP-60.`
  Right: `A row without an ID keeps a NULL imported ID, where Actual stores
  ''. Blank and absent IDs match the same way, so nothing visible differs.`
  `scripts/lint-commit-messages.sh` catches the common ID shapes. Run it with
  `--message-file <file>` on a draft; `scripts/check.sh` runs it on unpushed
  commits. It cannot judge plain-word jargon, so the rule still applies to
  what it misses.

Trailers are the What to Test changelog. They are not QA scripts. Only the
newest note per `[topic]` reaches a release; earlier ones are dropped.

Brevity comes first. Most testers barely skim, so brief bullets beat detailed
paragraphs, both in trailers and when polishing the generated notes:

- Lead with what the tester notices.
- One change per bullet, in one short sentence where possible. Add a second
  only for something the tester must do or watch out for.
- Drop how it works, what happened before, and minor cases.

Wrong, although it passes the lint:

```text
TestFlight-Note: [rules] Improved automatic category rules to match the web app. Categorizing several transactions at once, reconciling or posting a schedule no longer creates or changes them, but new splits and transfers can. Rules set to run before or after others, or with several actions, are no longer rewritten.
```

Right:

```text
TestFlight-Note: [rules] Improved category rules: categorizing several transactions at once no longer changes them.
```

Decide, in this order:

1. Internal change with no tester-visible behavior change, such as documentation,
   tests, refactoring, TestFlight preparation, or cosmetic-only polish?
   Omit the trailer. Never write a placeholder such as
   `No tester-visible change`.
2. Same product surface as an earlier unreleased commit?
   Rewrite that topic's full note. Do not add a second topic or a delta line.
3. New tester-visible surface?
   Add exactly one `TestFlight-Note: [topic] ...` using a topic from
   `config/testflight/topics.txt`. Add a topic there only when this commit
   introduces a new surface.

A commit has zero or one trailer. Two trailers are allowed only if it ships two
unrelated surfaces. Never use one trailer per incremental slice of the same
feature.

Required format:

```text
TestFlight-Note: [rules] Added a Rules screen under Settings → Budget & Data.
```

Hard rules:

- Topic is required and must be in `config/testflight/topics.txt`.
- Topic names a product surface a tester would tap, never a commit slice.
  Wrong: `[rules-split]`, `[shortcuts-get-accounts]`, `[privacy-row]`.
  Right: `[rules]`, `[shortcuts]`, `[settings]`.
- The text is the complete current summary of the topic's unreleased changes,
  not the delta since the last commit. Later commits with the same topic
  replace earlier ones. Rewrite it shorter rather than appending to it.
- Keep the note at or under 400 characters (`TESTFLIGHT_NOTE_MAX_CHARS` in
  `scripts/lib/testflight-notes.sh`). That is a ceiling, not a target: most
  notes fit in 150. Measure the draft before committing with
  `scripts/lint-testflight-notes.sh --message-file <file>`.
- Start with `Added`, `Fixed`, `Improved`, `Moved`, `Renamed`, `Removed`, or
  `Combined`.
- Describe what changed and where to find it. Do not tell the tester what to
  tap, say, search, try, confirm, or verify.
- Write in the tester's voice, not the developer's. A tester who has never read
  Actual's internals or this repo must understand every sentence. Say what they
  will see or be able to do, and on which screen — never the mechanism that
  produces it.
- Name outcomes, not implementation behaviors. Do not enumerate internal rules,
  guards, or clamp/refuse/fail-close branches; pick the one result a tester
  will notice most, two at most. The full mechanism belongs in the commit body,
  not the trailer.
- No version-parity references (`matches Actual 26.8.1`), math symbols
  (`±7-day`), or engine/schema terms (CRDT, split family, rule projection,
  minor units, available vs To Budget sign conventions). If the tester does
  not type it or tap it, do not name it. Feature names the app itself shows
  (Apply Templates, Bank Sync, Split, Starting Balance) are allowed.
- Keep sentences short and concrete: one user-visible change each, common
  words, no stacked clauses joined by commas and semicolons.
- No implementation jargon, credentials, hostnames, budget IDs, personal data,
  or real financial amounts.
- Omit cosmetic/layout-only and developer-only notes. Material changes to
  navigation, interaction, or accessibility are tester-visible behavior, not
  merely cosmetic polish.

Developer-voice notes are wrong even when every hard rule passes. Describe the
outcome a tester sees, not the machinery.

Wrong:

```text
TestFlight-Note: [budget] Apply Templates reserves Hold for Next Month, tracks from total saved, refuses a stale note-based template directive, and clamps a priority template to leftover To Budget like Actual.
TestFlight-Note: [banksync] Fixed Bank Sync so imported-payee rules run before matching, ±7-day matches work across calendar boundaries, and unknown booking state stays pending.
```

Right:

```text
TestFlight-Note: [budget] Fixed Apply Templates so it no longer assigns money you are holding for next month.
TestFlight-Note: [banksync] Fixed Bank Sync so downloads find transactions you already have, even across months.
```

The generated `what-to-test.txt` is the whole What to Test text: only this
build's changes, from the newest note per topic since the last released tag.
It is up to three headings, `New`, `Fixed` and `Changed` in that order,
each with `- ` bullets; leave a heading out when it has no bullets. It has no
app name, version, build number, intro, previous build, closing text or
support text. Nothing comes before the first heading or after the last bullet.
A sentence beginning with `Added` starts a New bullet. `Fixed` starts a Fixed
bullet. `Improved`, `Moved`, `Renamed`, `Removed` and `Combined` start Changed
bullets. Other sentences stay with the previous bullet. Before showing the
draft for review, split bullets that hold several changes, cut
each to one short line, and put a warning the tester must act on in the bullet
it concerns. Aim for 15 bullets or fewer. Never add detail while polishing.

After writing trailers, run
`scripts/lint-testflight-notes.sh --range <base>..HEAD` against the commits that
added them. Do not generate or prepare the next build's release artifacts merely
to validate a commit or OTA build; that belongs only to an explicitly requested
TestFlight release workflow.

## Mandatory Pre-Implementation Architecture Gate

Passing tests does not establish that a change complies with this file. Before
editing production code, complete this gate and let it determine the
implementation shape:

- Read the complete destination file and the directly related view model,
  repository/store, domain helper, and tests relevant to its ownership. Do not
  patch from a narrow snippet when ownership may sit elsewhere.
- Measure every prospective Swift destination with `wc -l` and inspect its
  current responsibilities. Also inspect `git diff --numstat` during the work so
  incremental growth remains visible.
- Search with `rg` for existing types, helpers, formatters, calculations,
  derived-state projections, and state machines before adding another one. A
  locally convenient duplicate is not an acceptable implementation.
- Run the Reuse Before You Build search for every helper, type, coordinator,
  modifier or formatter you are about to add. Name the Canonical Owner you
  will use, or record why none fits, before writing code.
- State the ownership decision before implementation: view-local presentation,
  feature view model, pure domain/value helper, repository/store, database,
  sync transport, or app-wide coordination. Put the behavior at that seam from
  the start; do not add it to the nearest file and promise a later cleanup.
- For every new or changed SwiftUI `@State` property, task, binding setter,
  button action, or gesture, decide whether it is presentation-only. Loading,
  errors, pagination, debounce/search, submission, deletion, write orchestration,
  payload construction, input interpretation, money math, and derived display
  state belong outside the view.
- Do not add feature workflows or feature-specific state to `AppState`.
  `AppState` may coordinate app-wide session, settings, and routing while a
  focused collaborator owns each independent workflow.
- Name the owner of every new domain member before writing it: its
  `<Concept>SQL` type, `<Domain>Workflows` collaborator and repository
  protocol (Domain Ownership And Central Types). "The central type, for now"
  is never an answer.
- Do not represent a multi-step workflow with a growing collection of loosely
  coupled Boolean flags, optional tasks, and continuations. Use an explicit
  state model or focused coordinator with cancellation, identity/generation,
  and stale-result behavior made deliberate and testable.
- Identify the verification seam before implementation. Any new calculation,
  state transition, cancellation path, compatibility branch, or command value
  must have a focused test plan before production code is written.
- For plan-governed work, enumerate each phase's foreseeable important edge
  cases before implementation: races and cancellation identities, error and
  recovery paths, compatibility branches with named sources, and the
  per-phase verification budget.
- Discovering another case within the approved behavior is normal implementation
  work. A new case that materially expands product behavior, data contracts,
  architecture, or verification cost requires a plan amendment and scope
  approval before implementing the expansion.

Architecture and file-size gates can identify a blocker; they do not independently
authorize expanding the task. Include narrowly necessary structural extraction
when it fits the approved scope. If satisfying a gate requires a materially
broader refactor, explain the smallest compliant approach and obtain approval
rather than silently beginning that refactor.

When review surfaces relevant work that should be deferred, report it and ask
before recording a backlog item or implementing it. Do not silently drop a real
finding, but do not turn every nearby issue into mandatory cleanup for the
current task.

## File Size And Structural Maintainability

- Treat file size as an architectural signal, not a quota. 800 lines is a
  review trigger, not a cut line. At or near it, ask whether the file now holds
  more than one responsibility, and record an explicit keep-or-split decision
  before implementation, with its length, in
  `config/structure/size-reviews.txt`. A cohesive file may stay large. A split must follow a
  real seam, never a line count.
- Do not add a substantive responsibility to a file that is already at or above
  800 lines. Put that responsibility in its own cohesive home from the start. A
  truly local bug fix may proceed only when it adds no responsibility and no net
  growth; explain that exception in the handoff.
- Do not add net-new production code to a file at or above 1,000 lines. Reduce it
  below the threshold through a responsibility-based extraction first, unless
  the user explicitly approves a documented exception. An approved exception
  is listed, with its reason, in `config/structure/large-file-exceptions.txt`;
  `scripts/check.sh` then warns instead of failing. A listed file is frozen,
  not licensed: a change may shrink it but never add net lines to it, and an
  entry is not precedent for another one. Each entry records the file's
  length; `scripts/lint-structure-ownership.sh` fails when the file grows
  past it, and when it shrinks without the number being lowered.
- A split that leaves both halves near the threshold, or that produces
  `X`/`XReads`/`XWrites` siblings sharing the same helpers, was probably cut
  by size. Find the seam instead.
- Never allow a file to cross 1,000 lines during implementation and defer the
  split to later. File-size review is a pre-implementation decision, not a
  cleanup task.
- If these thresholds require a broader extraction than the task authorizes,
  report the blocker and proposed scope. Do not use the threshold as permission
  for an unrequested rewrite.
- Split by responsibility, state ownership, or reusable behavior. Good seams
  include a child workflow state machine, a pure calculation or command builder,
  a reusable view, a repository/transport concern, or a test subsystem.
- Do not split a cohesive type into arbitrary cross-file extensions solely to
  lower line counts. Preserve or improve access control. A split should reduce
  coupling or make ownership clearer; it should not expose previously private
  state, create forwarding boilerplate, or make one workflow harder to follow.
- Where domain code may and may not live is a hard rule of its own: see
  Domain Ownership And Central Types below. Another `+X.swift` file never
  counts as an extraction.
- Prefer composition when a view model or coordinator owns multiple independent
  workflows. Extract a focused collaborator with an explicit input/output
  contract and focused tests, while leaving the parent responsible for
  screen-wide or app-wide coordination.
- Keep primary screens focused on composition and navigation. Move substantial
  supporting screens, row families, sheets, diagnostics, and feature-specific
  infrastructure into clearly named sibling files.
- Let test boundaries mirror production responsibilities. Keep shared fixtures
  in dedicated support and preserve every test during mechanical moves.
  `LocalFirstActualStoreTests` is also a shared fixture namespace; account for
  its extensions and external fixture consumers before moving files.
- This Xcode project uses file system synchronized groups: Swift files under
  `Actualist/` or `ActualistTests/` normally compile automatically without a
  pbxproj edit. Files excluded from target membership, such as `Info.plist`
  and entitlements, are listed in the synchronized group's
  `membershipExceptions`.
- Confirm compilation early after structural moves. An immediately scheduled
  test invocation that builds every affected target satisfies that compile
  check; do not add an identical standalone build. For other targets, inspect
  their actual synchronized groups and membership rather than assuming the
  app/unit-target layout applies.

## Domain Ownership And Central Types

`BudgetDatabase` and `LocalFirstActualStore` once held nearly every domain in
the app: 136 extension files, about 32,000 lines and 1,000 members. Each
`+X.swift` file looked like a module but was not. Its helpers had to be
`internal`, its state lived on the central type, and every domain could call
every other domain's internals. Copies of Canonical Owners and repository
protocols serving several domains hid inside the tangle. A month as an
"opportunistic" follow-up moved nothing, and untangling it took a dedicated
eleven-phase plan. These rules exist so that never happens again. They are
hard rules, not preferences. They apply to every type, not only these two. A
change that breaks one is not finished, whatever its tests say.

What may live on the central types:

- `BudgetDatabase`: the GRDB queue, the clock, merkle state, the session
  write fence and `beforeBudgetDataMutation`, the schema caches, sync, and the
  commit core (`commitLocalPlan`, `commitUserActionPlan`). It stays one actor.
- `LocalFirstActualStore` owns the current session, opening and closing,
  connection switching, sync coordination, the commit tail and the
  declarations of its stable collaborators.
- Nothing else. Never add a domain member to either type: no read, write,
  message builder, validation, cache key, request identity or gate that
  belongs to one feature. This covers every file of the type, including
  `BudgetDatabase.swift`, `LocalFirstActualStore.swift` and the extension
  files still listed in `config/structure/central-type-extensions.txt`. A
  thin actor entry point is allowed only when the domain type cannot reach
  the actor state it needs any other way, and the commit message names that
  state.

Each successful budget open installs one `BudgetSession` in the observable
store. The session pairs the database with its identity, encryption context,
launch sidecar handle and write bookkeeping (`BudgetLaunchState`),
observable `BudgetSyncState` (lane, status and pending-count ordering),
`CacheRefreshState` (pending changes, gate and read publication revision),
`BankSyncRequestState` (per-account download generations and first-sync transfer legs)
and observable `RuleCacheState`, `SavedFilterCacheState`, `PayeeCacheState`,
`AccountCacheState`, `WalletLinkCacheState`, `ScheduleCacheState`,
`TemplateBrowserCacheState`, `ReportCacheState`, `BudgetMonthCacheState`,
`TransactionFeedCacheState` and `HistoryDiagnosticState`.
Rules, saved filters, payees, account displays, account groups, Wallet links,
schedules, the template browser, each report range, the month list, month selection and History diagnostics
order their reads independently. Account and Spending pages use the latest
started ticket per query. Category and uncategorized feeds use the opening's
publication revision.
`CacheCoherenceWorkflows.revisions` counts up across openings.
Reopening the same file creates a new session. Refreshing it in place keeps the
current one. Keep repositories stable across switches. Capture the database
and generation for each operation and recheck ownership after suspension before
publishing results. Keep only value identifiers in long-lived review models.

Where domain code goes:

- **Database side.** A stateless `enum <Concept>SQL` in
  `LocalFirst/Database/`, one type per file, with `private static` helpers.
  The architecture skill describes the idiom: the `isolated BudgetDatabase`
  parameter, entry points the store awaits directly, and the `Database`-only
  and pure shapes. A domain gets a second type only along a responsibility
  seam, never as `X`/`XReads`/`XWrites`.
- **Store side.** A `@MainActor final class <Domain>Workflows` in
  `LocalFirst/`. The store owns it as an `@ObservationIgnored private(set)
  lazy var`, and it keeps an `unowned` back-reference for session checks, the
  commit tail and reloads. Keep the domain's cache values, request ordering
  and gates in the current session. Screens, view models and `AppState`
  take `localFirstStore.<domain>`.
- **Caches and screens follow changes.** Every change reaches the caches and
  the screens only through `CacheCoherenceWorkflows`: `apply` refreshes the
  caches that read a changed table, then publishes the change. A screen that
  copies a cache refetches when that cache's published revision moves
  (`BudgetChangeCursor`), never from a revision or callback placed by hand.
  Each of the 15 `BudgetCache` cases, including Wallet links, has one
  refresh owner and stores its data in observable state created by
  `BudgetSession`. Register a new cache's tables and refresh owner, then
  read and publish through its session state. Closing drops that state
  with the session. Only work that must stop immediately, such as posting
  leases, needs explicit invalidation on close.
- **Repository protocols.** One protocol per domain, in its own
  `Repositories/` file, with exactly one production conformer: that domain's
  `<Domain>Workflows`. `LocalFirstActualStore` conforms to no repository
  protocol. Never add a requirement to an existing protocol because that
  protocol is already injected where you need it. Another domain's behavior
  gets its own protocol, and the caller takes both.
- **No default bodies for requirements.** With a protocol-extension body
  (`throw …Error.unavailable`, `return nil`, `return []`), a missing witness,
  a fake that forgot one, or a witness whose signature drifted silently runs
  the default instead. New protocols and new requirements have none, and
  fakes implement every requirement. A protocol extension holds only
  conveniences that forward every parameter (Reuse Before You Build, rule 6).
  `TransactionRepositoryProtocol` and `ReportsRepositoryProtocol` still have
  such defaults. A change that touches one deletes it and gives every
  conformer a witness.
- **Private by default.** A member is `internal` only when another type calls
  it today. One domain's type never calls a helper that exists for another
  domain. When two domains need the same rows or rule, that code moves to a
  shared owner both call: an input type such as `ReportInputSQL`, or a
  Canonical Owner.

What does not count as a split:

- A `<Type>+<Name>.swift` file that adds members to a type the app owns, for
  any type. That is how both central types grew. Split along a responsibility
  into a new type with its own state and `private` helpers. Extension files
  remain fine for types the app does not own (`String`, `Error`, `Binding`).
  Existing `+X` files on app types, such as `BudgetTemplateEngine+*` and
  `AppState+*`, are not precedent for new ones.
- A collaborator grown into the next central type. A `*Workflows` or `*SQL`
  type follows the 800-line review trigger like any file. It splits along a
  seam into another collaborator, as `TransactionCommandWorkflows` and
  `PendingTransactionWorkflows` did, never into `+X` files.

No "move it later":

- Ownership is decided before code is written (Mandatory Pre-Implementation
  Architecture Gate). If a task cannot put its code in the right owner within
  its scope, for example because a protocol needs splitting or a collaborator
  does not exist yet, stop and ask for that step first. Never land domain code
  on a central type, a shared protocol or a listed oversized file with a
  follow-up that promises to move it.

Enforcement, all through `scripts/check.sh`. Each list in
`config/structure/` only shrinks, and adding a line needs the maintainer's
approval:

- `scripts/lint-central-type-extensions.sh` checks `Actualist/` and fails on any
  `BudgetDatabase+*.swift` or `LocalFirstActualStore+*.swift` not listed in
  `central-type-extensions.txt`, and on a listed file that no longer exists.
- `scripts/lint-structure-ownership.sh` fails on:
  - an unlisted or changed per-file member count on either central type
    (`central-type-members.txt`, per file; the store's `<Domain>Workflows`
    declarations are not counted);
  - a new `+X.swift` file for a type the app declares
    (`type-extension-files.txt`);
  - the store adopting a repository protocol;
  - a new protocol-extension default for a requirement in `Repositories/`
    or a network transport protocol in `LocalFirst/Network/`
    (`repository-requirement-defaults.txt`);
  - a listed size exception longer than its recorded length;
  - a production file at or above 800 lines without a keep or split
    decision at its current length (`size-reviews.txt`).
  It also fails when a count drops and the list was not lowered to match.
  Its Swift scanning is text-level (`scripts/lib/swift_structure.py`), so
  an unusual layout can miscount; it prints the file and number.

The pre-handoff gate still checks by hand what no lint sees: a requirement
for another domain on an existing protocol, an `internal` helper only one
type calls, and one domain calling another's helpers.

## Duplication And Complexity Discipline

- Maintain one authoritative representation of each piece of state. Do not keep
  parallel cached, searched, filtered, and displayed collections with repeated
  fallback expressions; resolve them once into a named display/domain value.
- Extract repeated expressions and byte-identical or near-identical helpers at
  the narrowest shared ownership seam. Before extracting globally, confirm that
  the semantics are genuinely identical.
- Within the approved scope, delete identity wrappers, pure forwarders, unused
  compatibility aliases, dead branches, and tests that exist only to preserve
  retired production behavior. Preserve tests that assert live domain behavior
  by rebuilding their fixtures through current construction paths. Never
  remove a valid regression merely to make verification pass.
- Do not retain speculative compatibility indefinitely. Every schema or wire
  compatibility branch must name an observed source, have a fixture/test, or be
  recorded as an explicit product requirement. Otherwise stop and obtain the
  product decision before adding more branches.
- Prefer a small cohesive value type, enum state machine, or collaborator over
  several variables that must remain synchronized by convention.
- Comments must explain a real invariant, compatibility fact, or non-obvious
  reason. Do not use comments to justify avoidable indirection or duplication.
  Do not present an unconfirmed diagnosis as an established invariant.
- Keep comments minimal. They must not reference anything specific to a
  maintainer's machine, network, or private files. That means no local paths,
  no gitignored files (`.artifacts/`, planning notes, audit evidence), and no
  device or simulator identifiers, hostnames, or IP addresses. Cite only
  tracked files or public upstream sources.
- Cite code by type and member (`PayeeManagementSQL.renamePayeeMutation`), not
  by file path and line, in comments, `known-divergences.json`, skills and
  reference notes. Paths go stale when code moves; dozens of registry and
  checklist citations did. A commit that deletes or renames a file or type
  runs `rg <old name>` across the repository and fixes every tracked mention
  in the same commit. Canonical Owners rows keep their file paths and change
  with them. `scripts/lint-doc-citations.sh` checks eligible Swift basenames,
  including extension shorthand, in tracked Markdown outside fixture directories
  and third-party notices, the divergence registry and available undated
  top-level reference notes. It skips placeholders and globs. Check paths and
  members separately.

## Reuse Before You Build

Most primitives here already have one owner. Copies drift, and drifted
copies become bugs: day IDs in different time zones, privacy masking with
different ranges, guards fixed in one layout and not the other.

1. **Check Canonical Owners first.** If the concern is listed, use that
   owner. If it lacks a case you need, extend it there, with a test. Never
   write a local copy, a private wrapper, a renamed near-variant or a
   "just for this file" helper.
2. **Search before creating anything.** Before adding a function, type,
   extension, formatter, coordinator, view modifier, lint or script, run
   `rg` across `Actualist/`, `ActualistWidget/`, `ActualistWatch/`,
   `ActualistWatchWidgets/` and, for test helpers, `ActualistTests/`. Search for:
   - its likely names, with synonyms: `dayID`/`dateID`/`isoDate`,
     `money`/`amountText`/`formatted`, `isCurrent`/`generation`;
   - its core expression: `TimeZone(secondsFromGMT: 0)`,
     `PrivacyDisplay.money`, `column: "tombstone"`, `X-ACTUAL-TOKEN`.
3. **Record the search.** The handoff names the searches you ran and the
   owner you used. If no owner fits, it says why. "Didn't find one" without
   a search is not acceptable.
4. **Add a shared helper only when no owner exists.** Put it at the
   narrowest shared seam, give it focused tests, and add its Canonical
   Owners row in the same commit.
5. **When two existing copies differ, do not pick one.** Pin both with
   tests and report the difference. Consolidate only behind an explicit
   parameter that keeps each caller's behaviour, unless the user approves
   the change.
6. **No overloads that emulate default arguments.** Use default parameter
   values. A repository protocol has one requirement per operation.
   Protocol-extension conveniences forward every parameter and never drop
   one.

`scripts/lint-owned-patterns.sh` fails on a new copy of a pattern listed in
`config/structure/owned-patterns.toml` (copied error fallbacks, column
aliases, transport caches, launch arguments, staleness counters and more).
The copies that existed when a rule was added are in
`owned-pattern-baseline.txt`, which only shrinks. A new owner whose copies
can be found with a regex adds its rule in the commit that creates it.

### Canonical Owners

| Concern | Use | Never |
| --- | --- | --- |
| Calendar day IDs (`yyyy-MM-dd`) ↔ `Date` | `ActualDateOnly` (`Shared/ActualDateOnly.swift`): `dayID(from:timeZone:)` and strict `date(from:timeZone:)`, with an explicit time zone. `today(now:timeZone:)` is the local day, as Actual's `currentDay()`; Bank Sync (`BankSyncAmounts.todayDayID` is its compact form), rule `today` formulas and the payee windows use it. `shiftedDayID(_:byDays:)` is pure day arithmetic (Actual's `addDays`/`subDays`), never `Calendar.date(byAdding:)` on a zoned `Date`. `noonDate(fromDayID:timeZone:)` is a real day at noon in a zone, nil otherwise; schedule posting dates a posted transaction with it. `lenientDate(fromDayID:calendar:hour:ignoringNonNumericParts:)` rolls "2026-02-31" forward and is used by Reports, the schedule editor, the transaction filter, OFX import and SimpleFIN conversion. The editor and filter pass `hour: 12` and ignore nonnumeric parts. Reports defaults to GMT midnight. Keep strict day validation where required. | A local `dayID`/`date(from:)`, a `yyyy-MM-dd` `DateFormatter`, a raw `TimeZone(secondsFromGMT: 0)`. Outside `ALLOWED`, `scripts/lint-date-ownership.sh` checks app and widget Swift for the literal GMT constructor, the `dateFormat = "yyyy-MM` prefix and `func dayID(`, `func monthID(` and `func shiftedMonth(`. Check other conversions, including `date(from:)`, in review. |
| Schedule recurrence dates; any fixed GMT Gregorian calendar | `Calendar.actualScheduleGregorian` (`Shared/ActualScheduleRecurrence*.swift`); `ActualDateOnly.utc` for the zone | A new Gregorian or UTC calendar |
| Month IDs (`yyyy-MM`) and month arithmetic | `YearMonth` (`Repositories/TransactionModels.swift`, `Shared/YearMonthParsing.swift`): `id(packed:)` for a packed `YYYYMM`, `shiftedID(_:by:)` for the unvalidated text roll Reports and Budget swiping keep, and for packed months the unvalidated `packedUnchecked(_:)`, `shiftedUnchecked(packed:by:)`, `nextUnchecked(packed:)`. The range-checked, throwing shift is `BudgetTemplateCalendar.shiftedMonth(_:by:)` | A local `monthID`, `String(format: "%04d-%02d")`, a database-actor month helper |
| Packed dates (`YYYYMMDD` as `Int`) and their text | `PackedDate` (`Shared/PackedDate.swift`): `packed(fromISO:)` (0 on failure), `iso(_:)`, `iso(year:month:day:)`, `compact(_:)`, `paddedISO(_:)`, `monthID(ofDate:)`, `validatedISO(_:)` (real calendar days only) and the other named variants. Pick the one that matches the caller's failure value | A local `%08d`/`%04d-%02d-%02d` formatter, `replacingOccurrences(of: "-", with: "")`, a helper on `BudgetDatabase` reached from another extension |
| CSV/import date formats | `Shared/ImportDateParsing.swift` (Actual parity) | Reusing it for non-import dates |
| Money display | `BudgetCurrency.formatted` / `signedFormatted`, `Money`; Budget headlines use `BudgetCurrency.headlineFormatted` for the synced number format | `NumberFormatter`, a local `money(_:)` |
| Currency decimal places and the storage scale | `BudgetCurrency.catalog(code:)` (`Shared/BudgetCurrency.swift`): `zeroDecimalCodes` is Actual's zero-decimal list (IRR, JPY, KRW) and every other code has two; that count is `displayDecimalPlaces`, the currency's default precision. `displayedFractionDigits` respects Hide decimal places. `showingStoredFraction(of:)` can reveal a stored fraction when permitted. Every stored amount has two implied decimals whatever the currency (Actual 26.12: ¥1,500 is 150000), `BudgetCurrency.storageScale`, which `minorUnits(fromDisplay:)`, `storedAmount(fromDisplay:)` and `displayAmount(fromMinorUnits:)` use. `minorUnitsPerTypedDigit` is what one typed digit-unit stores (whole yen is 100) and `snappedToTypedUnit(_:)` rounds a slider's amount to it. `MoneyInputOracleReplayTests.currencyDecimalPlacesMatchActualList` compares it with Actual's `currencies.ts` table from the money-input fixture | A local `code == "JPY"` check or decimal-places switch |
| Money text input | `BudgetMoneyInputFormat.minorUnits(_:currency:)` (`Shared/BudgetMoneyInputFormat.swift`) reads a typed amount as Actual's `fromEdit` does: arithmetic (`+ - * / ^`, parentheses), then the last `.` or `,` as the decimal point by the budget's number format, then `Math.round` with Double math; it returns `Result<Int, MoneyInputError>` with failures (`.empty`, `.invalid`, `.outOfRange` for nonfinite results or magnitudes above `Money.maximumUserAmountMinorUnits`). The number format is `ActualNumberFormat`, read from the synced `numberFormat` preference into `BudgetCurrency`, never the device locale; `ActualAmountText` holds the ports. `autoDecimalsText` is Hold's digit shifting, `digitFieldText(minorUnits:currency:)` and `digitFieldMinorUnits(_:currency:)` are the number pads that shift digits (transaction editor, split lines, Move Money; typed digits are the currency's smallest displayed unit), and `editText(minorUnits:currency:)` writes an amount back. Hold, the schedule editor, the template editor, reconciliation and the rule value editor (`RuleEditorDraftState.amountFieldValue`) use it, normally with the decimal pad. For signed `amount` actions `set` and `set-split-amount`, `RuleValueEditor.amountInput` uses `.numbersAndPunctuation`. The reader accepts pasted arithmetic such as `10+5`. `MoneyInputOracleReplayTests` replays Actual's fixture. `MoneyTextInputSurfacesTests` covers Hold, schedules, templates and reconciliation. Template notes keep their pegjs grammar. `BudgetCurrency.minorUnits(fromDisplay:)` converts a value already in display units | A new parser that formats then re-reads text, a `ParseableFormatStyle` for a new editable field, a hand-written separator normaliser or regex |
| Sample Values / privacy masking | `PrivacyDisplay.text(_:enabled:seed:currency:maximumDollars:nilText:)` (`Shared/PrivacyDisplay.swift`); `name(_:enabled:kind:id:)` for names. `PrivacyDisplay.BudgetNames` resolves collisions using the full list for budget pickers and the selected-budget name in Settings. | An inline `privacy ? PrivacyDisplay.money(...) : ...`, a local money helper or per-picker sample names |
| Sample Values notice (the mode is on) | `SampleValuesNotice` (`Shared/SampleValuesNotice.swift`): `.sampleValuesSubtitle()` on a main screen's navigation title, `SampleValuesTitleCaption` under a custom principal title (Budget), `SampleValuesPickerFooter` in a budget picker | A per-screen "Sample Values on" label or footer string |
| User-facing error text | `Error.userFacingMessage` (`Shared/Error+UserFacingMessage.swift`) | Showing `localizedDescription` directly |
| Write-error text | `Error.sanitizedMessage(fallback:)` (`Shared/Error+UserFacingMessage.swift`): `invalidLocalWrite`, `schemaUnavailable` and `referencedRowUnavailable` give the caller's `fallback`, a sentence naming what was not saved on that screen. Other local-first errors give their description or the fallback. Other errors give `userFacingMessage` or the fallback, including cancellation if passed in. Every write path must use `sanitizedMessage(fallback:)` after handling cancellation. Restore the prior state without a message for a cancelled write. A durable commit survives cancellation of its refresh. A read shows `userFacingMessage`, which is nil only for cancellation | A local `switch` over `LocalFirstError` cases, showing a refusal's detail string, `userFacingMessage ?? error.localizedDescription` (`scripts/lint-owned-patterns.sh`) |
| Review/submit state for a selection command | `ReviewCommandCoordinator<Command>` (`Features/Transactions/ReviewCommandCoordinator.swift`); a command supplies a `ReviewCommand` (`accept` echo rule and submission gate). `TransactionMergeCoordinator` and `TransactionDuplicateCoordinator` are typealiases of it | A third idle/preparing/reviewing/submitting/failed enum with its own generation counter |
| Session still owns a database (budget switch, close, reopen) | `LocalFirstActualStore.ownsSyncSession(database:budgetID:generation:)` (Bool; the generation is optional) and `requireSyncSession(database:budgetID:generation:)` (also checks cancellation, throws `CancellationError`) (`LocalFirst/LocalFirstActualStore+Sync.swift`). A check that also compares another identity (a feed ticket, a bank-sync generation) adds it beside the call | A hand-written `store.database === database && store.openedBudgetID == budgetID` |
| The server refuses to sync this copy of a budget | `BudgetSyncBlock` (`LocalFirst/BudgetSyncBlock.swift`), built from a sync error: `.reset` (`file-has-reset`, `file-has-new-key`, `budgetEncryptionChanged`) and `.needsUpload` (`file-needs-upload`). `LocalFirstSyncStatus.syncBlock` holds the open budget's block until a sync succeeds. A blocked budget opens, stays usable and shows `.syncBlocked` | A second check for `file-has-reset` or `budgetEncryptionChanged`, showing a refused sync as offline |
| A budget of the server's list on this device | `AppSessionRecovery.localBudget(for:store:)` gives the entry the group ID of its local copy. Match an entry to the selection or to a local copy by file ID (`localFirstFileID`): a sync reset changes the group ID, and so `syncID` | Comparing a listed budget's `syncID` with the selected or open budget ID |
| Writing the selected budget | `AppSettings.selectBudget(_:replacing:)` (`Persistence/AppSettingsStore.swift`) sets all four selection fields or clears them for nil. When the downloaded group differs from the requested one, pass the requested budget as `replacing:`. Without `replacing:`, the previous selection supplies the old identity. For a changed ID of the same file, existing source settings move to the new ID and take precedence on collision. A new map keyed by budget ID joins `movePerBudgetEntries` | Assigning `settings.selectedBudgetID` or its siblings directly |
| Downloading the open budget again | `SyncResetCoordinator.download(budgetID:encryptionPassword:appState:)` (`App/SyncResetCoordinator.swift`), for the Sync Was Reset alert and Settings → Reimport Budget: its password prompt, failure text and Cancel, shown by `SyncResetHost`. It runs `AppState.reimportLocalFirstBudget(encryptionPassword:)`: one session transition that keeps the shell, then selects the budget under the ID the store opened. On failure or cancellation the store tries to preserve or reopen the previous copy. A failed rollback retains the backup for recovery. `AppSessionRecovery.statusAfterUnfinishedReimport` resolves the status, including blocked or offline. Cancel (`BudgetSessionTransitionCoordinator.cancel(_:of:)` with `.reimport`) keeps the transition until recovery finishes. | Calling `reimportBudget` on the store, or `reimportLocalFirstBudget` from a screen; `BudgetSessionTransitionCoordinator.cancel()` for a user's Cancel |
| Switching budgets from a screen: the menu's rows, the password prompt, the download cover and the failure | `BudgetSwitcherModel` (`Features/Budget/BudgetSwitcherModel.swift`), shared by the Budget screen's Switch Budget menu (`BudgetSwitcherMenu`, both layouts) and Settings → Change Budget. Each host shows only its own prompt; `SyncResetHost` shows the menu's prompt, cover and failure on the root shell. Known variant that stays: the onboarding picker (`BudgetPickerViewModel`), which has no open budget to keep | A second password-prompt state for a budget open, `selectBudgetForCurrentBackend` called from a screen |
| Idle watchdog around a budget open | `BudgetOpenWatchdog.run(idleTimeout:cancel:open:)` (`Shared/BudgetOpenWatchdog.swift`) over `BudgetOpenProgress`: cancels the open when a whole window passes without progress, and tells a stall from a cancellation. Onboarding cancels with `BudgetSessionTransitionCoordinator.cancel()`, a switch with `cancel(.select, of:)`. `scripts/lint-owned-patterns.sh` checks `BudgetOpenProgress()` and `.markStalled()` outside their owners (`budget-open-watchdog`). | A second sleep-and-compare timer around an open |
| Whether a sheet, popover, dialog or cover is on screen | `PresentedScreens.current()` (`App/PresentedScreens.swift`): UIKit's chain of presented view controllers, with `depth` 0 for the root shell and 1 under the Settings cover. `ReviewPromptHost` and `SyncResetHost` use it. `current(in:)` reads one window, whatever its activation state, for a caller that checks that itself | Trusting SwiftUI to show a presentation later, a second walk of `presentedViewController` |
| Full Page screenshot of a register | `RegisterScreenshotCoordinator` (`Features/Transactions/RegisterScreenshotCoordinator.swift`), one per window on `ActualistSceneDelegate`, answers iOS's screenshot request. A feed offers itself with `registerScreenshotSource`, and `RegisterScreenshotPage` draws the feed's own `displayState` rows into one PDF page, checking after every turn that the register is still the one to hand over. Only Spending and account registers are offered | A second screenshot service delegate, drawing the live `List` (its rows report what was seen and its footer loads older transactions), a row view of its own |
| Staleness counter for one in-flight operation | `OperationGeneration` (`Shared/OperationGeneration.swift`): `begin()` and `isCurrent(_:requiringNotCancelled:)`. The caller states whether `Task.isCancelled` also counts. Coordinators that compare several identities keep their own checks | A new `generation &+= 1` / `generation == request` pair |
| In-flight task and its staleness counter (one coordinator operation) | `OperationSlot` (`Shared/OperationSlot.swift`): an `OperationGeneration` plus the running `Task`; `begin()` cancels the previous task, `isCurrent(_:)` also treats a cancelled task as stale, `finish(_:)` drops the task of the current request, `cancel()` hands back the cancelled task. The schedule posting, schedule management and schedule conversion coordinators use it; a coordinator keeps its own state, messages and cancel gate | A hand-written `operationTask` beside an `OperationGeneration` |
| Fallback name for an account with no stored name | `AccountNameFallback.unknown` (`Shared/AccountNameFallback.swift`): "Unknown Account", used by the account feed, the report drilldown, the report filter options and the schedule conversion review | A literal "Unknown Account" |
| Payee picker rows | `PayeePickerItem` (`Features/Transactions/PayeePickerView.swift`). The transaction editor, the schedule editor and the rule value editor each map their own payee type to it, with different titles and aliases, so there is no shared payee-to-item initializer | A fourth picker item type |
| Case- and diacritic-insensitive text search | `String.matchesSearch(_:)` (`Shared/String+SearchMatching.swift`), used by the Payees and Schedules lists. Known variants that stay: `localizedCaseInsensitiveContains` in `PayeePickerItem.matches` and the category outline's name comparison | A local `folding(options: [.caseInsensitive, .diacriticInsensitive]...)` pair |
| Actual's name normalisation (getNormalisedString) | `String.actualNormalised` (`Shared/String+ActualNormalisation.swift`), and `actualLowercased` for JavaScript's `toLowerCase` alone: lowercase, ł ø ß œ folded, NFD, diacritics removed, never trimmed. The Payees create check uses it. Known variant that stays: the transaction editor's typed-payee lookup (`resolveOrCreatePayeeMessages`, `settlePayeeCreation`) compares with `caseInsensitiveCompare` | A local lowercased/folding comparison for an Actual name match |
| Actual's `contains` and `matches` on a note, or on an account, payee, category or category group name, in a transaction filter | `ActualNameMatcher` (`Shared/ActualNameMatcher.swift`): normalised text with `%` and `?` wildcards, or a case-sensitive pattern run by JavaScript's own regular expressions (`ActualRegularExpression`). `ActualTagMatcher` is its tag test. `TransactionConditionSQL` tests the live names with it and matches rows by id. Known variant that stays: `RuleConditionEvaluator` compares lowercased names, as Actual's in-memory rules do, and has its own tag test, which ignores case | A `LIKE` on a joined name for a filter condition, a second normalise-and-search helper, `NSRegularExpression` for a filter's pattern |
| Filter text that Actual reads as a field (`$notes`) or a parameter (`:name`) | `ActualTextOperand` (`Shared/ActualTextOperand.swift`) parses it against the fixed list `ActualTextField.byPath`, and `ActualTextFieldSQL` has the expression of each entry. Text that names nothing throws `ActualTextOperandError`, and a saved filter with it is `.failing` | Filter text in SQL, a column or a path; an empty list where Actual's query fails |
| Account is open and live before a write | `AccountSQL.isOpenAccount(_:columns:db:)` (`LocalFirst/Database/AccountSQL.swift`): a missing `closed` or `tombstone` column counts as open; a caller that requires those columns checks them first and throws its own refusal | A local `SELECT closed, tombstone FROM accounts` check |
| Entity name before a write | `EntityName.validatedName(_:label:)` (`LocalFirst/Database/EntityName.swift`): trimmed and non-empty, else `invalidLocalWrite("<label> name cannot be empty")`. Category, category group, payee and account group writes use it. `BudgetCategoryOrganizationWorkflow` keeps its own check, which shows an editor message instead of throwing | A local trim-and-empty check in a write path |
| A count with its noun ("1 transaction", "3 matches") | `CountedNoun.text(_:_:plural:)` and `CountedNoun.noun(for:_:plural:)` (`Shared/CountedNoun.swift`): singular only for exactly 1, plural defaults to the singular plus "s", and the count prints unformatted. A count that needs locale grouping is formatted by its caller and uses `noun(for:_:plural:)`. Known variants that stay: sentences whose verb agrees with the count ("1 change has" / "N changes have", "is" / "s are connected"), "Every day" versus "Every N days", and the Wallet import sentences | `count == 1 ? "x" : "xs"`, a `"\(count) x\(count == 1 ? "" : "s")"` suffix |
| Weekday names | `ActualScheduleWeekday.fullName` (`Features/Schedules/SchedulePresentation.swift`); a site abbreviates or words it itself | A second weekday switch |
| Editing a recurrence and its stored value | `ScheduleRecurrenceControls` over `ScheduleEditorDraft` (`Features/Schedules/`), used by the schedule editor and a rule's recurring date condition. `ScheduleRuleProjection.recurrence(from:)` reads the stored value and `ScheduleRuleMutation.recurrenceConfig` writes it | A second set of repeat controls, recurrence decoder or encoder |
| A History undo that would change a transaction reconciled after the action | `ReconciliationActionLogSQL.changesRowReconciledSince` (`LocalFirst/Database/ReconciliationActionLogSQL.swift`), run by `ActionLogSQL.evaluateActionUndo` for the review and the commit. It checks the rows the undo's messages change against the record's `TransactionLockBaseline` (the rows locked at commit, each with its account and that account's reconciliation date). For a record without one it reads the stored changes that had arrived by then. | A lock check in one action's undo rule, a lock flag on an undo snapshot |
| Store write tail | `finish*` helpers (`LocalFirst/LocalFirstActualStore+CommitTail.swift`) | A hand-written commit, reload and flush sequence |
| Opening and read ownership | `BudgetSession.require(_:for:)` captures the opening for a budget. `BudgetActionOpening` checks the issuing generation before a category deletion or pending month recovery. `CacheReadOrder` uses `OperationGeneration` for tickets and supersedes earlier tickets on successful publication or explicit invalidation. Starting another read alone does not supersede a success. | Using the newest attempt to suppress an earlier success |
| Schedules and automatic posting | `BudgetSession.schedules` (`ScheduleCacheState` in `LocalFirst/ScheduleWorkflows.swift`). `ScheduleWorkflows` keeps the latest started read per opening. Invalidation supersedes reads but preserves refusals and the skipped-rule notice. | A posting lease shared across openings |
| Templates browser | `BudgetSession.templateBrowser` (`TemplateBrowserCacheState` in `LocalFirst/TemplateWorkflows.swift`). `TemplateWorkflows` overlays the selected month and checks both read order and publication revision. | Republishing a read superseded by a write |
| Launch snapshot | `BudgetSession.launch` (`BudgetLaunchState` in `LocalFirst/BudgetLaunchWorkflows.swift`). Sidecar writes and repairs use the opening’s database fence and the manager’s shared lock. | Reusing a written revision across openings |
| Budget months and currency | `BudgetSession.budgetMonth` (`BudgetMonthCacheState` in `LocalFirst/BudgetWorkflows.swift`). List and selection reads have independent orders. `BudgetWorkflows.reloadAfterSave` reads the requested month in the issuing opening after the attached tail without changing the displayed selection. Currency comes from the loaded month. | A separate currency cache or a refresh that changes selection |
| Reports dashboard | `BudgetSession.reports` (`ReportCacheState` in `LocalFirst/ReportWorkflows.swift`). `ReportWorkflows` orders dashboard reads independently by `ReportDateRange` and remembered filters, and clears them together. Shortcuts pass no filters. | A shared watermark across ranges, a second explorer cache, a filtered dashboard for another surface |
| Accounts and groups | `BudgetSession.accounts` (`AccountCacheState` in `LocalFirst/AccountWorkflows.swift`). `AccountWorkflows` orders displays and groups independently. `cachedAccountDisplays` preserves unread versus loaded-empty for diagnostics and background sync. | A shared watermark or another copy of either list |
| Wallet links and currency | `BudgetSession.walletLinks` (`WalletLinkCacheState` in `LocalFirst/WalletImportWorkflows.swift`). `WalletImportWorkflows` orders warmup and refresh reads for the current server, file, budget and device. | Storing links on account displays or refreshing them from a view |
| Wallet link status and health | `WalletLink.health(destination:currency:isAvailable:)` (`Repositories/WalletImportRepository.swift`) supplies Bank Sync and Accounts. A remote feed takes precedence on Accounts. | Inferring Wallet health from the last sync date or setting `bankSyncLinked` for Wallet |
| Payee management snapshot | `BudgetSession.payees` (`PayeeCacheState` in `LocalFirst/PayeeWorkflows.swift`). `PayeeWorkflows` orders warmup, standalone and post-write reads together. | A separate warmup publisher or a store copy |
| History diagnostics and read ordering | `BudgetSession.history` (`HistoryDiagnosticState` in `LocalFirst/HistoryWorkflows.swift`). The stable `HistoryWorkflows` publishes the newest successful count and timestamp across launch warmup and refresh. | A separate warmup publisher or a store copy |
| Saved filters and read ordering | `BudgetSession.savedFilters` (`SavedFilterCacheState` in `LocalFirst/SavedFilterWorkflows.swift`). The stable `SavedFilterWorkflows` publishes the newest successful result, including unavailable. | Treating an unread or unavailable list as a supported empty one |
| Rules cache and read ordering | `BudgetSession.rules` (`RuleCacheState` in `LocalFirst/RuleWorkflows.swift`). The stable `RuleWorkflows` repository publishes the newest successful read for that opening. | A budget-keyed copy or a newer failed read suppressing an earlier success |
| Which caches a change refreshes | `CacheCoherenceWorkflows.apply` (`LocalFirst/CacheCoherenceWorkflows.swift`), reached through the `finish*` tails, every sync apply, History undo and the calendar day change. `BudgetCache` lists each session cache with the tables its reads use, in refresh order; a cache's owner conforms to `BudgetCacheOwner`. A table no cache reads is in `BudgetCache.tablesNoCacheReads`. `CacheCoherenceRegistryTests` checks that every synced table is classified | A reload scope that picks caches by hand, a cache refreshed outside `apply` after a change |
| Screen refresh after a change | A screen copying store data refetches when `appState.dataRevision(of:)` moves for the `BudgetCache` cases it copies (`CacheCoherenceWorkflows.revisions`, `BudgetChangeRevisions`), through a `BudgetChangeCursor` in its view model: a read covers every change published before it started, and a write that returned the fresh value covers its own change. A model held outside its view compares the revision when it reappears. Changes to another budget never reach it | A hand-placed revision or bump after a write, an `onChange` that reloads on every change whatever it touched, a dismiss or tab-switch reload standing in for the signal |
| Existing payee by name before synced-account import rules | `ImportReconcileSteps.payeeIDsByName`: first non-transfer payee with an ID wins for each lowercased name, for Wallet and Bank Sync | A second lowercased name map for these imports |
| Repository writes | One protocol requirement per write, carrying every parameter including `actionSource`. Shorter call shapes are protocol-extension conveniences that forward every parameter (`Repositories/TransactionRepository.swift`, `BudgetRepository.swift`). The domain's `<Domain>Workflows` implementation supplies default arguments where applicable. For example, the shorter transaction creation and budget assignment calls supply `actionSource: .ui`. | An overload that emulates a default argument, or a convenience that drops a parameter |
| Transaction feeds | `store.transactions` (`TransactionWorkflows`) adapts repository requests to typed keys and owns the account and Spending registry entry. `transactionPage` reads uncached search results. | A separate account or Spending repository or a second search cache |
| Transaction feed cache | `BudgetSession.transactionFeeds` (`TransactionFeedCacheState` in `LocalFirst/TransactionFeedCacheWorkflows.swift`). `TransactionFeedCacheWorkflows` owns pages, tickets, category snapshots and global uncategorized rows with monthly pickers. `BudgetWorkflows` requests both month-related feeds before the selected month. | A store dictionary, a ticket shared across openings or a separate table read per cached month |
| Shortcuts and watch command context | `ShortcutsBudgetSession` shares one write queue. `PreparedBudget` binds reads, currency and `BudgetCommandAccess` to one opening. | A separate queue or preparing again to build a reply |
| Logging under the command write lock | `ShortcutTransactionCommand.log(_:holdingWriteIn:actionSource:)` accepts a stable transaction ID | A second draft and create path |
| Compact money text | `BudgetCurrency.compactFormatted` | Abbreviating already formatted currency |
| Expense membership | `BudgetFinancialCalculation.expenseGroups` and `includedCategories` apply the budget type's visibility rules | Filtering hidden categories for every budget type |
| Category activity by period | `BudgetCategoryValueSQL.categorySpendingByPeriod` groups the same activity by month or day | A second transaction filter for a daily chart |
| Daily expense series | `DailySpendingSQL` fills calendar days for this month and last | Summing the transaction feed |
| Watch entry choices | `WatchEntrySQL` ranks payees and reads category suggestions and visible income categories | Guessing from recent display rows |
| Watch database projection | `WatchSourceSQL` assembles spending, account order and entry choices | Running independent view queries |
| Watch source reads | `store.watchSource` (`WatchSourceWorkflows`) checks the opening after a read | Retaining a database across a switch |
| Watch display state | `WatchStateBuilder` uses the privacy-filtered widget snapshot and watch source | Sending unmasked names or ratios |
| Phone and watch messages | `WatchMessage` (`Actualist/Watch/WatchMessage.swift`) encodes every WatchConnectivity payload | A second dictionary format |
| Order of the states sent to the watch, and an erase it still has to hear about | `WatchStateLedger` (`Actualist/Watch/WatchStateLedger.swift`): a count in a file that backups leave out, compared by `WatchStateOrder.isLater(than:)` | Comparing dates from two clocks |
| Entries waiting on the watch | `WatchClient` (`Actualist/Watch/WatchClient.swift`) over `WatchOutbox` saves before sending or publishing. An entry leaves only when saved on the phone or deleted by the person | Sending a request from a view, dropping an entry on an error |
| Watch tone colors and month pace | `WatchPresentation.swift` (`Actualist/Watch/`), for the app and its complications | A second tone switch or elapsed-month fraction in a watch target |
| Today, Yesterday or a short date | `RelativeDayText.text(dayID:now:calendar:)` (`Shared/RelativeDayText.swift`), in the widget and watch targets | A local relative date for a day ID |
| Phone connectivity | `PhoneWatchSession` adapts WCSession to `PhoneWatchLink` | Crossing actors with message dictionaries |
| Phone watch publication | `WatchSyncCoordinator` owns refresh, invalidation and complication delivery | Publishing from individual screens |
| Watch transaction delivery | `WatchTransactionReceiver` checks the request ID under the shared write lock | Retrying a write with a fresh ID |
| Background refresh deadline and delivery | `BackgroundTransactionRun` (`App/BackgroundTransactionRun.swift`) coordinates the pull, bank apply and notification for one wake. | A separate time budget for each stage |
| Bank Sync request ownership | `BudgetSession.bankSync` holds download UUIDs for this opening. `BankSyncRequestState.firstSyncLegIDsByAccount` tracks transfer legs created for a first sync in this run. Given that set, `BankSyncRunSQL.commitBankSyncMessages` refuses other live rows in that account dated through today, and a Starting Balance on any date. `BudgetSession.walletLinks` holds active Wallet imports. | Keeping in-flight requests in the connection's `BankSyncSessionCache` |
| Background SimpleFIN download pacing | `SimpleFINRequestLimits` (`Shared/SimpleFINRequestLimits.swift`): the interval (4 hours, or a longer synced `bank-sync-interval`) and whether a background download is due, from the accounts' `last_sync` and this device's last background request (`BankSyncRunSQL.simpleFINBackgroundAttempt`). Sync All is never paced | A second interval, a due check beside a download, a throttle on a collaborator |
| Synced preferences | `SyncedPreferences` (`LocalFirst/Database/SyncedPreferences.swift`), one `SyncedPreferenceKey` per row. `firstDayOfWeekIdx` is read through it and parsed by `ReportCalendar.firstWeekdayIndex(preference:)` (Sunday unless 0...6); only the Reports transaction calendar applies it today | Raw `preferences` rows, `Calendar.current.firstWeekday` for an Actual report |
| Live (non-deleted) rows | `predicateForLiveRows` (`BudgetDatabase+Schema.swift`) | A hand-written `tombstone = 0` predicate |
| Transaction row reading | `TransactionRowReader` (`LocalFirst/Database/TransactionRowReader.swift`): the raw `transactions` row by id, `parentID(in:columns:)`, `effectiveIsChild`. The split record, batch snapshot and undo snapshot loaders keep their own projections, which differ on purpose | A fourth `SELECT * FROM transactions WHERE id = ?` loader, a copy of `effectiveIsChild` |
| Row value coercion | `SQLiteValueCoercion` (`LocalFirst/Database/SQLiteValueCoercion.swift`): `lenientBool`/`lenientString`/`lenientDouble` (zero for a non-number) or `lenientOptionalDouble` (nil) and `exactInt`/`exactInt64` for untyped values; `int`, `flag`, `number`, `numberOrText`, `nonEmptyString` and `text` (keeps `''`, reads a number as its text) for decoded cells. The variants differ on trimming, REAL handling and nil versus false. Pick the one the reader always used. The decoded-cell readers check the stored class. `int` accepts integer text and uses GRDB conversion for REAL. `flag` also recognizes true/yes and false/no. `number` accepts integers and REAL, while `numberOrText` also parses numeric text. `text` tries GRDB string conversion for blobs. `nonEmptyString` rejects empty strings. Never write `row[column] as Int?` for a cell that can hold another class | A local `flexibleBool`, `intValue`/`stringValue`, or `value as? Int64` ladder |
| Column aliases | `TransactionRowColumns` (`LocalFirst/Database/TransactionRowColumns.swift`): `resolve(in:db:)` for the budget's `transactions` columns, `rowMessages(…)` for one row's messages, `account(in:)`, `payee(in:)`, `importedID(in:)`, `importedPayee(in:)`, `transferID(in:)`, `isParent(in:)`, `isChild(in:)` and the matching `…Aliases` lists; `CategoryColumns.group(in:)`; `AccountColumns.transferPayee(in:)`; `PayeeMappingColumns.target(in:)` | A local `["acct", "account"]`-style list or `contains("acct") \|\| contains("account")` |
| A payee's display name | `PayeeDisplayName.resolve(storedName:isTransfer:liveAccountName:)` (`LocalFirst/Database/PayeeDisplayName.swift`) is Actual's `getPayees` name: a transfer reads its account's name and is not listed once that account is deleted; any other payee reads its stored name. `PayeeSQL.listedPayeeNames` is the `id → name` map of listed payees, and the structured query's SQL join applies the same rule. A screen keeps its own text for an unlisted or nameless payee; row text is `TransactionRowSemantics`. Rules evaluate the stored `payees.name` instead, whatever a draft shows (`RulePreviewSQL`) | A local `name.isEmpty ? accountName : name`, showing a raw `payees.name` |
| `id → name` for accounts, payees, categories or groups | `EntityNameMapSQL.names(table:liveOnly:in:db:)` (`LocalFirst/Database/EntityNameMapSQL.swift`). Known variant that stays: `TemplateCategorySQL.templateCategoryNames` (trimmed, falls back to the id) | A local `SELECT id, name FROM …` dictionary loader |
| The categories and groups a filter can name | `CategoryGroupSQL` (`LocalFirst/Database/CategoryGroupSQL.swift`): every live group by its own ID, hidden and income ones included, and the live categories in them. The rule editor reads the groups there too. More Filters takes both from `categoryLifecycle.categoryChoices` | `TransactionEditorOptions.categoryGroups` or the budget month, which leave out hidden ones and add `to-budget` |
| Category mapping as a dictionary | `CategorySQL.mergedCategoryTargets(in:db:)` (`LocalFirst/Database/CategorySQL.swift`): category id → the category `category_mapping` reads it as. Queries that read transactions join the table (`TransactionReadJoins`) | A local `SELECT … FROM category_mapping` loader |
| Payee mapping reads | `PayeeSQL.usablePayeeMappingColumns(in:db:)` (the id and target columns, or nil), `payeeMappingRows(in:db:)` (every row with both ids, in table order) and `payeeMappingTargets(in:db:)` (merged id → target) (`LocalFirst/Database/PayeeSQL.swift`). Known variants that stay: `TransactionReadJoins` joins without checking for an `id` column. Schedule edit and conversion require the table and throw their own errors. Account lifecycle review uses `PayeeSQL.payeeMappingTargets`, which returns an empty map without usable columns. When the table exists, account creation checks the target alias and `TransactionCreationSQL.resolveOrCreatePayeeMessages` writes only `targetId`. | A local `SELECT … FROM payee_mapping` loader or `targetId`/`target_id` check |
| Table and column existence | `SQLiteSchema.tableExists(_:in:)` / `columns(of:in:)` (`LocalFirst/Database/SQLiteSchema.swift`), uncached and usable before an actor exists. `BudgetDatabase.tableExists` / `columnSet` (`BudgetDatabase+Schema.swift`) are the cached actor wrappers | A raw `sqlite_master` or `PRAGMA table_info` query |
| Stored category goal (`goal`, `long_goal`) | `BudgetCategoryGoalSQL` (`LocalFirst/Database/BudgetCategoryGoalSQL.swift`): `goalCells(month:in:db:)` for the stored cells (`BudgetGoalCells`; the template preview and the template undo), `goals(month:in:db:)` for the goal a budget row is compared with (`BudgetCategoryGoal`; the month read). Apply Templates writes the cells through `TemplateApplySQL` | A local `SELECT goal …` from `zero_budgets` / `reflect_budgets`, a `row["goal"]` read |
| Budget balance tone by stored goal (Actual's `makeBalanceAmountStyle`) | `BudgetGoalFundingStatus.state(displayed:budgeted:goal:currency:)` (`Shared/BudgetGoalFundingStatus.swift`): negative, zero, no goal, funded or underfunded, after Actual's rounding to the displayed precision (÷100 whatever the currency, half away from zero, whole units for zero-decimal currencies or with Hide decimal places). `State.tone` is its one mapping to `AmountTone` (`Shared/AmountTone.swift`, in the app, widget and watch targets; `init(signOf:)` is a bare amount's tone), used by the Budget pill and the widgets | A sign check on a budget amount, a local goal comparison, a second switch over `State`. `scripts/lint-owned-patterns.sh` checks `case .noGoalPositive` outside the owner (`goal-tone-switch`). |
| Name order for a table with `sort_order` | `ActualSortOrder.byName(columns:)` (`LocalFirst/Database/ActualSortOrder.swift`): `sort_order, lower(name)`, or `lower(name)` without the column | A local `"sort_order, lower(name)"` ternary |
| Bytes or a digest as hex | `Sequence<UInt8>.hexString` (`Shared/Sequence+HexString.swift`) | `String(format: "%02x")` per byte |
| A rule's or saved filter's stored conditions and actions text | `RuleStoredJSON.text(_:)` (`LocalFirst/Database/RuleStoredJSON.swift`): sorted keys, unescaped slashes | A local `JSONEncoder` with `.withoutEscapingSlashes` for a rule cell |
| Stored date and amount `isbetween` bounds | `RuleConditionRange` validates both bounds and keeps their stored order. `Bounds.closed` gives the sorted inclusive range for rule evaluation and saved-filter queries | Another `num1`/`num2` reader for rule or saved-filter matching |
| Months and cells written by a rollover toggle | `BudgetCarryoverSQL.carryoverPlan` reads the active mode's horizon and builds all rollover cells and their History descriptor inside the commit | A separate horizon or rollover message loop for single-category or all-expense writes |
| Payee category learning: history, winner, which rules update | `CategoryLearningSQL` (`LocalFirst/Database/CategoryLearningSQL.swift`): `categoryLearningRuleMessages` reads the history of the changed rows' payees, picks the category and returns the rule messages; `categoryLearningWindow` is the history's date range. `ActionLogSQL.finishActionLogCommit` runs it inside the write transaction for the rows a commit names in `learningTransactionIDs`, which are the rows Actual's client would learn from: `categoryAssignedIDs(among:)` over a write's `editedTransactionIDs`, or a single categorized row. Batch edits, reconciliation, schedule posts and imports name none. Rule rows are written through `RuleSQL.ruleMessages` | A second history query, winner count or learned-rule write, learning code in `RuleSQL`, a write path that calls the learner instead of naming its rows |
| The other leg of a new transfer | `TransferSQL.newTransferLegMessages` (`LocalFirst/Database/TransferSQL.swift`): the inserted cells and a sort order, used when a transfer is created and when an edit turns a row into one. This includes transfers on split lines | A second `rowMessages` call for a new counterpart |
| Two existing transactions that can become one transfer (Actual's `validForTransfer`) | `TransferPairing.canLink` (`Shared/TransferPairing.swift`), for the selection menu, the Uncategorized list and the write. `ActualTransaction.transferID` is the stored link; a transfer payee alone is not one. | A local check of accounts and opposite amounts, reading a transfer payee as a link |
| Linking two existing transactions (Make Transfer) | `TransferLinkSQL` (`LocalFirst/Database/TransferLinkSQL.swift`), run by the `.makeTransfer` batch. `TransactionBatchPresentation.makeTransfer` is its one-tap flow and `MakeTransferConfirmationAlert` its reconciled warning: `RootView` presents Spending's (`SpendingVisit.transferWarning`), the Uncategorized sheet its own. `undoMessages` restores only the cells a link changes. The intent carries each row as it was when it was selected (`TransferSelectionRow`); the review and the commit refuse a row that no longer matches. | Setting a transfer payee on one of them, which adds a third row |
| Undoing an edit that turned a plain transaction into a transfer | `TransferConversionActionLogSQL` (`LocalFirst/Database/TransferConversionActionLogSQL.swift`): the recorded facts, the live state, and the writes that restore the edited cells and delete the added row. `EditTransactionInverse.isReversible` says whether History offers it, also for a record an older version left. | Reading `unsafeGraph` as "cannot undo" |
| Destination rules for a new transfer leg | `TransferRulePreviewSQL.preview` (`LocalFirst/Database/TransferRulePreviewSQL.swift`) resolves the counterpart's notes and cleared state and the schedule for both legs. Callers include edit conversion, schedule posting, split lines and import inserts and matches that create transfers. `TransactionCreationSQL.createTransferTransactionMessages` defaults `applyDestinationRules` to false. | Building a second destination draft to run rules |
| The rows of one categorize gesture | `CategorizeSelection` (`LocalFirst/CategorizeSelection.swift`): checks the selected transactions and builds the History entry | Re-checking IDs and dates beside a categorize write |
| CRDT messages | `LocalFirstSyncMessageBuilder` (`LocalFirst/Sync/`) | Building messages outside the builder |
| Which tables a write, an undo or a sync changed | `BudgetDataChange` (`LocalFirst/Database/BudgetDataChange.swift`). The commit core returns it in `LocalCommitResult.change`, a remote apply in `RemoteSyncApplyResult.change`, and every `finish*` tail takes it. `ActualSyncDatasetPolicy.knownTables` is the list of synced tables. A new, nonsuperseded remote message for an unknown dataset counts as the whole budget. `ActualSyncDatasetPolicy.isUnknown` excludes reserved names and `prefs`. | A list of changed tables written by hand at a call site, deriving one from a message count (`appliedMessageCount` also counts messages that wrote no table) |
| Server requests and auth header | `ActualServerRequestBuilder.makeRequest(...)` (`LocalFirst/Network/ActualServerRequestBuilder.swift`): URL joining, custom headers, the single `X-ACTUAL-TOKEN` / `X-ACTUAL-FILE-ID` write and the same-origin check. Each client states its own timeout, content type and extra headers. `scripts/lint-server-token-header.sh` fails on `X-ACTUAL-TOKEN` in Swift files under `Actualist/` outside the builder | A hand-built `URLRequest` for an Actual server, a local `endpointURL`, a second `X-ACTUAL-TOKEN` write |
| Actual server clients (sync, connection, SimpleFIN, Enable Banking, GoCardless) | `ServerTransportCache` (`LocalFirst/Network/ServerTransportCache.swift`), the store's `transports`: one client per endpoint role and URL, built with that endpoint's custom headers; `invalidate()` on a header save, `reset()` and erase. Test factories are store init parameters | A cached client on a collaborator, a second invalidation path, a test hook in `StoreTestSeams` for a transport |
| Server responses and transport errors | `ActualServerResponse` (`LocalFirst/Network/ActualServerResponse.swift`): `transportError(_:)` for a failed transfer (cancellation stays cancellation, app errors pass through, a `URLError` keeps its code), `http(_:redirects:)` (HTTP and not a refused redirect), `requireSuccess(_:data:)`, `apiError(statusCode:data:)` and `structuredAPIError(from:statusCode:)` for Actual's error bodies. Each client keeps its own response cap and limit error. `SimpleFINBridgeClient` talks to the SimpleFIN bridge, not an Actual server, and keeps its own chain | A local `catch let error as URLError` chain, a hand-written 2xx or redirect check |
| SimpleFIN Bridge answer → Actual server download (and the bridge request) | `SimpleFINServerConversion` (`LocalFirst/Network/SimpleFINServerConversion.swift`), a port of `app-simplefin.js` checked value for value by `SimpleFINConversionOracleReplayTests` | A second SimpleFIN conversion or a hand-written bridge row mapping |
| SimpleFIN server download decoding (`/simplefin/transactions`, `/simplefin/accounts`) | `SimpleFINDownloadDecoder` (`LocalFirst/Network/SimpleFINDownloadDecoder.swift`) | A second decoder of those answers, a transport building `BankSyncAccountDownload` from them itself |
| Bank-sync endpoint selection | `BankSyncWorkflows.bankSyncRoute()` chooses the primary or fallback URL and header role. `bankSyncServerEndpoint(budgetID:)` adds the file ID and token for downloads. | Selecting a fallback in a provider client |
| Bank unlink | `BankSyncLinkSQL.makeBankSyncUnlinkMessages` preserves `last_sync`. Lifecycle unlink requires all seven unlink columns. Standalone unlink requires SimpleFIN and clears the subset present in the schema. `AccountLifecycleWorkflows.unlinkBeforeClose` commits the reviewed unlink outside History and handles GoCardless removal. | Clearing link columns in a close action |
| Bank-sync route requests (`/simplefin/*`, `/enablebanking/*`, `/gocardless/*`) | `ActualServerBankSyncPost` (`LocalFirst/Network/ActualServerBankSyncPost.swift`): JSON POST through `ActualServerRequestBuilder`, 60 s, the response cap, 404/405/501 as `nil`. Each provider client passes its file ID (or none) and its oversize error | A provider client with its own copy of the post, status and error handling |
| Durable bank-provider failure status | `BankSyncAccountDownload.durableStatus` (`LocalFirst/Network/BankSyncDownloadModels.swift`) and `ActualBankSyncDurableStatus.providerFailure` (`Shared/BankSyncSupport.swift`): a nonempty provider code signals failure; the case-sensitive type and code together identify the reason. The decoders require a transaction collection for success | A code-only status mapper or using a missing or empty code as evidence of a complete server response |
| Delete marks (`tombstone` messages) | `LocalFirstSyncMessageBuilder.tombstone(dataset:row:)` and `revive(dataset:row:)`. `scripts/lint-tombstone-messages.sh` fails on `column: "tombstone"` in Swift files under `Actualist/` outside the builder | A hand-written `makeMessage(... column: "tombstone" ...)` |
| Stored split error | `SplitTransactionError.isPresent(_:)` (present at all), `parse(_:)` (the stored JSON), `syncValue(_:)` (the cell to write) (`LocalFirst/SplitTransactionFamily.swift`) | A local `!error.isEmpty && error != "null"`, a hand-written error JSON |
| Budget screen sheets | `BudgetWorkspaceSheet` (`Features/Budget/BudgetWorkspaceActions.swift`). The compact `BudgetView` still mixes Boolean flags and item bindings until its follow-up lands. | A new flag-based sheet on the compact Budget screen. If one cannot wait, it must also join `monthSwipePresentationBlocked`. |
| Budget category actions (hide/show, group hide, carryover, delete) | `BudgetCategoryFlagWorkflow.commitCategoryHidden` / `commitGroupHidden` / `commitCategoryCarryover` and `BudgetCategoryLifecycleController.startDeleteCategory` / `startDeleteGroup`, with `BudgetActionBudgetScope` for the visible and selected budget. Each layout passes only its refresh closure, its `expectedMode` source and its sheet handoff. | A private copy of the guard-and-refresh or delete wrapper in `BudgetView` or `BudgetWorkspaceActions`, or an optional `currentBudgetID` |
| Sheet detents | `reviewSheetPresentation`, `reviewSheetDetents`, `toolbarlessSheetDetents` (`DesignSystem/ReviewSheetForm.swift`). `scripts/lint-sheet-detents.sh` fails on a direct call outside `DesignSystem/` and its `EXCEPTIONS` list (today `TransactionCategorySelectionView`, which keeps `[.medium, .large]` and system vertical-bar behavior at every text size) | `.presentationDetents(` |
| Themed list surface | `themedList()` (`DesignSystem/ReviewSheetForm.swift`) for the full background, text and tint treatment. Lists that inherit text or tint keep their narrower treatment | A copy of the full list background, text and tint chain |
| Review sheet scroll content | `ReviewSheetContent`, `ReviewSheetScroll` for custom stacks, and `reviewSheetColumn(topPadding:)` for scroll content under a fixed header (`DesignSystem/ReviewSheetStyle.swift`) | Repeating the review sheet padding and centered width limit |
| Neutral buttons in a system alert or confirmation dialog | `neutralPresentationTint { $0.alert(…) }` / `{ $0.confirmationDialog(…) }` (`DesignSystem/NeutralPresentationTint.swift`): presents it from a clear background layer under the primary-text tint, so Cancel and other non-destructive buttons are not accent-coloured. SwiftUI reads the tint from the presenting view, so a `.tint` on the dialog's own `Button`s does nothing | `.tint(…)` on an alert or dialog button, `.tint` on the whole presenting screen |
| Active-filter button on a content screen | `ActiveFilterLabel(systemImage:title:)` (`DesignSystem/ActiveFilterLabel.swift`), the label of a `.glass` button that opens the filters. Spending, account registers and the report explorer use it | A local icon, title and chevron label |
| A transaction list's filter | `TransactionFilterSelection` (`Features/Transactions/TransactionFilterSelection.swift`): nothing, a quick filter, a saved filter or conditions, one at a time, with the Uncategorized scope when conditions narrow it. `AccountTransactionsViewModel.changeFilters` is the only way to change it. `TransactionFeedQuery` is derived from it and only decides rows. Delayed work compares its `revision` | A status beside conditions, a second copy of the active filter's ID, saving or comparing conditions taken from the query |
| Replacing a list's filter, and asking first | `TransactionFilterReplacement` (`Features/Transactions/TransactionFilterReplacement.swift`), one per list, for quick filters, saved filters, Restore Default and Set as Default. `TransactionFilterReplacementAlert` shows its question. More Filters and clearing change the list directly | A check for unsaved conditions at a call site, an alert button that acts without its question's ID |
| A stored filter condition | `SavedFilterCondition` (`Repositories/SavedFilterCondition.swift`) carries the JSON with the query condition; `replacing(with:)` is an edit and `areSame` the one comparison, for "modified", for asking and for a save that writes nothing. `SavedFilterConditionReading` tells a condition Actual cannot build from one Actualist does not support. JSON for a new or changed condition comes only from `RuleCondition.init(savedQueryCondition:)`; a change to what it writes needs a `roundtrip` case in `scripts/transaction-query-parity` | Rebuilding an untouched condition from its query, comparing raw condition text |
| A deleted saved filter | `DeletedSavedFilter.forget(in:list:)` (`Features/Transactions/TransactionFilterReplacement.swift`) clears the list's reference and Spending's default, only when `SavedFilterWorkflows.savedFilterLookup` returns `.deleted`. `DeletedSavedFilterCleanup` runs it for as long as a list's screen shows, watching that lookup | Treating an unread list or a missing row as a deletion |
| Spending's default saved filter | `SpendingDefaultFilterStore` (`Features/Transactions/SpendingDefaultFilter.swift`, implemented by `AppState` over `AppSettings.defaultSpendingFilterIDByBudgetID`) keeps one saved filter ID per budget on this device. `SpendingDefaultFilter`, one per `SpendingVisit`, applies it once as the list opens, never over a search, a filter or an alert, also one that was cleared meanwhile, and restores it on request. A filter that cannot run never becomes the default | Storing the filter's conditions or account IDs, applying the default from a screen |
| New transactions that Spending's filters hide | `TransactionQuerySQL.transactionIDs(_:hiddenBy:in:db:)` (`LocalFirst/Database/TransactionQuerySQL.swift`) decides it with the list's own query, for the count and again inside the review's write. `SpendingHiddenNewTransactions` (`Features/Transactions/SpendingHiddenNewTransactions.swift`), one per `SpendingVisit`, counts them and marks them seen through `AppState.clearPendingNewTransactionIDs`. Leaving a filtered or searched list reviews only the rows that appeared in it | Comparing pending IDs with the loaded rows (a match can be unloaded), a second store of seen or hidden IDs, a separate badge update |
| Filters a report remembers | `RememberedReportFilters` (`Features/Reports/RememberedReportFilters.swift`) through `ReportFilterMemory`, per budget and report card in `AppSettings`. `ReportExplorerViewModel` restores it before its first load and writes it only when the filter sheet is applied. The Reports screen's card counts it too: `ReportDashboardSQL` resolves it against the current accounts and categories, reads its rows through `ReportExplorerSQL`, and names the card in `filteredCards`. `ReportExplorerFilters.differ(from:for:)` decides for both whether a report is filtered | Saving a draft before Apply, syncing it, a report reading another card's filters, a filter mark set apart from the numbers it describes |
| Sheet secondary action | `ReviewSheetSecondaryButton` (`DesignSystem/ReviewSheetStyle.swift`), and `ReviewSheetMoreMenu` for a "…" menu in the bottom bar | A copied glass Cancel button or menu |
| Picker sheet search field (magnifying glass, text field, clear button, capsule) | `PickerSearchField(prompt:text:isFocused:)` (`DesignSystem/PickerSearchField.swift`); pass `isFocused` when the picker raises the keyboard on appear. Known variants that stay: `AccountTransactionsSearchBar` (its trailing button also closes the bar) and the batch category picker's `reviewSheetFieldStyle` text field | A local `searchField` with `Image(systemName: "magnifyingglass")` and a `Capsule` background |
| Settings list error row | `SettingsErrorText(message:font:)` (`Features/Settings/SettingsErrorText.swift`): footnote (or the passed font) in the danger colour with `settingsRowChrome()`. Known variants that stay: the New Payee and App Icon sheet errors (review-sheet cards, fixed-size or centred) and the Custom Headers error section | A local `Text(message).font(.footnote).foregroundStyle(ActualistTheme.danger)` row in a Settings list |
| `isPresented` / `item` binding for a presentation owned by a view model or coordinator | `Binding<Bool>.presented(when:onDismiss:)` and `Binding<Item?>.presentedItem(_:onDismiss:)` (`Shared/Binding+PresenceDismissal.swift`): the getter reads the owner's state, setting `false`/`nil` runs `onDismiss`. `Binding.isPresented(matching:)` (`DesignSystem/Binding+PresentedItem.swift`) is the per-row `confirmationDialog` flag for a shared item. Known variants that stay: bindings whose setter also takes `true` (`MainTabView` settings route), assigns the value back (`AccountsView`, `AccountTransactionsView` item bindings, the editor's child picker items) or guards on another identity (`SchedulesView.workflowSheetBinding`) | A hand-written `Binding(get: { x != nil }, set: { if !$0 { dismiss() } })` |
| Review sheet notice card and footnote | `ReviewSheetNotice(message:symbol:tone:font:padding:)` and `ReviewSheetFootnote(_:symbol:)` (`DesignSystem/ReviewSheetNotices.swift`): the symbol-and-sentence card on the review surface (tone `.secondary`/`.warning`/`.danger`; a sheet with its own type scale passes `font`), and the `.footnote` secondary explanation under the cards | A local `Label` + `.foregroundStyle(ActualistTheme.danger/warning)` + `.fixedSize` + `actualistReviewCard`, a local `noticeCard`, a hand-written footnote `Text` |
| Matching rule skipped because it is unsupported | `RuleConditionEvaluator` detects the skip; `TransactionRulePreview.skippedUnsupportedRule` carries it to the caller. `SkippedRuleNotice` (`Shared/SkippedRuleNotice.swift`) owns the warning copy | Inferring a skip from a rule being read-only, or repeating the warning copy in an import or posting result |
| "X Not Posted/Changed/Converted" failure sheet | `ReviewSheetFailure(title:message:footnote:onClose:)` (`DesignSystem/ReviewSheetNotices.swift`): header, danger notice, footnote and a Close bar | A third copy of the header + notice + footnote + Close sheet |
| One-line transaction summary on a review card (payee/context left, amount and optional status right) | `ReviewTransactionLine(title:context:amount:note:status:statusColor:titleStyle:)` (`DesignSystem/ReviewTransactionLine.swift`): the adaptive `ViewThatFits` row the merge, duplicate and batch reviews use; `.quiet` title is the merge input card's caption title | A local `HStack`/`VStack` identity-plus-amount pair |
| Card surface (`surface` fill, 1 pt separator stroke, `Radius.card`) | `actualistCardSurface(bordered:clipsContent:)` (`DesignSystem/ActualistCardSurface.swift`); `actualistReviewCard(padding:)` is the padded, full-width form of it | A hand-written `.background(ActualistTheme.surface, in: RoundedRectangle(cornerRadius: ActualistTheme.Radius.card…))` with or without a `strokeBorder` overlay |
| Plain label-and-value row inside a card | `LabeledValueRow(label:value:valueColor:)` (`DesignSystem/LabeledValueRow.swift`), density-sized; `ReviewSummaryRow` is the variant with a symbol tile | A local `HStack { Text(label); Spacer(); Text(value) }` summary row |
| Plain list row (no insets, separator or row background) | `plainListRow()` (`DesignSystem/ActualistTheme.swift`) | The `.listRowInsets(EdgeInsets()).listRowSeparator(.hidden).listRowBackground(Color.clear)` chain |
| Colours, typography, radii | `ActualistTheme` (palette colours, the fixed `syncOnline`/`syncPending`/`syncOffline` and `moveMoneyHeaderFill` colours, and `ActualistTheme.Radius.card`/`panel`/`sheetCard`/`control` for 18/22/24/12), `ActualistTypography`, `GroupedRowPosition` (`DesignSystem/`); `.actualistScaledSymbol(size:weight:relativeTo:)` for a symbol glyph beside text that scales. A fixed `.font(.system(size:))` is allowed only with an adjacent one-line reason (fixed tile, fixed-size amount, image-rendered card) | `Color(red:…)`, a repeated radius literal, an unexplained `.font(.system(size:))` |
| App Store rating request | `ReviewPromptCoordinator` (`App/ReviewPromptCoordinator.swift`): a screen calls `recordSuccessfulAction()` after a budget assignment, Move Money, Apply Templates or a saved transaction; `ReviewPromptPolicy` (`Shared/ReviewPromptPolicy.swift`) holds the usage and 90-day rules, and `ReviewPromptHost` alone calls `requestReview` once no sheet, popover or dialog is up. `scripts/lint-owned-patterns.sh` (`review-request`) checks `.requestReview`, `SKStoreReviewController` and `AppStore.requestReview` outside `ReviewPromptHost`. Review bare calls manually. | A direct `requestReview`/`SKStoreReviewController` call, a second usage counter |
| Test store fixtures | `makeOpenedWritableStoreBundle` (`ActualistTests/LocalFirstActualStoreTestSupport.swift`), `TestLocalDay` | A new private bundle or date helper |
| Test databases (a throwaway SQLite file) | `TestDatabaseFixtures` (`ActualistTests/TestDatabaseFixtures.swift`): `makeLedgerFixture` (what `makeSQLiteFixture` calls) and `makeWritableStoreDatabase` clone a template built once per process; `openedDatabase(at:localNodeID:)` opens off the main actor; `starter(at:localNodeID:)` is the oracle starter. `TestFixtureGate.shared` is held by database-backed oracle replay cases for a whole case; `TestFixtureGate.fileInstall` is for short builder file work. Never wait on one gate for the other's work. `scripts/lint-owned-patterns.sh` (`test-direct-database`) checks the listed constructor spellings and multiline starts in `ActualistTests` outside `TestDatabaseFixtures` against a shrinking baseline. | A direct `DatabaseQueue(path:)` DDL, a `BudgetDatabase(databaseURL:)` on the main thread, a new hand-rolled temp-directory database |
| Test waiting | `TestLatch`, `ObservedTestState`, a fake's `waitFor…()`. A wait with a deadline is `TestLatch.wait(timeout:)` or `waitOrThrow(timeoutError:)` (`ActualistTests/TestLatch.swift`), or `ObservedTestState.holds(within:)` for an observable condition: the deadline check runs on the main actor, behind the work the event needs, and the default is `TestWait.defaultTimeout` | Yield loops, sleeps, a `withTimeLimit` whose timer throws from a nonisolated task (it fires before a queued main-actor job under load), a per-file copy of the latch wait, a new `.seconds(10)` literal |
| Screenshots kept by a UI test | `attachAppScreenshot(named:app:)` for the app's window and `attachScreenScreenshot(named:)` for the whole screen (`ActualistUITests/UITestScreenshots.swift`). `scripts/lint-owned-patterns.sh` (`ui-test-screenshot`) checks `XCTAttachment(screenshot:` outside it | A per-suite `capture` or `attachScreenshot` helper, an inline `XCTAttachment(screenshot:)` |

Every new owner adds its row here in the commit that creates it. Removing
a row needs the user's approval.

## UI Principles

- Match the dark, compact, money-forward palette until settings-driven themes
  are implemented.
- Use real Liquid Glass APIs for prominent actions and reusable panels. For
  native navigation chrome, use native SwiftUI structures (`TabView`, `.toolbar`,
  navigation stacks) and let the system draw the Liquid Glass.
- Any visual result that looks like a smaller rounded button inside a larger
  rounded button is wrong and must be fixed before handoff.
- Use native symbols/icons where possible.
- Keep rows dense and scannable.
- Make money states visually distinct:
  - Green for available/positive.
  - Yellow for caution/special availability.
  - Red for overspent/error.
  - Gray for zero/inactive.
- Support Dynamic Type without breaking row layout.
- Build loading, empty, error, and partial-refresh states for each sync-backed
  screen.
- First launch must route to Actual server URL/password onboarding and budget
  selection before the main app shell.
- The main tab bar is Budget, Spending, Accounts, and Reports, rendered with
  native `TabView`/`.tabItem`. Settings is reached from the Budget screen's
  gear/overflow menu, not as a tab.
- Closed accounts and hidden categories should be collapsed by default when
  present.

### Sheets And iPhone Duo

- Size a sheet by its content. A short question or review uses `.medium`, a
  sheet that can grow uses `[.medium, .large]`, and only a sheet whose content
  needs the height uses `.large` alone. Never make a sheet full height by
  default.
- Set detents only through the helpers in
  `Actualist/DesignSystem/ReviewSheetForm.swift`:
  `reviewSheetPresentation(detents:appState:)`, `reviewSheetDetents`, or
  `toolbarlessSheetDetents`. Do not call `.presentationDetents` directly.
  `reviewSheetPresentation` and `reviewSheetDetents` force `.large` at
  accessibility sizes. `toolbarlessSheetDetents` keeps the supplied detents.
  On iOS 27.1 and later the shared modifier disables the vertical bar for
  any set other than `[.large]`.
- On iPhone Duo's front screen (iOS 27.1 and later), every sheet gets a
  vertical bar beside its content. The bar holds the status bar and any
  toolbar items. A toolbar-less sheet that can sit below full height turns the
  bar off, so its content centres under the grabber. A full-height sheet keeps
  the bar, because turning it off moves the status bar above the sheet and
  costs 74 points of the short screen.
- So a toolbar-less `.large` sheet has the status bar in a column beside its
  trailing edge. If trailing content, such as a picker value, sits under the
  clock or the Wi-Fi icon, the sheet should be shorter.
- Check a new or resized sheet on the iPhone Duo simulator on the current iOS
  runtime as well as a regular iPhone.

## Simulator Builds And Visual Verification

Simulator and device destinations reach Xcode by UDID, never by display name.
See [Build and run](docs/DEVELOPMENT.md#build-and-run) for simulator resolution.
Use the current configuration and actual device list. Do not assume a
historically healthy destination remains healthy.

Do not start a build, test, launch, or screenshot workflow against shared
simulator/DerivedData resources while another invocation is using them.
`scripts/test.sh` coordinates its own callers; other tools do not automatically
participate in its lock.

Never assume a small selection cannot stall in test code, dependencies or
coordination. Follow [Stalls, Failures, And Lock Recovery](#stalls-failures-and-lock-recovery)
before attributing a stall to the simulator.

For UI changes, drive an appropriate pinned simulator with the bundled demo
budget and inspect a screenshot rather than asking the user to tap through
onboarding. After confirming the simulator's installed app/data are disposable,
use:

```sh
scripts/run-ios-simulator.sh --boot --reset --demo --screen budget --screenshot
```

`--screen` is a slash path. Roots are `budget`, `spending`, `accounts`, `reports`,
`history`, `settings` and `uncategorized`. Settings pages can be nested
(`settings/appearance`) or used as a unique shorthand (`appearance`).

`--reset` uninstalls first. Use it only for a confirmed disposable demo/test
installation, not to erase an existing real selected budget. If the installation
is not disposable, choose a separate simulator/test installation; do not assume
`--demo` will replace its selected budget. Without reset, `-actualist-demo`
preserves a real selected budget, which may resume normal server sync.

Screenshots default to `.artifacts/screenshots/` (gitignored) unless
`ACTUALIST_SCREENSHOT_DIR` overrides it. Read the PNG to confirm the result.
A successfully entered bundled demo session is offline
and writes no sync token; the `--demo` flag alone does not guarantee that
session was entered or that the screenshot contains demo data.

Follow [Verification Budget](#verification-budget) for when to check screens,
devices and themes. Documentation, test-runner, or test-fixture changes do
not require screenshots or a UI matrix.

## Sandbox And Escalation Defaults

Use the execution environment's supported permission/escalation mechanism.

When a specific command is already known to require permissions unavailable in
the current sandbox, request the required execution mode directly rather than
repeating a known-denied attempt. Do not generalize that limitation to every
Xcode, socket, or public-network command.

A sandbox DNS, filesystem, signing, or network restriction does not establish
that a simulator, device, server, or public route is broken. Preserve the actual
error and distinguish local execution restrictions from remote failures.

Never bypass required authorization or assume that a different execution
mechanism is necessary before examining the actual failure.

## Testing Scope And Reuse

### Test Economy

A test earns its place by catching a regression no other test catches. Test
code already outweighs app code, and every test costs run time, fixture load
and upkeep. For work outside the scenarios below, write the fewest tests
that pin the behavior.

Test-count limits do not apply to scenario tests for money, bank links,
sync, imports, transfers or deletion. Ship each such change with tests for
the combinations that apply. Cover several accounts in one run in different
orders, a change from another device before submission, references to deleted
or closed items and the state before anything loads. At each step, test
cancellation, failure and app exit, each followed by a retry. On screens
with state, cover folding or resizing, backgrounding, switching budgets and
Sample Values.

- Parameterize cases that share a path and differ only in values.
- Never hand-write a test that repeats an oracle case. Where a parity domain
  covers a behavior, the oracle is its test. Add a hand-written test only for
  what the oracle cannot see, such as Actualist's side of a known divergence,
  sync messages the replay does not compare, or a UI state, and say which in
  a one-line comment. A new test in a suite that `config/parity/domains.json`
  lists under `oracleSuites` carries `// Oracle gap: <what the oracle cannot
  see>` directly above it. `scripts/lint-test-commits.sh` checks new hand-written
  tests in mapped suites for this comment only when net test growth is positive.
  It skips `*Oracle*` paths, fixture directories and JSON.
- Test behavior through the seam production uses. No tests of fakes or test
  helpers, and none of implementation details a refactor could change without
  changing behavior.
- Pure logic gets a pure test. Build a database or store fixture only when the
  behavior needs one.
- When a change makes a test redundant, because an oracle case now covers it
  or the behavior moved or was retired, delete or merge it in the same commit.
  Removing a test is part of the change, not a later cleanup.
- Red-first means one failing test for the change, not one per branch of the
  implementation. List the edge cases in the plan, and test those that can
  fail differently.
- A handoff reports the net tests added and removed. A commit that adds more
  than ten net tests, or adds tests with more than five store or database
  fixture lines, carries `Test-Growth: <why fewer would not do>` in its message;
  `scripts/lint-test-commits.sh` fails without it, and
  `scripts/lint-test-growth.sh --since 30.days` reports a longer stretch.
  The commit guard counts Swift Testing and UI test declarations, and counts
  fixture-builder matches in files adding tests using
  `config/structure/test-fixture-builders.txt`. `Test-Growth` needs at least
  eight characters of explanation. Phase growth reports count `@Test` declarations.

### Supported Commands And Execution Policy

`scripts/test.sh` is the executable source of truth for test selection and
execution policy. Inspect its help or dry-run output when needed; do not launch
a test merely to discover what command it would run.

Supported entry points:

- `scripts/test.sh unit <Suite>...`: focused unit suites.
- `scripts/test.sh unit`: the complete populated unit target.
- `scripts/test.sh ui [Suite[/testMethod] ...]`: selected UI suites or methods, or all UI suites when omitted.
- `scripts/test.sh all`: the complete unit and UI selection.
- `scripts/test.sh --dry-run unit`: print the unit command without launching
  Xcode or touching the invocation lock.

When `ACTUALIST_TEST_PARALLEL` is unset:
- `unit` enables parallel testing.
- `ui` runs the selected UI suites in parallel on simulator clones
  (`ACTUALIST_UI_TEST_WORKERS`, default 4), then the serial-only suites in a
  second, serial pass. `all` adds a parallel unit pass first.
- The serial-only list is `serial_ui_suites` in `scripts/test.sh`, each with
  its reason. Today it holds only `LabBudgetSwitchUITests`, which signs in to
  the shared lab server. Add a suite there only for state a clone cannot
  isolate, never to hide a flaky test.

Explicit `ACTUALIST_TEST_PARALLEL=1` runs the whole selection in one parallel
pass. Explicit `ACTUALIST_TEST_PARALLEL=0` runs it in one serial pass. Other
values, including an explicitly empty value, are invalid.

UI tests must not depend on test order. Pass
`-actualist-replace-demo-for-ui-testing` on each test's first launch and omit
it on relaunch. It clears an existing demo and, in DEBUG, resets preferences
at onboarding with no selected file. To install a demo, also pass
`-actualist-demo` or `-actualist-tracking-demo`. See [Checks](docs/DEVELOPMENT.md#checks)
for archived versus current dates. Device state the app cannot reset, such as
Reduce Motion in the Settings app, is restored in `addTeardownBlock`, never in
`defer`.

Use the normal defaults unless the user or an approved diagnostic plan
explicitly specifies another mode. Serial execution is a diagnostic escape
hatch, not the default workaround for a failure.

Do not propagate a one-off serial override into later worker prompts or change
the script's defaults because one run failed.

Invoke real tests through the existing wrapper. Do not bypass it with raw
`xcodebuild test`, `test-without-building`, PATH shims, custom flag combinations,
or a new runner unless an explicitly authorized experiment requires that work
and preserves invocation ownership.

A harmless `xcodebuild` stub is appropriate for explicitly scoped wrapper
behavior checks in a disposable harness. Never use it for real app validation.

Unfiltered `xcodebuild test` on the shared scheme includes UI tests. Never call
that a unit-only run.

### Accepted Fixture And Suite Scheduling Boundaries

- Preserve the fresh `FakeKeychainBackend()` defaults in
  `makeOpenedWritableStoreBundle` and `makeBankSyncStore`.
- These synthetic store/workflow fixtures normally do not need real
  system-Keychain access. The real `KeychainStore`, store behavior, database
  operations, and assertions remain under test.
- Preserve explicit backend arguments and forwarding. Tests that genuinely
  require operating-system Keychain behavior must opt into that dependency
  deliberately. Do not change production defaults to accommodate tests.
- Give independent fixtures independent fake instances. Do not replace them
  with a static/global/shared fake. When a test intentionally shares credential
  state, make that sharing explicit within the test.
- `FakeKeychainBackend` is mutable and `@unchecked Sendable`; it is not generally
  thread-safe. The audited affected fixture paths confine its synchronous
  accesses to MainActor. Preserve that invariant, or review a newly introduced
  cross-executor consumer before using the fake there. A fresh instance per
  test does not prove safe concurrent access within that test.
- Preserve `@Suite(.serialized)` on `LocalFirstActualStoreTests`. It is the
  accepted internal scheduling choice for this large suite; unrelated suites
  remain eligible for parallel execution.
- Another suite that merely instantiates `LocalFirstActualStoreTests()` to use
  helpers does not inherit that suite's serialization.
- Suite serialization does not disable asynchronous/concurrent operations
  deliberately created inside an individual test.
- Do not remove legitimate production or test actor isolation, weaken
  assertions, increase time limits, or add serialization broadly to obtain a
  green run.
- Oracle replay can run many cases concurrently. A database-backed replay takes
  `TestFixtureGate.shared` before building its database and holds the permit
  for the case. It opens throwaway databases off the main actor through
  `OracleReplayDatabase`. Use `OracleJSONFileCache` for shared JSON reads.
  Without these, the cases flooded the disk and the
  main actor until a time-limited test expired and its host was replaced. A
  new replay suite follows the same pattern.
- `scripts/test.sh` keeps the run output in `.artifacts/last-test-run.log` and
  fails when a test host was replaced mid-run (the same host name under a
  second pid within one pass). Swift Testing and the result bundle silently
  omit the tests that were still running in the replaced host, so a green
  summary alone is not proof of a complete run. Invalid selections, names absent
  from the target's sources and a held lock fail before build (exit 2). The
  source check searches the target, so it cannot establish that a method belongs
  to that suite. After an otherwise successful Xcode pass, host replacement gives
  exit 3 and no reported tests or detected missing selectors give exit 4. The
  wrapper prefers that pass's result bundle. Its log fallback skips individual
  selector checks if it sees serial Swift Testing results. Check the evidence.
  Normal passes continue after a failure and return the first nonzero status.
  A Swift Testing method selector needs its `()`, e.g. `Suite/test()`,
  and a file of tests in an `extension` is selected by the suite it extends.
- Do not split targets or broadly reorganize fixtures as routine flake recovery.
  A future split needs an approved purpose, dependency analysis, and complete
  before/after test inventories. File prefixes alone are not dependency
  boundaries.
- If unit targets or suite identities change, update wrapper selection and
  focused-test routing together. Verify that tests have not disappeared or been
  duplicated.

### Test Coordination

- Wait for meaningful events or task completion, not an assumed number of
  scheduler turns.
- Do not add `while ... { await Task.yield() }` polling or bounded "give the
  scheduler time" yield loops. A single `Task.yield()` is also not proof that
  another task has processed a released response.
- Prefer existing fakes' `waitFor...()` methods, completion acknowledgments, or
  awaiting the actual task when those express the behavior being tested.
  Use `TestLatch` or `ObservedTestState` only where their contracts fit.
- New or changed waits need an explicit failure/cancellation strategy. Do not
  assume a test-level `.timeLimit` will forcibly release a continuation or stop
  a cancellation-insensitive operation.
- Distinguish the test waiting for an event from a fake operation intentionally
  ignoring cancellation to exercise a late result. Do not remove the late-result
  scenario while "fixing" its synchronization.
- For stale-result tests, establish that the obsolete operation has completed
  or reached the relevant rejection point before asserting that state remained
  unchanged.
- Keep coordination hardening scoped. Existing helper limitations do not
  authorize converting every wait during an unrelated task.

### Verification Budget

Test execution is expensive. Choose the necessary scope before running it, use
recent comparable evidence for duration estimates, and do not launch a full
suite merely to estimate how long it takes.

Default implementation budget:

- At most three full-suite invocations per implementation session, shared by
  the main agent and all workers.
- At most one planned full-suite invocation per phase, after the final relevant
  edit and only when the validation matrix requires it.
- A complete `unit` or `all` invocation consumes the full-suite budget.
  Near-complete selections or artificial batches used to recreate most of the
  suite are full-equivalent work; do not evade the cap with selectors.
- While iterating, use focused suites for changed behavior and relevant callers.
  Do not run broad/full verification to "see where things stand," after each
  worker handoff, or merely to confirm a commit.
- Finish the relevant review before the phase's full run. New edits do not reset
  the budget or automatically authorize another full run.
- Run affected UI/device/theme verification once at closeout of a UI change,
  not after every iteration.
- If required verification exceeds the agreed budget, report the need and obtain
  authorization rather than continuing silently.

An explicitly authorized diagnostic or reliability plan may define its own
bounded budget, including repetitions on unchanged code. State the configuration,
question, measurements, acceptance criteria, stop conditions, and maximum runs
before execution.

Predetermined confirmation runs are not retry-until-green. Stop on the plan's
first failed condition; do not silently change the candidate, thresholds, or
selection and restart acceptance.

A retry following an infrastructure failure is not automatic. Identify and
resolve the concrete failure, confirm quiescence, and ensure the rerun fits an
explicitly agreed budget. An assertion failure or test time-limit failure is
not, by itself, an infrastructure diagnosis.

The main agent must put allowed verification commands and counts in worker
prompts. Workers report requests for broader verification instead of spending
additional runs independently.

### Validation Matrix

Choose validation from changed behavior and its callers. Do not treat commit,
push, phase completion, or handoff as a reason to repeat successful validation.

| Change | Required validation beyond applicable static checks and diff review |
| --- | --- |
| Already validated work being committed or pushed | Reuse applicable results for the same tested source, tests, configuration, and relevant toolchain. |
| Documentation or comments only | No app build or tests. Run applicable documentation/static checks. |
| Test-only changes | Changed test suites; full coverage checks when scheduling, discovery, or shared fixture scope requires them. |
| Scripts or developer tooling | Syntax checks and focused behavior checks for the changed tooling. Do not invoke the app suite merely to test shell process/lock behavior. |
| Contained production logic | Affected unit suites, including relevant caller/regression coverage. |
| UI layout or interaction | Compile, inspect affected screens, and run relevant UI regressions for changed interactions; include unit tests when view-model/domain behavior changes. No unrelated UI suites. |
| Shared database, sync, money logic, broad refactors, or runtime-relevant project/target configuration | Full unit suite and relevant integration coverage; affected UI tests only when UI behavior is at risk. |
| TestFlight release | Full unit and UI coverage plus `scripts/parity.sh verify-all`, reusing applicable evidence when the release records the already validated state. |

Full UI coverage is required for releases and broad UI/navigation changes.
Routine backend changes do not require it. Verify affected iPad layouts when
changing adaptive UI; do not repeat a whole device/theme matrix for a localized
change.

A successful normal test build satisfies compilation for the targets it built.
Do not add a separate identical build. Build other affected targets if the
selected test run did not compile them.

The normal Swift 6 build performs the project's compiler-enforced concurrency
checks. Do not add a redundant strict-concurrency overlay build. A passing build
does not establish cancellation behavior, forward progress, freedom from
blocking, or the safety of unchecked annotations; verify the affected runtime
behavior when relevant.

Focused runs need not precede an already sufficient full run. Do not run both
parallel and serial full suites unless a bounded scheduling/reliability
investigation explicitly calls for them.

### Parity Oracles

`config/parity/domains.json` maps Actual-compatible behavior to its oracle
harness and Swift oracle suites. `config/parity/oracle-pin.json` names the
pinned Actual release. `scripts/parity.sh touched` lists the domains a working
tree or range touches.

Match Actual unless there is a good reason to deviate. Where Actual has the
behavior, Actualist copies it: no extra in-app notices, prompts or safety
checks Actual lacks, so a budget looks and behaves the same in both apps. A
good reason is concrete, such as Actual's behavior being a bug or losing data.
A kept difference is a registered divergence with that reason (see below).
When a plan or report offers a choice about a difference, the match-Actual
option comes first and is the recommendation unless such a reason exists.

- A change matching a domain's paths requires
  `scripts/parity.sh verify <domain>`. A hand-written test is not a substitute.
  The verify run counts toward the verification budget like any focused run.
- `scripts/parity.sh verify-all` processes every domain with a harness or suites
  and makes at most one combined Swift invocation. See
  [Everyday use](docs/DEVELOPMENT.md#everyday-use) for failures and skips.
  Use it for an oracle re-pin or a release check, not in place of
  `verify <domain>` for a routine change. It counts as one focused run, not a
  full-suite run.
- New behavior that Actual also has requires a new oracle case in that
  domain's generator. Every domain in `config/parity/domains.json` has a
  harness. A new domain arrives with its harness and fixture in the plan that
  adds the behavior; never add an entry with `harness: null`. Payees,
  categories, account groups, reports and undo once ran without an oracle,
  and their first oracle runs found 28 differences from Actual.
- A new file that holds a domain's behavior joins that domain's `paths` in
  `config/parity/domains.json` in the commit that creates it. A file missing
  from the map is a change `scripts/parity.sh touched` cannot see.
- A Swift file whose comments say it follows Actual ("Actual's", "like
  Actual", "matches upstream", a loot-core or desktop-client path, a `.ts`
  file name) must match a domain's `paths`, or be listed with its reason in
  `config/parity/unmapped-actual-references.txt`.
  `scripts/lint-parity-references.sh` enforces it. The list only shrinks: an
  entry fails once its file is mapped, deleted or no longer names Actual, and
  a new line needs the maintainer's approval.
- Expected values in an oracle fixture come only from running its generator
  against the pinned Actual. Never edit them by hand.
- A divergence from Actual is a finding (`OP-nn`), not something to hide. It
  may keep a test green only as `withKnownIssue("OP-nn: ...")` around that one
  case's comparison, with a matching entry in
  `config/parity/known-divergences.json`. Never use `isIntermittent`. The fix
  removes the marker and the entry in the same commit. A difference the user
  decides to keep stays marked, with `"status": "intended"`, a decided date and
  the reason. The registry's `User decision <date>:` wording stays in the
  registry; the commit that marks it states the reason in developer voice.
  Intended entries never block a release or merge.
- `scripts/parity.sh` takes `ACTUALIST_PARITY_ORACLE_ROOT` from the
  environment or, when unset, from the gitignored `scripts/lib/lab.env`.
  Without either, `verify` and `verify-all` skip configured regenerate-and-diff
  steps. Report that skip. It is not a fresh-oracle pass.

### Evidence And Reuse

Record enough evidence to establish:
- The command, scope, destination/runtime, and execution mode.
- The relevant source/configuration state, including applicable uncommitted
  changes and overrides rather than only the HEAD commit.
- The numeric exit status, result-bundle outcome, and artifact paths.
- Tests executed, passed, failed, skipped, or left unfinished.
- Relevant toolchain information and any unexpected test-host termination.

For long diagnostic/acceptance runs, prefer non-PTY supervision with output
redirected to a regular log and a separately captured exit status. Do not depend
on a PTY or log stream reaching EOF to decide that the invocation finished.
Use the approved external execution ceiling and confirm ownership before
stopping processes.

Do not treat a green summary as sufficient when the expected tests did not run.
When changing scheduling, fixtures broadly, target membership, or discovery,
compare test identities and parameterized coverage with a complete reference
selection. Do not confuse test functions, parameterized argument nodes,
invocations, or assertion counts.

Historical counts and timings are evidence for their recorded source state, not
permanent required totals. A smaller result after a host failure is not a new
coverage baseline.

Performance gates in a diagnostic plan are distinct from test assertions and
framework time limits. A functionally passing run can miss an experiment's
performance gate; describe both outcomes accurately.

Reuse results when their relevant inputs remain applicable. A commit that only
records the validated working-tree state does not invalidate them.
Documentation/comment-only edits do not, by themselves, require runtime
revalidation.

Relevant code, test, configuration, or toolchain changes require fresh affected
checks. Failures, incomplete execution, or missing evidence cannot be treated
as a pass for the affected scope. Do not add a validation-cache framework.

Report what ran or was reused and any outstanding required check. A deliberately
focused run is complete validation when this policy calls for focused scope;
do not label it incomplete because unrelated suites were omitted.

### Stalls, Failures, And Lock Recovery

A slow or stalled run is a symptom, not a diagnosis. Inspect the actual phase,
logs, process state, and available results before attributing it to compilation,
test code, synchronization, external services, or simulator infrastructure.

- Do not assume a small selection cannot hang because of test code.
- Do not assume that all main-actor tests are defective or that total test count
  determines a universal safe concurrency threshold.
- Do not infer the installed runner's behavior solely from current upstream
  source, a scheme attribute, summed test durations, or a different toolchain.
- For a further diagnostic run, define the evidence needed in advance. If stack
  capture is the purpose, verify a usable capture path and do not spend the
  entire run after capture has failed.
- Separate observation from interpretation. Stack-sample frequency is not CPU
  utilization, and a continuation being resumed is not proof its consumer has
  completed.
- Treat unexplained failures as findings to resolve within scope or report.
  Do not delete/quarantine tests, weaken assertions, increase limits, or switch
  execution mode simply to obtain a pass.

The wrapper's lock is `.artifacts/.test-run.lock`.

- It coordinates cooperating `scripts/test.sh` invocations in this checkout.
  It does not cover raw Xcode commands, other checkouts, or every simulator
  process.
- Simulator resolution precedes the lock. After locking, a real run attempts
  to delete shut-down XCTest clones whose device metadata is at least ten
  minutes old. On exit it attempts to delete shut-down clones absent from its
  initial snapshot. The clone set spans checkouts. Coordinate simulator use
  before invoking the wrapper.
- An uninterrupted invocation releases its own lock once xcodebuild exits on
  its own and ownership is confirmed. That includes test and build failures
  (exit status below 128), so a red-first run does not strand the lock.
- An interrupted invocation sends xcodebuild SIGTERM and waits up to 60
  seconds for it to exit. If it exits, the lock is released; if it is still
  running, the lock is retained.
- A signal-terminated xcodebuild while the wrapper was not interrupted (exit
  status 128 or higher), a failure to start it, or an ownership mismatch
  deliberately retains the lock.
- Existing locks are not automatically reclaimed, including locks with missing,
  malformed, or dead-owner metadata.
- Help, invalid arguments, invalid parallel values, and dry-run do not acquire
  or modify the lock.
- A retained lock is not proof that work is still running; a dead recorded PID
  is not proof that all associated work has ended.

Recovery is explicit. Inspect the lock metadata, invocation evidence, and
associated processes, including actual test hosts and simulator clones.
Confirm that the prior invocation and its relevant test activity have ended
before removing only that verified stale lock. If ownership or quiescence is
uncertain, stop and report rather than guessing.

Stop only processes positively associated with the affected invocation.
Never use blanket `pkill -f xcodebuild`, `killall`, or broad process-group
termination as routine recovery.

The wrapper attempts to terminate its recorded direct child on interruption;
it does not guarantee that every simulator descendant has stopped. SIGKILL
cannot run cleanup handlers. Confirm actual state before recovery.

XCTest may execute on a clone with a different UDID from the pinned destination.
Identify the actual affected host rather than assuming the base simulator is
where the test process lives.

Shut down a specific simulator only after confirming its involvement and that
unrelated work will not be interrupted. Simulator deletion, erasure, or clearing
DerivedData/Keychain is not routine recovery and requires a concrete reason and
appropriate authorization.

## Mandatory Pre-Handoff Verification Gate

Builds and tests are necessary but not sufficient. Before handing off a
production-code change, review the completed diff against the architecture gate.

- Changes to money, bank links, sync, imports, transfers or deletion require
  a reviewer who did not write the change and tries to break it. Before
  handoff, also exercise the change in the running app as a user would.
- Keep fixes in small batches and review each batch separately. During
  release preparation, accept only fixes. Only incorrect amounts, data loss,
  crashes or privacy leaks block a release.
- Run `scripts/check.sh` after the final relevant edits, or reuse an applicable
  result. Its appearance in multiple sections is not a requirement to run it
  multiple times.
- Fix failures introduced by the change. Report pre-existing or external
  blockers without silently expanding scope to resolve unrelated work.
- Inspect the entire diff. Compare touched-file size and responsibilities with
  the pre-implementation decision. A passing suite does not excuse unplanned
  structural growth.
- Search changed and directly related code for duplicate helpers, repeated
  derived-state/fallback expressions, parallel sources of truth, identity
  wrappers, and new Boolean-flag state machines. Resolve issues within the
  approved scope; report broader findings.
- List the reuse searches you ran and the owners you used. Confirm that no new
  code duplicates a Canonical Owners row, and that every new shared helper
  added its row.
- Audit every changed SwiftUI view against the ownership rules. Confirm that
  remaining `@State` values are presentation-only and that no binding/action
  computes payload values, money conversions, or business rules.
- Audit every `AppState` change and confirm that it is app-wide
  session/settings/routing coordination.
- Confirm the diff adds none of these: a domain member on `BudgetDatabase` or
  `LocalFirstActualStore`; a `+X.swift` file for a type the app owns; a
  repository conformance on the store; a requirement for another domain on an
  existing protocol; a protocol-extension body for a requirement; an
  `internal` helper only one type calls; net lines in a listed size
  exception; a file path cited where a type and member would do.
- Do not introduce new concurrency warnings in changed code. Do not silence
  diagnostics with `@unchecked Sendable` or `@preconcurrency` without a
  documented invariant and appropriate focused verification.
- Run or reuse the checks required by Testing Scope And Reuse.
- Introduce no new warnings in changed code. Record pre-existing or external
  warnings separately; do not filter them out or expand scope to eliminate them
  without authorization.
- `scripts/check.sh` includes Liquid Glass lint; do not rerun it separately
  unless relevant inputs changed or a focused diagnostic requires it.
- For new trailers, complete the range check in
  [Commit And TestFlight Notes](#commit-and-testflight-notes) and fix
  violations before handoff.
- Confirm new Swift files belong to the intended synchronized groups/targets
  and that structural edits received the appropriate compile check.
- Confirm changed `BudgetMonth`, `Account`, and `Transaction` reads/writes
  against SQLite fixtures or a throwaway synced budget.
- Run `scripts/parity.sh verify <domain>` for every touched parity domain, and name
  touched uncovered domains as unverified against Actual.
- Verify money formatting/conversion against Actual amount units whenever money
  display, parsing, serialization, or calculations change.
- Verify relevant sync-token, password, encryption-key, and budget-data
  redaction behavior when security, diagnostics, persistence, or networking
  changes.
- For frontend changes, inspect affected screens in an iPhone-sized simulator
  or preview, including affected light/dark settings and adaptive layouts.

The handoff must report structural compliance, verification scope/evidence,
known limitations, and any outstanding required check.

Implementation, verification, commit, push, and release are distinct states.
Work may be implemented and verified while intentionally uncommitted. Do not
create a commit or run additional tests merely to make a tracker look complete.

When required verification could not run, state exactly what remains pending;
do not claim that the affected behavior is verified.
