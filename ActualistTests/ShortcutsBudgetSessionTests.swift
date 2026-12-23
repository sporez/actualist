import Foundation
import Security
import Testing
@testable import Actualist

@MainActor
struct ShortcutsBudgetSessionTests {
    private let fixtures = LocalFirstActualStoreTests()

    @Test(arguments: [false, true])
    func defaultMonthSurvivesSettingsAndInvalidation(invalidate: Bool) async throws {
        let bundle = try await fixtures.makeOpenedWritableStoreBundle()
        let state = try fixtures.makeAppState(for: bundle)
        let store = bundle.store
        let opening = try #require(store.session)
        let selected = YearMonth.shiftedID(WidgetMonthID.current(), by: -2)
        _ = try await store.budgetMonth(budgetID: opening.budgetID, selectedMonth: selected)
        if invalidate {
            store.budget.invalidateCaches([.budgetMonth], in: opening)
            #expect(store.cachedBudgetMonth(budgetID: opening.budgetID) == nil)
        } else {
            let settings = BulkCategoryCarryoverViewModel()
            await settings.load(budgetID: opening.budgetID, preferredMonth: WidgetMonthID.current(), repository: store.budget)
            let status = try #require(settings.status)
            let saved = try await store.budget.setAllExpenseCategoryCarryoverAndRefresh(
                carryover: status.canEnableAll, budgetID: opening.budgetID, startMonth: status.month
            )
            #expect(saved?.selectedMonth == status.month)
        }
        let session = ShortcutsBudgetSession(appState: state)
        #expect(try await session.loadedMonth().selectedMonth == selected)
        let written = try await store.budget.assignCategoryBudgetAndRefresh(
            categoryID: "groceries", budgeted: 123, budgetID: opening.budgetID,
            month: WidgetMonthID.current(), actionSource: .shortcuts, didAssign: {}
        )
        #expect(written?.selectedMonth == WidgetMonthID.current())
        #expect(try await session.loadedMonth().selectedMonth == selected)
    }

    @Test(arguments: [false, true])
    func lockedLoggingOnlyJoinsTheFirstOpening(replaced: Bool) async throws {
        let bundle = try await fixtures.makeOpenedWritableStoreBundle(syncTransportFactory: { _ in RecordingSyncTransport() })
        bundle.store.reset()
        let state = try fixtures.makeAppState(for: bundle)
        state.updateShortcutsLockedLoggingEnabled(false)
        let unlocked = TestLatch()
        let session = ShortcutsBudgetSession(appState: state, isDeviceLocked: { !unlocked.isOpen })
        func prepareForLogging() async throws -> PreparedBudget {
            try await session.prepare(resolving: {
                #expect(!bundle.store.hasOpenBudget)
                return "expense"
            }, unlockToLog: {
                unlocked.trip()
                await state.beginForegroundSession()
                try #require(bundle.store.isOpen(budgetID: "group-1"))
                if replaced { try await fixtures.reopenSameBudget(bundle) }
            }).0
        }
        if replaced {
            await #expect(throws: ShortcutsError.budgetBusy) { try await prepareForLogging() }
        } else {
            let prepared = try await prepareForLogging()
            #expect(unlocked.isOpen)
            #expect(prepared.generation == bundle.store.budgetSessionGeneration)
            try await fixtures.reopenSameBudget(bundle)
            #expect(throws: ShortcutsError.budgetBusy) { try prepared.requireCurrent() }
        }
    }

    @Test func alreadyOpenStoreIsReused() async throws {
        let bundle = try await fixtures.makeOpenedWritableStoreBundle()
        let appState = try fixtures.makeAppState(for: bundle)
        let session = ShortcutsBudgetSession(appState: appState)

        let prepared = try await session.prepare()

        #expect(prepared.budgetID == "group-1")
        #expect(prepared.store === bundle.store)
        #expect(bundle.store.isOpen(budgetID: "group-1"))
    }

