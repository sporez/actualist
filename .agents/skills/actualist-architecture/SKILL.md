---
name: actualist-architecture
description: Use when locating code, planning a change, tracing a feature across layers, deciding where new Actualist behavior belongs, or reviewing architectural ownership. Trigger for requests involving unfamiliar features, cross-layer work, data flow, repository structure, app navigation, local-first storage, sync, widgets, tests, or "where is" questions. This is a navigation map, not authorization to skip reading the complete destination files required by AGENTS.md.
---

# Actualist Architecture

Use this map to choose the first files to read. Do not begin with a repository-wide search. Once the likely owner is identified, read the complete destination file and its directly related view model, repository/store, domain helper, and tests as required by `AGENTS.md`.

## System shape

Actualist is a native SwiftUI, local-first Actual Budget client. The normal dependency direction is:

```text
SwiftUI view
  -> feature view model / coordinator / pure feature model
  -> repository protocol
  -> LocalFirstActualStore domain workflows and the current BudgetSession (orchestration and observable caches)
       -> BudgetDatabase (SQLite reads and atomic local writes)
       -> Actual sync/network clients (pull and opportunistic outbox flush)
```

App-wide session, settings, and routing coordination belongs in `AppState`; feature workflow state does not. SQLite holds the local budget. Reads render from the local store/database. Follow AGENTS.md → Local-First Backend for the write requirements: CRDT messages, SQLite, `actualist_outbox`, cache reloads, then an opportunistic flush. The existing Wallet link code refreshes caches through `WalletImportWorkflows.finishLocalChange` with `flushes: false`.

Build settings that affect where code runs: the app target sets no default actor isolation and does not enable `SWIFT_APPROACHABLE_CONCURRENCY` (it is set only on the UI-test target; see `project.pbxproj`). A plain `nonisolated async` function therefore already runs off the caller's actor. Heavy helpers still say `@concurrent` (for example `BudgetDatabase.open` and the file import pipeline) to make that intent explicit; `MainActor` isolation is always written out.

## Target and directory map