    @Test func coldOpenReusesCachedBudgetWithoutContactingServer() async throws {
        let transport = RecordingSyncTransport()
        let bundle = try await fixtures.makeOpenedWritableStoreBundle(
            syncTransportFactory: { _ in transport },
            additionalFixtureSQL: """
                CREATE TABLE IF NOT EXISTS preferences (id TEXT PRIMARY KEY, value TEXT);
                INSERT OR REPLACE INTO preferences VALUES ('defaultCurrencyCode', 'EUR');
                """
        )
        let appState = try fixtures.makeAppState(for: bundle)
        bundle.store.reset()
        #expect(!bundle.store.isOpen(budgetID: "group-1"))

        let session = ShortcutsBudgetSession(appState: appState)
        let installed = TestLatch()
        let resume = TestLatch()
        defer { resume.trip() }
        bundle.store.seams.budgetOpenSuspension = {
            installed.trip()
            #expect(await resume.wait(onTimeout: {}))
        }
        let opening = Task { try await session.prepare() }
        try #require(await installed.wait(onTimeout: { resume.trip() }))
        #expect(bundle.store.cachedBudgetMonth(budgetID: "group-1") == nil)
        let concurrent = try await session.prepare()
        resume.trip()
        let prepared = try await opening.value

        #expect(concurrent.currency.code == "EUR")
        #expect(prepared.currency == concurrent.currency)
        #expect(prepared.budgetID == "group-1")
        #expect(bundle.store.isOpen(budgetID: "group-1"))
        #expect(await transport.messageCounts().isEmpty)
    }

    @Test func disabledShortcutsRefuseEveryAction() async throws {
        let bundle = try await fixtures.makeOpenedWritableStoreBundle()
        let appState = try fixtures.makeAppState(for: bundle)
        appState.updateShortcutsEnabled(false)
        let session = ShortcutsBudgetSession(appState: appState)

        await #expect(throws: ShortcutsError.shortcutsDisabled) {
            try await session.prepare()
        }
        #expect(bundle.store.isOpen(budgetID: "group-1"))
    }

    @Test func missingBudgetSelectionFailsCleanly() async throws {
        let defaults = try #require(UserDefaults(suiteName: "ActualistTests.\(UUID().uuidString)"))
        let appState = AppState(settingsStore: AppSettingsStore(defaults: defaults))
        let session = ShortcutsBudgetSession(appState: appState)

        #expect(appState.setupPhase == .needsConnection)
        await #expect(throws: ShortcutsError.noBudgetSelected) {
            try await session.prepare()
        }
    }

    @Test func missingBudgetFileFailsWithoutOpeningASecondDatabase() async throws {
        let transport = RecordingSyncTransport()
        let defaults = try #require(UserDefaults(suiteName: "ActualistTests.\(UUID().uuidString)"))
        let settingsStore = AppSettingsStore(defaults: defaults)
        settingsStore.save(
            AppSettings(
                selectedBudgetID: "group-missing",
                selectedBudgetName: "Missing Budget",
                selectedLocalFirstFileID: "file-missing",
                selectedLocalFirstGroupID: "group-missing"
            )
        )
        let keychain = KeychainStore(
            service: "com.sporez.actualist.tests",
            account: UUID().uuidString
        )
        let store = LocalFirstActualStore(
            keychain: keychain,
            fileManager: BudgetFileManager(
                applicationSupportURL: FileManager.default.temporaryDirectory
                    .appending(path: "ActualistMissingBudget-\(UUID().uuidString)", directoryHint: .isDirectory)
            ),
            syncTransportFactory: { _ in transport },
            connectionTransportFactory: { _ in StubConnectionTransport() }
        )
        let appState = AppState(
            settingsStore: settingsStore,
            keychain: keychain,
            localFirstStore: store
        )
        let session = ShortcutsBudgetSession(appState: appState)

        await #expect(throws: ShortcutsError.budgetFileMissing) {
            try await session.prepare()
        }
        #expect(!store.hasOpenBudget)
        #expect(await transport.messageCounts().isEmpty)
    }

    @Test func demoBudgetOpensFromTheLocalCache() async throws {
        let transport = RecordingSyncTransport()
        let root = FileManager.default.temporaryDirectory
            .appending(path: "ActualistShortcutsDemo-\(UUID().uuidString)", directoryHint: .isDirectory)
        let fileManager = BudgetFileManager(applicationSupportURL: root)
        let keychain = KeychainStore(
            service: "com.sporez.actualist.tests",
            account: UUID().uuidString
        )
        let store = LocalFirstActualStore(
            keychain: keychain,
            fileManager: fileManager,
            syncTransportFactory: { _ in transport },
            connectionTransportFactory: { _ in StubConnectionTransport() }
        )
        let defaults = try #require(UserDefaults(suiteName: "ActualistTests.\(UUID().uuidString)"))
        let appState = AppState(
            settingsStore: AppSettingsStore(defaults: defaults),
            keychain: keychain,
            localFirstStore: store
        )
        await appState.enterDemoMode()
        #expect(store.isOpen(budgetID: DemoBudget.groupID))
        store.reset()
        #expect(!store.isOpen(budgetID: DemoBudget.groupID))

        let session = ShortcutsBudgetSession(appState: appState)
        let prepared = try await session.prepare()

        #expect(prepared.budgetID == DemoBudget.groupID)
        #expect(store.isOpen(budgetID: DemoBudget.groupID))
        #expect(await transport.messageCounts().isEmpty)
    }

    @Test func encryptedBudgetWithoutUnlockFailsCleanly() async throws {
        let bundle = try await fixtures.makeOpenedWritableStoreBundle()
        let appState = try fixtures.makeAppState(for: bundle)
        bundle.store.closeOpenBudget()
        let encryptedMetadata = LocalFirstBudgetMetadata(
            localBudgetID: "file-1",
            cloudFileID: "file-1",
            groupID: "group-1",
            budgetName: "Writable Budget",
            encryptionKeyID: "key-shortcuts-\(UUID().uuidString)",
            nodeID: "node1"
        )
        try JSONEncoder.actual.encode(encryptedMetadata).write(
            to: bundle.fileManager.metadataURL(fileID: "file-1")
        )

        let session = ShortcutsBudgetSession(appState: appState)
        await #expect(throws: ShortcutsError.encryptedBudgetNeedsUnlock) {
            try await session.prepare()
        }
        #expect(!bundle.store.hasOpenBudget)
    }

    @Test func openBudgetMismatchDoesNotResetTheLiveStore() async throws {
        let bundle = try await fixtures.makeOpenedWritableStoreBundle()
        let appState = try fixtures.makeAppState(for: bundle)
        appState.settings.selectedBudgetID = "group-2"
        appState.settings.selectedLocalFirstFileID = "file-2"
        let session = ShortcutsBudgetSession(appState: appState)

        await #expect(throws: ShortcutsError.budgetBusy) {
            try await session.prepare()
        }
        #expect(bundle.store.isOpen(budgetID: "group-1"))
    }

    @Test func disabledShortcutsRefuseOpenRoutes() async throws {
        let bundle = try await fixtures.makeOpenedWritableStoreBundle()
        let appState = try fixtures.makeAppState(for: bundle)
        appState.updateShortcutsEnabled(false)
        let session = ShortcutsBudgetSession(appState: appState)

        #expect(throws: ShortcutsError.shortcutsDisabled) {
            try session.enqueueRoute(.tab(.budget))
        }
    }

    /// Shortcuts read the store's caches when they hold a value, so a change
    /// made in the app must reach those caches.
    @Test func aReadAfterAChangeMadeInTheAppShowsIt() async throws {
        let bundle = try await fixtures.makeOpenedWritableStoreBundle()
        let appState = try fixtures.makeAppState(for: bundle)
        let session = ShortcutsBudgetSession(appState: appState)
        let payeesBefore = try await session.payees(includeTransfers: true).count
        _ = try await session.accounts(includeClosed: true)

        try await bundle.store.accounts.createAccountAndRefresh(
            budgetID: "group-1", name: "Vacation", offbudget: false
        )

        #expect(try await session.accounts(includeClosed: true).contains { $0.name == "Vacation" })
        // The new account's transfer payee.
        #expect(try await session.payees(includeTransfers: true).count == payeesBefore + 1)
    }
}