| Path | Ownership |
| --- | --- |
| `Actualist/App/` | App entry point, session lifecycle, background work, launch coordination, app-wide sync status, notifications, and tab identity. |
| `Actualist/Features/` | User-facing screens, feature view models, focused coordinators, presentation models, and feature-local pure logic. |
| `Actualist/Repositories/` | Dependency-injection protocols and domain/display models consumed by features. These are protocols, not concrete repository implementations. |
| `Actualist/LocalFirst/` | `LocalFirstActualStore`, local-first orchestration, cached snapshots, CRDT mutation construction, sync, import, and the `<Domain>Workflows` collaborators that conform to the repository protocols. |
| `Actualist/LocalFirst/Database/` | `BudgetDatabase` actor, GRDB/SQLite reads, schema compatibility, calculations close to stored data, and atomic write/outbox transactions. |
| `Actualist/LocalFirst/Network/` | Actual server clients for sync, registration and bank routes, plus the SimpleFIN Bridge client. |
| `Actualist/LocalFirst/Sync/` | Sync transport abstraction, CRDT message builder, merkle trie, timestamps, and the reserved-dataset policy. |
| `Actualist/LocalFirst/ActionLog/` | Undoable budget action models and inverse construction. |
| `Actualist/Shared/` | Cross-feature value types and pure helpers such as money, bank-sync reconciliation, wallet mapping, rule projection, and notes. |
| `Actualist/Models/` | App-wide domain models shared by multiple ownership areas. |
| `Actualist/Persistence/` | App preferences and settings persistence, not imported budget data. |
| `Actualist/Security/` | Keychain, OpenID authentication, custom HTTP headers, and transport-security checks. |
| `Actualist/DesignSystem/` | Theme, palette, glass surfaces, and small presentation utilities. |
| `Actualist/Resources/` | Bundled demo budgets (`DemoBudget.zip`, `TrackingDemoBudget.zip`). |
| `Actualist/Widgets/` | App-side widget snapshot construction/storage, widget deep-link values, shared widget models, and publication coordination. The app-wide deep-link router is `Actualist/App/AppDeepLinkRouter.swift`. |
| `ActualistWidget/` | Widget extension entry points, timeline providers, configuration intents, and widget views. |
| `Actualist/Watch/` | The contract between the phone and watch apps (state, requests, message codec, entry draft, outbox, client) and the phone's side of the connection. |
| `ActualistWatch/` | The watchOS app: pages, logging flow, theme and its WatchConnectivity link. |
| `ActualistWatchWidgets/` | Watch complications and the Log Transaction control. |
| `ActualistTests/` | Unit/integration tests and synthetic SQLite/Actual-core fixtures. Tests are flat and named after the production type or workflow. |
| `ActualistUITests/` | End-to-end UI regressions grouped by visible surface. |
| `scripts/` | Mechanical checks, simulator runner, focused test runner, parity tools, demo generation, release tooling, and `scripts/lab/` (create, reset, list and download test budgets on a disposable Actual server through upstream's own client; see its README). |
| `config/` | Parity domain map, oracle pin and known-divergence registry (`config/parity/`), TestFlight note topics (`config/testflight/`), the Dev build's entitlements (`config/dev/`), and the UI-test Info.plist (`config/testing/`). `config/structure/` holds ownership, test and size checks. |
| `docs/` | Public development guide. |

The app, unit-test, UI-test, widget and watch directories are Xcode file-system synchronized groups. New Swift files under existing synchronized roots compile automatically, except explicitly excluded resources. The widget target also compiles a curated set of shared files from `Actualist/Widgets/`, `Actualist/DesignSystem/`, and `Actualist/Shared/` (currently `AppInstallationIdentity.swift`); inspect `Actualist.xcodeproj/project.pbxproj` when changing that cross-target boundary.

## App shell and lifecycle

Start here for launch, session, routing, background refresh, or app-wide state:

- `Actualist/App/ActualistApp.swift` — app entry, dependency construction, scene setup, and environment injection.
- `Actualist/App/AppState.swift` — app-wide session/setup state and lifecycle coordination only. Its extensions are `AppState+Repositories` (repository injection), `+Settings`, and `+BackgroundAlerts`.
- `Actualist/App/AppSessionRecovery.swift` — credential-availability state, cached-budget launch restoration, budget discovery/selection recovery, and stale-session identity; never caches credential bytes.
- `Actualist/App/AppStateModels.swift` — small app-state enums/value types.
- `Actualist/App/AppSyncCoordinator.swift` — foreground sync coordination and status publication.
- `Actualist/App/SyncResetCoordinator.swift` — when the Sync Was Reset alert is due and the one download path (Download Again and Settings → Reimport Budget). `Features/Root/SyncResetHost.swift` shows it on the root shell and the Settings cover once `PresentedScreens` reports a free screen.
- `Actualist/App/BackgroundTransactionWorkflow.swift`, `BackgroundTransactionRefreshRunner.swift`, and `BackgroundRefreshTaskDriver.swift` — background transaction/bank work and the BGTask driver. `NewTransactionNotificationCoordinator.swift` owns new-transaction notifications.
- `Actualist/App/LaunchWarmup.swift` and `LaunchInstrumentation.swift` — post-open warmup and launch measurements. Store cache warming is `BudgetLaunchWorkflows` (`LocalFirst/BudgetLaunchWorkflows.swift`, the store's `budgetLaunch`), not more work in `AppState`.
- `Actualist/App/AppTab.swift` — native tab identity. `BudgetCalendarCoordinator.swift` owns local month-boundary invalidation. `SpringboardQuickActionCoordinator.swift` owns home-screen quick actions.
- `Actualist/Features/Root/RootView.swift` — setup-to-main-shell boundary. `CredentialRecoveryView.swift` is the credential-recovery surface.
- `Actualist/Features/Root/MainTabView.swift` — compact native tab shell: Budget, Spending, Accounts, and Reports. Settings is not a tab; it opens from the Budget screen's gear menu through `AppRouteCoordinator`.
- `Actualist/Features/Root/AdaptiveRootShell.swift` — adaptive/iPad shell.
- `Actualist/Features/Root/AdaptiveBudgetSession.swift` — retained Budget presentation session across shell changes.
- `Actualist/Features/Root/RootTransactionEditorPresenter.swift` — shell-owned transaction editor presentation, including shortcut and quick-action entry. The editor screens themselves stay in Transactions.
- `Actualist/Features/Shortcuts/Routing/AppRouteCoordinator.swift` and `AppRoute.swift` — app routes and external/deep-link navigation.

For the `AppState` boundary follow `AGENTS.md` → State And Data Ownership.

## Feature routing table

### Budget

- Screen composition: `Actualist/Features/Budget/BudgetView.swift`, `BudgetWorkspaceView.swift`, `BudgetCompactMonthContent.swift`, and `BudgetRows.swift`.
- State and derived display logic: `BudgetViewModel.swift`, `BudgetViewportModel.swift`, and nearby `*Presentation.swift`, `*Policy.swift`, and draft-model files.
- Month navigation and layout: `BudgetMonthSwipeModifier.swift`, `BudgetAssignmentViewport.swift`, `BudgetAssignmentScrollPresentation.swift`, and viewport/layout helpers.
- Assignment uses `BudgetAssignmentWorkflow`. Move Money uses `BudgetMoveMoneyWorkflow` and `BudgetMoveMoneyView`. Both write through `BudgetRepositoryProtocol` and `BudgetWorkflows`.
- Category create/rename/reorder/delete/visibility: `BudgetCategory*Workflow.swift` and the category sheets. Store writes are `CategoryLifecycleWorkflows.swift`; SQLite is `CategorySQL` and `CategoryDeletionSQL` in `LocalFirst/Database/`.
- Hold for next month: `BudgetHoldViewModel.swift` and `BudgetHoldSheet.swift` own the shared compact/wide review workflow. `BudgetHoldSQL` owns the stored hold calculation, the hold review and its writes; `HoldWorkflows` (the store's `holds`, conforming to `BudgetHoldRepositoryProtocol`) owns persistence.
- Uncategorized flow: `UncategorizedTransactionsView.swift` and its view model/coordinator siblings.
- Backend reads/writes: `BudgetWorkflows.swift`, `LocalFirstActualStore+Reads.swift` (budget month reads), `HistoryWorkflows.swift`; `BudgetMonthSQL` (month and snapshot reads, envelope availability, carry-in, available months), `BudgetCategoryValueSQL` (category values, budgets and spending over time), `BudgetCategoryGoalSQL` (the stored template goal of each category month), `BudgetAssignmentSQL` (assign, move money), `BudgetCarryoverSQL` (the months and cells a rollover toggle writes), `BudgetRowSQL` (budget row ids and the shared row write), `BudgetCurrencySQL`, and the `ActionLog*SQL` types.
- Available pill tone: `BudgetGoalFundingStatus` (`Shared/`) is Actual's balance coloring, by sign or by the stored goal `BudgetCategoryGoalSQL` reads with the month. `BudgetSecondValuePresentation` maps it for the compact rows and the wide grid (`BudgetAmountPill`); `WidgetSnapshotBuilder` stores it per category for the Category Balances widget.

### Transactions and spending

- Spending tab: `SpendingTransactionsView.swift`, hosted by `MainTabView` and `AdaptiveRootShell`. It is not a separate feature directory. `SpendingVisit` retains visit state across shell changes. `NotificationTransactionVisit` coordinates alert review and highlights. A visit keeps its filters while another screen shows. `SpendingDefaultFilter` applies the device's default saved filter as a visit first opens and restores it on request. `SpendingHiddenNewTransactions` counts the new transactions the filters hide and marks them seen on request.
- Filters of Spending and account registers, one at a time: `TransactionFilterSelection` is the state, changed through `AccountTransactionsViewModel.changeFilters`. `TransactionFilterReplacement` asks before unsaved conditions are replaced. More Filters and the saved filter editor share `TransactionFilterWorkflow` (drafts in `TransactionFilterConditionDraft`) and `TransactionFilterSheet`. Saved filters: `SavedTransactionFiltersView` and `SavedTransactionFiltersCoordinator` → `SavedFilterWorkflows` (`store.savedFilters`) → `SavedFilterSQL`. `DeletedSavedFilterCleanup` follows deletions. `SavedFilterCondition` keeps each condition's stored JSON with its query.
- Filter conditions as SQL: `TransactionConditionSQL`, with `ActualTextFieldSQL` for the fields a text value can name. `ActualNameMatcher`, `ActualTagMatcher`, `ActualRegularExpression` and `ActualTextOperand` (`Shared/`) hold Actual's text rules. `CategoryGroupSQL` reads the categories and groups the editor offers, through `store.categoryLifecycle`.
- Account feed and summaries: `AccountTransactionsView.swift`, `AccountTransactionsViewModel.swift`, `AccountTransactionFeedProjection.swift`, and presentation siblings.
- Cached feed reads: `TransactionWorkflows.swift` (`store.transactions`), with typed keys from `TransactionFeedCacheKey.swift` and one `TransactionFeedCacheWorkflows` collaborator. Do not add a second feed cache in the view model.
- Editor UI/state: `TransactionEditorView.swift`, `TransactionEditorViewModel.swift`, `TransactionEditorSession.swift`. Shell presentation is `RootTransactionEditorPresenter.swift`.
- Submission and guarded mutation: `TransactionEditorSubmissionCoordinator.swift`, `TransactionEditorMutationCoordinator.swift`, and reconciled-mutation presentation files.
- Protocol/model seam: `Actualist/Repositories/TransactionRepository.swift` and `TransactionModels.swift`.
- Store writes: `TransactionWorkflows.swift` (`store.transactions`), which also holds the editor reads. Reconciled-row review and unlock use `store.reconciliation`; Wallet import uses `store.walletImport` (`WalletImportWorkflows`). `CategorizeSelection` validates the rows and builds the History descriptor. `TransactionWorkflows.categorizeTransactionAndRefresh` requests category learning. `categorizeTransactionsAndRefresh` never does, even for one row. `CategoryLearningSQL` decides whether any rule changes.
- Database reads/writes: `TransactionReadSQL` (reads, pages, uncategorized rows) and `TransactionQuerySQL` (the structured query, drilldowns and the CSV snapshot) in `LocalFirst/Database/`, `TransactionCreationSQL` (create, payee resolution, the posting graph), `TransactionEditSQL` (update, categorize, delete), `SplitFamilySQL` (split families: create, update, delete, load, persist), `SplitRepairSQL` and `TransferSQL` (transfer lookups and the paired-leg messages). `TransferRulePreviewSQL.preview` owns destination-rule metadata for new legs. See `AGENTS.md` → Canonical Owners for the applicable paths.
- Split-family invariants: `Actualist/LocalFirst/SplitTransactionFamily.swift`.
- Full Page screenshots of Spending and account registers: `RegisterScreenshotCoordinator.swift` (the window's system screenshot delegate, connected by `ActualistSceneDelegate`, and the eligibility checks) and `RegisterScreenshotPage.swift` (the PDF drawing).
- Sharing a transaction: link format and parsing in `Actualist/Shared/SharedTransactionLink.swift`, routed by `Actualist/App/AppDeepLinkRouter.swift`; opening a link (local lookup, one sync and retry for a missing row, messages) in `SharedTransactionLinkResolver.swift` over `TransactionWorkflows.sharedTransactionLookup(budgetID:id:)` → `TransactionReadSQL.sharedTransactionLookup(id:in:)`; the card in `TransactionShareContent.swift`; and `TransactionShareSheet.swift`, the app's one UIKit view (see `AGENTS.md`).

### Accounts and reconciliation

- Account list: `Actualist/Features/Accounts/AccountsView.swift`, `AccountsViewModel.swift`, and `AccountListLayout.swift`.
- Add/group editing: `AddAccountSheet.swift`, `AddAccountViewModel.swift`, `AccountGroupEditorSheet.swift`, `AccountWorkflows` (`LocalFirst/AccountWorkflows.swift`, the store's `accounts`: account reads, create and the group writes), and `AccountGroupSQL` (group reads and writes; `BudgetDatabase+AccountGroupCompatibility.swift` is the open-time compatibility pass). Account reads and new-account messages are `AccountSQL`. `BudgetSession.accounts` (`AccountCacheState`) holds the two lists.
- Rename/close/reopen/delete: `AccountLifecycleCoordinator.swift` and `AccountLifecycle*` presentation siblings; `Repositories/AccountLifecycleRepository.swift`; `AccountLifecycleWorkflows` (`LocalFirst/AccountLifecycleWorkflows.swift`, the store's `accountLifecycle`); `AccountLifecycleReviewSQL` (the review a lifecycle action shows and revalidates, with its schedule facts) and `AccountLifecycleCommitSQL` (the close, delete, rename and reopen commits). `AccountForceDeleteSQL.targets`, `blocker` and `messages` own deletion with transactions. `AccountLifecycleWorkflows.unlinkBeforeClose` handles reviewed unlink before the account action and attempts to remove an unused GoCardless requisition.
- Reconciliation workflow: `AccountReconciliationCoordinator.swift`, `AccountReconciliationModels.swift`, `AccountReconciliationPresentation.swift`, and `AccountReconciliationViews.swift`.
- Backend: `ReconciliationWorkflows` (`LocalFirst/ReconciliationWorkflows.swift`, the store's `reconciliation`: snapshot, adjustment, finish, exit, reconciled-row review and unlock); `ReconciliationSQL` (the reconciliation snapshot, adjustment, finish, exit and unlock) and `ReconciledMutationReviewSQL` (the reconciled-row review a transaction write revalidates) in `LocalFirst/Database/`.
- Protocol seams: `Actualist/Repositories/AccountRepository.swift` and `Actualist/Repositories/AccountReconciliationRepository.swift`.

### Bank Sync and Wallet import

- Screen/review state: `Actualist/Features/BankSync/BankSyncView.swift`, `BankSyncViewModel.swift`, and review/account sheets. `BankSyncResultSource.line` and `BankSyncPrivacyProjection` prepare remote and Wallet results.
- Planning: `BankSyncPlanWorkflows` (`Actualist/LocalFirst/BankSyncPlanWorkflows.swift`, the store's `bankSyncPlans`).
- Apply/orchestration: `BankSyncWorkflows` (the store's `bankSync`: account rows, link and unlink, apply, background run) and `BankSyncPlanWorkflows` (`bankSyncPlans`: download and plan). `SimpleFINWorkflows` (`simpleFIN`) owns SimpleFIN capability, remote accounts and the device key; `EnableBankingWorkflows` (`enableBanking`) owns its server capability and downloads.
- Provider clients: `ActualServerSimpleFINClient`, `ActualServerEnableBankingClient` and `ActualServerGoCardlessClient` (requisition removal only) post through `ActualServerBankSyncPost`. `SimpleFINBridgeClient` uses the bridge directly. `SimpleFINServerConversion` turns a SimpleFIN Bridge answer into what Actual's server sends; both are read by `SimpleFINDownloadDecoder`.
- Pure reconciliation/mapping: `Actualist/Shared/BankSyncReconciler.swift`, `BankSyncFieldMapping.swift`, `BankSyncSupport.swift`, and `WalletTransactionMapping.swift`.
- Atomic persistence: the stateless `BankSyncLinkSQL` (link schema, banks, link and unlink, linked-account settings), `BankSyncMatchSQL` (match-window rows and matched-row updates, shared with file imports) and `BankSyncRunSQL` (the commit entry, completion and opening-balance messages, and the device-local last run) in `Actualist/LocalFirst/Database/`.
- Wallet import UI: `Actualist/Features/Settings/WalletImportSettingsSection.swift`, `WalletImportCoordinator.swift`, and `WalletImportAccountSheet.swift`. The coordinator requests access through WalletImportRepositoryProtocol. WalletImportWorkflows owns the FinanceKit client, device-local links (WalletLinkSQL) and the shared import path.

### Schedules

- UI and workflow state: `Actualist/Features/Schedules/` (`SchedulesView`/`SchedulesViewModel`, `ScheduleDetailView`, `ScheduleEditorDraft`, `ScheduleManagementCoordinator`, `SchedulePostingCoordinator` and the posting review).
- Protocol seams: `ScheduleRepository.swift`, `ScheduleMutationRepository.swift`, `SchedulePostingRepository.swift`, and `TransactionScheduleConversionRepository.swift`.
- Backend: see Schedules under Data-flow traces.

### Templates

- UI and workflow state: `Actualist/Features/Templates/` (`BudgetTemplatesBrowser*`, `BudgetTemplateEditor*`, apply-preview, confirmation, draft, input, and validation types).
- Store seam: `Actualist/LocalFirst/TemplateWorkflows.swift` and `BudgetTemplatePreview.swift`.
- Database/engine: `Actualist/LocalFirst/Database/BudgetTemplate*`, `BudgetTemplateEngine*`, and the stateless SQL types `TemplateInputSQL` (engine inputs and spending history), `TemplateScheduleInputSQL` (schedule forecast inputs), `TemplateCategorySQL` (template categories, their order and note-managed templates), `TemplatePreviewSQL` (preview, dry run and the review revision a commit revalidates), `TemplateApplySQL` and `TemplateAuthoringSQL` (editor and browser snapshots and template writes).
- Template calendar/schedules: `BudgetTemplateCalendar.swift`, schedule recurrence, and engine schedule files.

### Rules and payees

- Settings UI: `BudgetRulesView.swift` and `PayeeRulesView.swift` for the lists, `RuleEditorView.swift` for editing, and `PayeesView.swift` for payees.
- Protocol/display seam: `Actualist/Repositories/RuleRepository.swift`, `RulePresentation.swift`, and `PayeeRepository.swift`.
- Store seam: `RuleWorkflows` (`LocalFirst/RuleWorkflows.swift`, the store's `rules`), the sole production conformer to `RuleRepositoryProtocol`. It reads and publishes through `BudgetSession.rules` (`RuleCacheState`). The newest successful read wins within that opening, even when a newer attempt failed.
- Payee persistence: the stateless `PayeeSQL` (the payee reads other domains use: the picker list with its recent-payee order, review row names, the payee a gesture settles on at commit, and the shared loader for `payee_mapping` rows and targets) and `PayeeManagementSQL` (the Payees screen's snapshot and its create, rename, merge, delete and setting edits) in `Actualist/LocalFirst/Database/`. `PayeeRepositoryProtocol` is conformed by `PayeeWorkflows` (`LocalFirst/PayeeWorkflows.swift`, the store's `payees`); the snapshot belongs to `BudgetSession.payees` (`PayeeCacheState`). Payee undo runs through `HistoryWorkflows`; `PayeeActionLogSQL` records the cells an action wrote and restores them.
- Evaluation/persistence: the stateless `RuleSQL` (rule rows: editor options, reads, writes and payee-mapping resolution), `CategoryLearningSQL` (payee category learning, run inside the write transaction by `ActionLogSQL.finishActionLogCommit`), `RulePreviewSQL` (rule previews for drafts, matching transactions and the evaluation metadata) and `RuleBalanceOfSQL` (the BALANCE_OF prefetch) in `Actualist/LocalFirst/Database/`, plus `RuleCandidateIndex.swift`, `RuleScheduleIndex.swift`, `RuleRecurrenceDateMatcher.swift`, `RuleConditionEvaluator.swift`, `RuleFormulaEvaluator.swift`, `RuleSplitActionExecutor.swift`, `RuleRanking.swift`, and schedule helpers.
- Shared post-rule projection: `Actualist/Shared/TransactionRulePreviewProjection.swift`.

### Settings and onboarding

- Settings directory and pages: `Actualist/Features/Settings/`.
- Connection/budget data settings: `BudgetDataSettingsView.swift` and focused settings view models/coordinators nearby.
- Diagnostics: `DiagnosticReport.swift` and `SettingsDeveloperDiagnostics.swift`. In Debug and Dev builds, `NewMarkerPicker.swift` and `NewMarkerPickerModel.swift` make chosen transactions new again, to test the markers and the badge.
- Onboarding: `Actualist/Features/Onboarding/OnboardingView.swift` and `OnboardingViewModel.swift`.
- Connection/session implementation: `LocalFirstActualStore+Connection.swift`, `BudgetFileManager.swift`, `AppSettingsStore.swift`, and `Actualist/Security/`.

### Reports, history, notes, and shortcuts

- Reports: `Actualist/Features/Reports/` (`ReportsView`, the `ReportExplorer*` explorer, and transaction drilldown), `ReportsRepository.swift`, `ReportWorkflows` (`LocalFirst/ReportWorkflows.swift`, the store's `reports`, which implements that protocol; `BudgetSession.reports` holds the dashboards), and in `LocalFirst/Database/` the stateless `ReportInputSQL` (the rows both reports read: activity days, budgeted expenses, transfer legs and the filter catalog), `ReportDashboardSQL` (the dashboard cards and the widget's net worth) and `ReportExplorerSQL` (explorer snapshots and the transaction request its filters build), with `ReportArithmetic.swift` and `ReportTransferAlignment.swift`. `RememberedReportFilters` keeps one report's filters on this device, in `AppSettings`.
- History/undo: `Actualist/Features/History/`, `LocalFirst/HistoryWorkflows.swift`, `LocalFirst/ActionLog/` (the pure undo engine and action models), and in `LocalFirst/Database/` the stateless `ActionLogSQL` (recording, and budget undo evaluation, preview and messages), `ActionLogStorageSQL` (the local `actualist_action_log` table), `TemplateActionLogSQL` (Apply Templates facts and the cells its undo writes back), `TransactionActionLogSQL` and `TransactionCommandActionLogSQL`. The undo commit (`commitActionUndo`), the second session write fence, stays on the actor in `+LocalCommit`; `commitUserAction` is in `+UserActionPlan`.
- Entity notes: `Actualist/Features/Notes/`, `EntityNotesRepository.swift`, `EntityNoteWorkflows` (`LocalFirst/EntityNoteWorkflows.swift`, the store's `entityNotes`, which implements that protocol), and `Database/EntityNoteSQL.swift`.
- App Intents/Shortcuts: `Actualist/Features/Shortcuts/Intents/` for OS-facing intents, `Commands/` for parsed command values, `Entities/` for AppEntity models, and `ShortcutsBudgetSession*` for local budget access.

### Apple Watch

- The phone holds the only database. It sends a display-only `WatchBudgetState` (text, tones and ratios, never minor units, because `Int` is 32 bits on older watches) and applies `WatchTransactionRequest`s. All channels use `WatchMessage`.
- Phone side: `WatchSyncCoordinator` (when and what to send, answers to the watch) over `PhoneWatchLink`, `WatchStateBuilder` (widget snapshot plus the watch source to state), `WatchSourceWorkflows` (`store.watchSource`) and `WatchTransactionReceiver` (a request through the Shortcuts write path; the request ID is the transaction ID, so a repeat writes nothing).
- Watch side: `WatchClient` keeps the state and the outbox and delivers through `WatchPhoneLinking` (`WatchSessionLink`). `LogModel` drives one entry. `WatchFileStore` shares the state with the complications.
- Shared files are compiled into the watch targets by reference in `Actualist.xcodeproj/project.pbxproj`. Everything under `Actualist/Watch/` also compiles into the phone app, where `ActualistTests` covers it.

### Widgets

- App-side publication: `Actualist/Widgets/WidgetSnapshotCoordinator.swift`, `WidgetSourceWorkflows` (`LocalFirst/WidgetSourceWorkflows.swift`, the store's `widgetSource`, with `WidgetBudgetSource`), snapshot builders/models/store, widget deep-link values (routed by `Actualist/App/AppDeepLinkRouter.swift`), theme, and quick-action definitions.
- Extension UI/timelines: `ActualistWidget/`.
- Category balance tone: computed app-side in `WidgetSnapshotBuilder` and stored as `WidgetCategorySnapshot.balanceTone` (the extension does not compile `BudgetGoalFundingStatus`); a field change bumps `WidgetSnapshot.currentSchemaVersion`.
- Shared target membership: curated in `Actualist.xcodeproj/project.pbxproj`; do not assume every app-side widget file is compiled into the extension.

## Local-first backend map

### Store facade

`LocalFirstActualStore.session` holds one `BudgetSession` per open. The store
publishes the database, generation, file and budget identity, node, opening
clock, encryption context and demo status together. Reopening a file replaces
the session even when its budget ID stays the same. A refresh keeps it.
The store owns the generation counter and the ticket that guards reimport
while no database is open. It can bind the server URL after a cached open.
Keep repository instances stable. Resolve the database for each operation.
Use `requireSyncSession`
or `ownsSyncSession` with the captured generation before publishing late work.
Each opening constructs its own observable `BudgetSyncState` with the lane,
initial status (including a restored sync block) and pending-count ordering.
Closing retires the write fence and lane synchronously. The store exposes
neither a lane nor status when closed. Keep its generation monotonic across
opens and closes so delayed client configuration and invalidation are ignored.
Each opening also owns `CacheRefreshState`. Keep the pending change, serial
gate and read publication revision together. Release the captured gate even
on failure. The screen revisions on `CacheCoherenceWorkflows` keep increasing
across openings so retained screens detect replacement.
Each opening constructs observable `RuleCacheState` and `SavedFilterCacheState`
for Rules and saved filters. Each orders its own successful reads. The stable
`SavedFilterWorkflows` reads `BudgetSession.savedFilters`, keeping an unavailable
result distinct from an unread or empty list.
`BudgetSession.history` owns observable `HistoryDiagnosticState`. Launch warmup
and cache refresh publish through `HistoryWorkflows`, which orders successful
reads together. A failed warmup preserves the snapshot. A failed refresh
falls back to an empty snapshot.
`BudgetSession.payees` owns observable `PayeeCacheState`. `PayeeWorkflows`
uses the same `CacheReadOrder` for launch warmup, screen reads and refresh
after a change. Successful reads advance publication order. Explicit eviction
also fences outstanding reads (`PayeeWorkflows.invalidateCaches`).
`BudgetSession.accounts` owns observable `AccountCacheState`. `AccountWorkflows`
uses an independent `CacheReadOrder` for displays and for groups. Its optional
`cachedAccountDisplays` preserves the distinction between unread and empty
for background sync and diagnostics.
`BudgetSession.bankSync` owns `BankSyncRequestState`. Each account's newest
download UUID supersedes earlier reviews in this opening.
`BankSyncRequestState.firstSyncLegIDsByAccount` tracks transfer legs created
for a first sync in this run. Given that set, `BankSyncRunSQL.commitBankSyncMessages`
refuses other live rows in that account dated through today. Provider support
stays with the connection. Active Wallet imports belong to the opening's link cache.
`BudgetSession.walletLinks` owns observable `WalletLinkCacheState`. `WalletImportWorkflows`
orders launch warmup and cache refresh reads of the scoped links and currency
independently of account displays. Wallet writes report `actualist_wallet_links`
through the durable tail, with flushing disabled for local-only changes.
`AccountsViewModel` resolves `WalletLink.health` outside its layout memo and gives
a remote feed precedence. Bank Sync shows the same Wallet health via
`WalletImportCoordinator.rows`.
`BudgetSession.schedules` owns observable `ScheduleCacheState`.
The latest started schedule read wins, even if it fails. The posting gate,
refusals and skipped-rule notice belong to that opening.
`BudgetSession.templateBrowser` owns observable `TemplateBrowserCacheState`.
`TemplateWorkflows` orders browser reads with `CacheReadOrder` and the shared
publication revision. It overlays the selected month on the SQL snapshot.
`BudgetSession.reports` owns observable `ReportCacheState`.
`ReportWorkflows` keeps an independent `CacheReadOrder` per `ReportDateRange`
and clears it with the dashboard snapshots. Explorer and drilldown reads stay uncached.
`BudgetSession.budgetMonth` owns observable `BudgetMonthCacheState`.
`BudgetWorkflows` orders successful list reads separately from selections.
`BudgetWorkflows.reloadAfterSave` runs the attached tail for changes and reads
the requested month without moving the selection. Nil means the save succeeded
with refresh pending. Only the issuing opening may retry the read.
Currency follows the loaded month. The opening's read generation invalidates
multi-stage financial and widget reads when a change refreshes the month.
`BudgetSession.launch` holds the opening's `BudgetLaunchState` with the immutable
file handle, context and written revision. `BudgetLaunchWorkflows` seeds the
month before publication. Sidecar repairs and writes run on the database actor
under its write fence. `BudgetFileManager` owns the files and shared lock.
A direct cache read observes both the store's current session and
that session's values. The store keeps its workflow collaborators across
openings as the only production repository conformers.

`Actualist/LocalFirst/LocalFirstActualStore.swift` defines the observable store: session state, owned dependencies and the declarations of its `<Domain>Workflows` collaborators. The few remaining extensions are infrastructure; domains live in the collaborators:

- `+Connection` — authenticate, select/open/import/reset budget sessions. The database is built off the main actor with `BudgetDatabase.open` (`@concurrent`); `init` stays for tests and records main-thread construction in DEBUG.
- `+Sync`, `+SyncQuarantine` — pull/apply/flush through the session's `ServerSyncLane`, quarantine diagnostics. Endpoint failover lives in `LocalFirstActualStore.swift`.
- `+Reads` — cached month and currency access, selection forwarding, nonselecting financial reads and budget alerts.
- `TransactionWorkflows` (`LocalFirst/TransactionWorkflows.swift`, the store's `transactions`) — the transaction repository and account/Spending cache registry owner. It constructs typed feed keys and handles transaction writes and editor reads.
- `TransactionFeedCacheWorkflows` (`LocalFirst/TransactionFeedCacheWorkflows.swift`, the store's `transactionFeedCache`) — reads and publishes through `BudgetSession.transactionFeeds` (`TransactionFeedCacheState`). The latest started ticket wins for each account or Spending query. A bulk refresh reserves all tickets and retries the whole set on supersession. Search stays uncached. Category and uncategorized reads use the shared publication revision. `BudgetWorkflows` requests their replacement before refreshing the selected month.
- `BudgetLaunchWorkflows` — the launch snapshot and store-side cache warming after open.
- `+CommitTail` — the shared post-commit tail for local CRDT writes.
- `CacheCoherenceWorkflows` (`LocalFirst/CacheCoherenceWorkflows.swift`, the store's `cacheCoherence`) — the one path from a change to the caches: `apply` refreshes or clears each cache that reads a table the change touched, owner by owner (`BudgetCacheOwner`), in the order of `BudgetCache`. A new cache registers its tables there; never add a reload scope. It is `@Observable`: after each refresh it publishes the change in `revisions` (`BudgetChangeRevisions`, a revision per cache of the open budget), and opening a session publishes the whole budget. Screens read it through `AppState.dataRevision(of:)` and decide with a `BudgetChangeCursor` in their view model; there is no hand-placed screen signal.
- `TransactionCommandWorkflows` (`LocalFirst/TransactionCommandWorkflows.swift`, the store's `transactionCommands`: batch, duplicate and merge review and commit, plus split repair), `TransactionCSVWorkflows` (the store's `transactionCSV`: CSV export and transaction file imports), `PendingTransactionWorkflows` (the store's `pendingTransactions`: new-transaction alert rows, conforming to `BackgroundPendingTransactionPersisting`, over `PendingNewTransactionSQL`) — transaction-list actions, file imports and CSV export.
- `ScheduleWorkflows` (`LocalFirst/ScheduleWorkflows.swift`, the store's `schedules`) — schedule reads, edits, conversion from a transaction, manual and automatic posting.
- `ImportReconcileSteps` (`LocalFirst/ImportReconcileSteps.swift`, the shared reconcile and write steps) — imported transaction flows (Bank Sync is `BankSyncWorkflows` and `BankSyncPlanWorkflows`).
- `PortableBudgetWorkflows` (`LocalFirst/PortableBudgetWorkflows.swift`, the store's `portableBudgets`) — ZIP export and import, server registration, and New Budget.
- `AccountWorkflows` (`LocalFirst/AccountWorkflows.swift`, the store's `accounts`) — account reads, account creation and account groups.
- `ServerSyncLane.swift` — the one serialized flush/pull lane per budget session (flush flag, queued waiters, scheduled flush task, status tickets). `closeOpenBudget()` invalidates it before the next opening constructs a fresh lane, so a late finisher releases its own dead lane.
- `ServerEndpointHealth.swift` — endpoint health cache.
- `StoreTestSeams.swift` — every optional test hook, in one `#if DEBUG` type behind `store.seams`. Release builds contain no hook property, type or awaited call site. Add new hooks here, never as store properties.
- `DemoMode/` — offline bundled-budget session; `DemoBudgetWorkflows` (the store's `demoBudget`) installs and opens it. Bundled files are `Actualist/Resources/DemoBudget.zip` and `TrackingDemoBudget.zip`.

When adding a store operation, add it to the domain's `<Domain>Workflows` collaborator, or create one for a new domain with its own repository protocol. Never add a domain member to `LocalFirstActualStore` in any file, make the store conform to a repository protocol, or add a `+X.swift` file (`AGENTS.md`, Domain Ownership And Central Types).

Repositories are per domain, not one facade. The store's collaborators implement the protocols, never the store. Protocol -> collaborator (store property):

- `BudgetRepositoryProtocol` -> `BudgetWorkflows` (`budget`); `BudgetHoldRepositoryProtocol` -> `HoldWorkflows` (`holds`); `BudgetCategoryLifecycleRepositoryProtocol` -> `CategoryLifecycleWorkflows` (`categoryLifecycle`); `BudgetTemplateRepositoryProtocol` -> `TemplateWorkflows` (`templates`); `BudgetHistoryRepositoryProtocol` -> `HistoryWorkflows` (`history`).
- `TransactionRepositoryProtocol` -> `TransactionWorkflows` (`transactions`); the batch, duplicate, merge and split repair protocols -> `TransactionCommandWorkflows` (`transactionCommands`); `TransactionCSVImportRepositoryProtocol` and `TransactionCSVExportRepositoryProtocol` -> `TransactionCSVWorkflows` (`transactionCSV`); `SavedTransactionFilterRepositoryProtocol` -> `SavedFilterWorkflows` (`savedFilters`).
- The schedule protocols (read, mutation, posting, conversion) -> `ScheduleWorkflows` (`schedules`).
- `AccountRepositoryProtocol` -> `AccountWorkflows` (`accounts`); `AccountLifecycleRepositoryProtocol` -> `AccountLifecycleWorkflows` (`accountLifecycle`); `AccountReconciliationRepositoryProtocol` -> `ReconciliationWorkflows` (`reconciliation`).
- `PayeeRepositoryProtocol` -> `PayeeWorkflows` (`payees`); `RuleRepositoryProtocol` -> `RuleWorkflows` (`rules`); `EntityNotesRepositoryProtocol` -> `EntityNoteWorkflows` (`entityNotes`); `ReportsRepositoryProtocol` -> `ReportWorkflows` (`reports`).

`BankSyncViewModel` receives `BankSyncRepositoryProtocol` (`bankSync`), `BankSyncRunRepositoryProtocol` (`bankSyncPlans`), `SimpleFINRepositoryProtocol` (`simpleFIN`), and `EnableBankingRepositoryProtocol` (`enableBanking`). It can also receive a `WalletImportCoordinator`. `WalletImportRepositoryProtocol` → `WalletImportWorkflows` (`walletImport`).

Settings → Budget & Data uses `SplitRepairSheet` and `SplitRepairViewModel.repair` → `SplitRepairRepositoryProtocol` → `TransactionCommandWorkflows` → `SplitRepairSQL`.

### Database

`BudgetDatabase` is an actor around one imported budget's GRDB `DatabaseQueue`. The actor is the single owner of the queue, clock, merkle state, and write fence; do not split it into several actors. Another `BudgetDatabase+X.swift` file does not count as an extraction, and no domain member is added to the actor in any file (`AGENTS.md`, Domain Ownership And Central Types). A domain's database logic is a stateless `enum <Concept>SQL` whose functions take `in database: isolated BudgetDatabase, db: Database` (last two parameters) and keep their helpers `private static`; the isolated parameter makes Swift prove the code runs on the actor inside the caller's transaction. Entry points that open their own read or write take `in database:` only, and the store awaits them directly (`try await ScheduleSQL.fetchSchedules(budgetID:today:in: database)`), so the actor gains no forwarding member. SQL that needs no cached schema takes the GRDB `Database` alone (`TransactionRowReader`, `SQLiteSchema`), and pure logic is static functions or initializers on value types (`TransactionSplitQueryExpressions(columns:tableAlias:)`). Examples: the Schedules types below, `TransactionImportSQL`, `SyncedPreferences`, `TransactionMergePlanner`, `RuleCandidateIndex`, `ReportArithmetic`.

File naming is the ownership index:

- `Budget*SQL`, `TransactionReadSQL`, `TransactionQuerySQL` — query families. Reports are the `Report*SQL` types (see Reports, history, notes, and shortcuts).
- `+Sync`, `+Merkle` — remote CRDT application and the merkle trie (see Sync and merkle below).
- `+LocalCommit`, `+UserActionPlan` — the write core (see Write trace).
- `TransactionCreationSQL`, `TransactionEditSQL` — transaction mutation families (splits are `SplitFamilySQL`).
- `CategorySQL` (category reads, create, rename, reorder and hide) and `CategoryDeletionSQL` (delete with the budget and mapping transfer) — category structure and hidden-category persistence; `EntityName` holds the name check those writes share.
- `+Schema`, `+SchemaValidation`, `+LocalMigrations`, `+CompatibilityMigrationIDs`, `+AccountGroupCompatibility`, `+MessagesTimestampIndex` — local/schema compatibility.
- `+UntrustedSanitization` — untrusted SQLite configuration, read-only cache validation and schema sanitization. See `SQLiteValueCoercion` for flexible cell decoding.
- `SyncedPreferences`, `BudgetCurrencySQL` and `BudgetModeSQL` own synced preferences, currency and budget mode. For payees see Rules and payees.
- `Account*SQL`, `TransferSQL` (payee and account lookups for transfers), `+AccountGroupCompatibility`, `BankSync*SQL`, `Reconcil*SQL`, `EntityNoteSQL` — account-side families.
- `Rule*SQL`, rule evaluator files, and schedule helpers — Actual rule semantics.
- `TemplateInputSQL`, `TemplateCategorySQL`, `TemplateAuthoringSQL`, `TemplatePreviewSQL`, `TemplateApplySQL` and `BudgetTemplate*` — template reads, authoring, preview, and apply engine.
- `ActionLog*SQL` — durable action history and undo inputs.
- For schedule reads, mutations, posting, conversion and linked rules, see Schedules under Data-flow traces.
- `PortableDatabaseSQL` (snapshot, validation, CRDT reset applied to an imported file) and `NewBudgetSeedSQL` (starter database) — portable ZIP content and New Budget seed.
- `TransactionBatchSQL` (batch review, commit and clear), `TransactionBatchDeleteSQL`, `TransactionBatchSnapshotSQL` (the row snapshots batch, duplicate, merge and undo share), `TransactionDuplicateSQL`, `TransactionMergeSQL`, `SavedFilterSQL` (saved filters), `TransactionCSVExportSQL` — list actions, structured queries and CSV export.
- `TransactionImportSQL.swift` — file-import checks inside the commit (stateless; takes `isolated BudgetDatabase` and the GRDB handle), plus the thin `commitTransactionCSVImport` entry point.
- `ReconciledMutationReviewSQL`, `ScheduleReviewSQL`, `AccountLifecycleReviewSQL`, `ImportedIDPreconditionSQL` (with the top-level `ImportedIDAbsence` and `MatchedRowsUnchanged` the commit takes), `TransactionCreationSQL.TransactionIDAbsence`, `PayeeSQL.settlePayeeCreation`, `ReviewWatermarkSQL` — review preconditions checked inside the commit transaction.
- `BudgetFileManager.swift` and `BudgetFileManager+PortableInstall.swift` — imported budget directories/files and cache-presence lifecycle.

Keep SQL and storage-version tolerance here. Keep feature screen state out.

### Network and sync

- `LocalFirst/Network/ActualServerSyncClient.swift` — normal Actual server sync HTTP protocol and rejection decoding.
- `LocalFirst/Sync/SyncClient.swift` — sync transport abstraction/types.
- `LocalFirst/Sync/MerkleTrie.swift`, `SyncTimestamp.swift`, `ActualSyncDatasetPolicy.swift` — Actual's merkle trie, hybrid logical clock timestamps, and the set of datasets that are stored but never applied.
- `LocalFirst/Sync/LocalFirstSyncMessageBuilder.swift` — compatible CRDT message construction.
- `LocalFirst/ActualBudgetCrypto.swift` — budget encryption operations.
- `LocalFirst/Generated/Sync.pb.swift` — generated protobuf; do not hand-edit.

Network clients transport/decode. They do not become a read source for screens.

## Data-flow traces

### Read

1. A feature view observes a focused view model.
2. The view model calls a repository protocol.
3. Production injection resolves that protocol to the store's `<Domain>Workflows` collaborator (for example `store.transactions`).
4. The store immediately exposes an owned cached snapshot when available.
5. The store reads `BudgetDatabase` for local truth and may refresh sync in the background.
6. Pulled CRDT messages are applied to SQLite; the store reloads affected caches; views update through observation.

### Write

1. A feature view emits intent only.
2. Its view model/coordinator validates workflow state and decides command values.
3. The repository call reaches the domain's `<Domain>Workflows` collaborator. A review-then-apply flow (reconciled rows, templates, holds, batch, merge, duplicate, bank link, imported IDs) first returns a review carrying the preconditions it was built from.
4. New writers build from live rows inside `BudgetDatabase.commitLocalPlan`, normally through `commitUserActionPlan` for a user gesture. A new writer should not build messages from a snapshot and commit them later. Where existing code commits pre-built drafts through `commitLocalSyncMessagesAndEnqueue`, the precondition it passes (for example `ImportedIDAbsence`) is what makes that safe; a pre-built commit without one can miss a remote edit made in between.
5. The core, `commitLocalPlan`, checks the session write fence once, then in one SQLite transaction: runs the caller's build and validation, including `validateLocalCommit` for reviewed actions, captures action-log facts, applies the CRDT cells, writes the merkle trie, enqueues `actualist_outbox`, and records pending new transactions. A failed precondition rolls back everything.
6. The fence is `invalidateSessionWrites()`, a non-blocking atomic flag. It refuses commits that have not started; a commit already inside its transaction finishes. A caller about to swap or delete the files awaits `quiesce()` after flipping it. `closeOpenBudget()` flips it.
7. After the commit the store finishes through `LocalFirstActualStore+CommitTail`. The tail rule: a write that has committed is never reported as cancelled or failed. User-repeatable writes (transaction create, update, delete and categorize, assign, Move Money, Holds, Wallet import) use the durable tail (`finishDurableCommit`: an unstructured task, so caller cancellation cannot interrupt the reload; the result is returned, or `refreshPending`). Idempotent last-write-wins writes (notes, category hide and rename, payee and rule edits, carryover, templates) use the attached tail, which returns an optional refresh error. Callers may translate failure to a nil snapshot or discard the error. Category lifecycle writes, including create and delete, use the attached tail through `BudgetWorkflows.reloadAfterSave`. Schedule advancement keeps its own background tail.
8. The tail passes the commit's `BudgetDataChange` to `cacheCoherence.apply`, which refreshes the caches that read a changed table, then opportunistically flushes through the sync lane; local success never depends on the network. Remote applies, History undo and the calendar day change reach the caches the same way, and screens that copy a changed cache refetch from the published revision.

Adapters over the core: `commitUserActionPlan` (user gestures; adds the action-log descriptor) and `commitLocalSyncMessagesAndEnqueue` (pre-built message drafts with optional preconditions). `commitActionUndo` has its own fenced transaction. New writers should reuse the core rather than open their own write transaction.

### Sync and merkle

- The pull path asks the server for messages since the local merkle trie diverges (`merkleDivergence`), applies them with `applyRemoteSyncMessagesTrackingInserts`, and updates the trie in the same transaction. `writeTrackingMerkle` stages inserts and persists the pruned trie atomically; the in-memory cache is replaced only after commit.
- An imported `messages_clock` is not trusted. `ensureMerkleTrieTrusted()` rebuilds the trie lazily, once per file, on the first merkle use rather than at open.
- An invalid timestamp rejects the batch. Reserved datasets are stored in `messages_crdt` without applying them. A value that fails decoding for an applicable cell is also stored without applying it. Only the latter adds a quarantined timestamp. `LocalFirstActualStore.recordQuarantinedSyncValues` reports the count and timestamp range without values.
- Sync pulls and flushes go through the session's `ServerSyncLane`, which serializes them in request order.

### Import, export and the CRDT reset

- Bank Sync, Wallet and transaction files share rule projection, `reconcileProjectedImport` and `importReconcileWrites` in `LocalFirst/ImportReconcileSteps.swift`. The `bank-sync-matching` parity domain replays this path. Bank Sync and Wallet use `ImportReconcileOptions.bankSync`. Files use `ImportSettings.reconcileOptions`, which starts with `.csv` and applies the merge and reimport choices.
- `Shared/TransactionCSVImportPipeline.swift` parses CSV and TSV and dispatches OFX/QFX, QIF and CAMT.053 XML to `ImportOFXParser`, `ImportQIFParser` and `ImportCAMTParser`. The `file-import` parity domain covers the format readers and mappings.
- All formats use `LocalFirst/TransactionCSVWorkflows.swift` for session checks, rule preview, matching and commit. `LocalFirst/TransactionImportEngine.swift` builds review outcomes and the write plan. `BudgetDatabase.commitTransactionCSVImport` calls `TransactionImportSQL.validateMatches` and checks imported-ID ownership with `ImportedIDPreconditionSQL` inside the commit.
- Portable ZIP export writes a temporary plaintext archive that is removed after the share (`PortableExportFiles`). Portable import validates and stages the archive (`PortableBudgetArchive`, `UntrustedZipExtractor`), clears its carried CRDT history with `PortableDatabaseSQL.resetSyncHistory` (the new server group starts empty, so a carried trie could never converge), installs it into a new directory, and registers it on the server. A budget downloaded or re-imported from a server keeps its `messages_crdt`.
- New Budget (`PortableBudgetWorkflows`, `NewBudgetSeedSQL`) seeds a starter schema and registers it the same way.

### Schedules

Six core schedule types live in `LocalFirst/Database/`: `ScheduleSQL` (list and detail reads, the rule schedule index, drafts resolved from a schedule), `ScheduleReviewSQL` (the mutation review revalidated by `ScheduleEditSQL`), `ScheduleEditSQL` (create, update, delete, skip, complete), `ScheduleCreationMessagePlan` (the schedule, rule and next-date rows shared by authoring and conversion), `SchedulePostingSQL` (posting one occurrence, daily advancement and its auto-post refusals) and `ScheduleConversionSQL` (Schedule this future transaction). `ScheduleAutoPostRefusalTable` reads and persists automatic posting refusals. A schedule and its rule are written together (`ScheduleRuleProjection`, `ScheduleRuleMutation`). On the store side, `ScheduleWorkflows` (`LocalFirst/ScheduleWorkflows.swift`, owned by the store as `schedules`) implements the four schedule repository protocols: reads ordered by the opening’s `OperationGeneration`, edits, manual posting behind `SchedulePostingGate`, the advancement after a sync, and conversion. It holds a back-reference to the store for session checks, the commit tail and reloads. It publishes the schedule snapshot and refusals through `BudgetSession.schedules`.

### Session transitions

`Actualist/App/BudgetSessionTransitionCoordinator.swift` is the single owner of select, restore, reimport, Shortcut/background opens, discovery and demo transitions. A nested request by the owner runs inline. While busy, it refuses other requests for a different budget, a conflict between reimport and another kind, or a new discovery. Compatible requests for the same budget wait. They reuse the result for the same kind and compatible result type, otherwise they retry admission. An unstructured task keeps caller cancellation from abandoning the transition. The store's session generation still stops stale work from publishing.

### Connection/open

1. Onboarding/settings coordinates through `AppState` and its focused collaborators.
2. `LocalFirstActualStore+Connection` authenticates and manages selection/open/import.
3. `BudgetFileManager` owns local budget file lifecycle.
4. Credentials, sync tokens, and encryption keys use `Security/KeychainStore.swift`; ordinary preferences use `Persistence/AppSettingsStore.swift`.
5. `closeOpenBudget()` invalidates posting leases, fences writes, retires the sync lane and drops the session with its caches. Repository instances and the screen revision counter survive.
6. `openImportedBudget` installs a fresh `BudgetSession`, even for the same file. It configures sync, seeds the month and publishes the opening. Refreshing an already open budget keeps its session.

## Parity oracles

Actual-compatible behavior is checked against the pinned upstream Actual release, not hand-written expectations.

- `config/parity/domains.json` maps each domain (budget-month, holds, rules, schedules, splits, transactions, bank-sync-matching, account-lifecycle, ...) to its production `paths`, harness, fixture directory, and Swift `oracleSuites`, with status `covered`, `partial`, or `uncovered`.
- `config/parity/oracle-pin.json` names the pinned Actual release. `config/parity/known-divergences.json` registers each divergence (`OP-nn`); `intended` entries are decided differences.
- Harnesses are mostly `scripts/<name>-parity/` (usually `generate.mjs` and `verify.mjs`; `domains.json` lists each directory and any configured commands, some of which live under `scripts/parity/`), with shared code in `scripts/parity/lib/`. Generators run only against the checkout named by `ACTUALIST_PARITY_ORACLE_ROOT`; `scripts/parity.sh` reads it from the gitignored `scripts/lib/lab.env` when the environment does not set it.
- Fixtures are `ActualistTests/Fixtures/ActualCore<version>/<Fixture>/`. Expected values come only from running the generator; never edit them by hand.
- Find replay suites through `oracleSuites`. Many use `*OracleReplayTests` and `*OracleReplaySupport.swift`. Follow `AGENTS.md` → Accepted Fixture And Suite Scheduling Boundaries for database permits, off-main opens and fixture caching in new suites.
- `scripts/parity.sh` commands: `status`, `upstream`, `touched [<range>]` (domains whose paths a change touches), `verify <domain>`, `verify-all` (eligible domains, at most one combined Swift invocation), `verify-hashes`, `divergences`, and `gate`. `scripts/check.sh` reports touched domains without failing on them.

Follow `AGENTS.md` → Parity Oracles for required verification, generator cases and divergences. See Development → Everyday use for command behavior and report skipped checks.

## Test navigation

- Start with the production type or workflow name under flat `ActualistTests/`: `BudgetViewModel…Tests`, `LocalFirstActualStore…Tests`, `BudgetDatabase…Tests`, `BankSync…Tests`, and so on.
- Shared test construction lives in `*TestSupport.swift` files; reuse it instead of inventing a second fixture style. `LocalFirstActualStoreTests` is also a shared fixture namespace with extensions and external consumers, and it stays `@Suite(.serialized)`. `makeOpenedWritableStoreBundle` and `makeBankSyncStore` default to a fresh `FakeKeychainBackend()` per fixture. Follow `AGENTS.md` → Accepted Fixture And Suite Scheduling Boundaries.
- SQLite/schema/oracle fixtures live under `ActualistTests/Fixtures/` (oracle output in `ActualCore<version>/`).
- UI suites under `ActualistUITests/` are named by visible surface or interaction, such as adaptive settings, reconciliation, iPad review, notes, tracking budget, month swipe, category lifecycle, credential recovery, or Springboard quick actions.
- `scripts/test.sh unit <Suite>...` and `scripts/test.sh ui <Suite[/testMethod]>...` are the supported focused runners.
- Tests that need to park a store operation use the DEBUG hooks on `store.seams` with `TestLatch`/`ObservedTestState`, not yield loops.
- `scripts/lab/budgets.sh` builds and resets test budgets on a disposable Actual server for live checks; read `scripts/lab/README.md` before use and never point it at a real server.
- Follow `AGENTS.md` → Simulator Builds And Visual Verification. Use `--reset` only after confirming the installation is disposable.
- Follow `AGENTS.md` → Mandatory Pre-Handoff Verification Gate and Testing Scope And Reuse for checks, selection, budgets and evidence.

## Placement decision

Follow `AGENTS.md` → Reuse Before You Build. Check Canonical Owners first and use the listed owner. Run and record the required search before adding anything, including additions to an existing owner. Keep the table only in `AGENTS.md`.

Before adding code, classify it:

- View-local layout or presentation toggle -> the feature `View`.
- Loading, errors, selection, expansion, submission, or derived display state -> feature view model.
- Multi-step/cancellable workflow -> focused coordinator or explicit state model.
- Reusable pure calculation/input interpretation -> feature or domain value helper with focused tests.
- Feature-facing data contract -> repository protocol/model.
- Cache access, write orchestration, or post-write reload -> the store's `<Domain>Workflows` collaborator. Cache values and request ordering live in the domain state owned by `BudgetSession`.
- SQL, schema tolerance, atomicity, or persisted Actual semantics -> a stateless `<Concept>SQL` type that the `<Domain>Workflows` collaborator awaits directly (see Database).
- Actual-compatible behavior -> also the matching parity domain's generator and replay suite (see Parity oracles).
- HTTP/wire decoding -> `LocalFirst/Network` or `LocalFirst/Sync`.
- App-wide session/settings/routing boundary -> `AppState` or an app coordinator.
- Cross-feature presentation primitive -> `DesignSystem`; cross-feature domain helper -> `Shared`.

Before editing follow `AGENTS.md` → Mandatory Pre-Implementation Architecture Gate and File Size And Structural Maintainability.

If the behavior seems to fit two layers, keep the decision in the highest layer that owns the invariant while pushing storage and transport mechanics downward. Do not duplicate a calculation at each caller.

## Keeping this map useful

Update this skill and the short `AGENTS.md` architecture index in the same change when:

- a top-level directory or target is added or removed;
- an ownership seam or normal dependency direction changes;
- a feature's primary entry point moves;
- a new cross-cutting subsystem becomes a likely search destination.

Do not list every file. Prefer stable ownership anchors and naming patterns so ordinary file additions do not make the map stale.
