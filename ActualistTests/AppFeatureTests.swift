import Foundation
import Security
import Testing
@testable import Actualist

@MainActor
struct AppFeatureTests {
    @Test func newTransactionNotificationCopyIsGeneric() {
        #expect(NewTransactionsNotificationCopy.title == "Actualist")
        #expect(NewTransactionsNotificationCopy.body == "New transactions found")
    }

    @Test func newTransactionNotificationCarriesPendingHighlightCountAsBadge() {
        let coordinator = NewTransactionNotificationCoordinator()
        let content = coordinator.makeContent(budgetID: "budget", badgeCount: 3)

        #expect(content.badge?.intValue == 3)
        #expect(content.userInfo["budgetID"] as? String == "budget")
    }

    @Test func backgroundBankSyncToggleDoesNotClearAlerts() async throws {
        let defaults = try #require(UserDefaults(suiteName: "ActualistTests.\(UUID().uuidString)"))
        let settingsStore = AppSettingsStore(defaults: defaults)
        let backend = FakeKeychainBackend()
        let keychain = KeychainStore(
            service: "com.sporez.actualist.tests",
            account: UUID().uuidString,
            backend: backend
        )
        try keychain.saveActualSyncToken("token")
        let state = AppState(settingsStore: settingsStore, keychain: keychain)
        state.settings.selectedBudgetID = "budget"
        state.settings.backgroundTransactionRefreshEnabled = true

        await state.updateBackgroundBankSyncEnabled(true)
        #expect(state.settings.simplefinBackgroundSyncEnabled)
        #expect(state.settings.backgroundTransactionRefreshEnabled)
        #expect(settingsStore.load().simplefinBackgroundSyncEnabled)

        await state.updateBackgroundBankSyncEnabled(false)
        #expect(!state.settings.simplefinBackgroundSyncEnabled)
        #expect(state.settings.backgroundTransactionRefreshEnabled)
        #expect(state.settings.wantsBackgroundAppRefresh)
        #expect(!settingsStore.load().simplefinBackgroundSyncEnabled)
    }

    @Test func lockedLoggingToggleDefaultsOffAndPromotesCredentialsWhenEnabled() throws {
        #expect(!(try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))).shortcutsLockedLoggingEnabled)

        let defaults = try #require(UserDefaults(suiteName: "ActualistTests.\(UUID().uuidString)"))
        let settingsStore = AppSettingsStore(defaults: defaults)
        let backend = FakeKeychainBackend()
        let service = "com.sporez.actualist.tests"
        let keychain = KeychainStore(service: service, account: UUID().uuidString, backend: backend)
        try keychain.saveActualSyncToken("token")
        let state = AppState(settingsStore: settingsStore, keychain: keychain)
        let promoted = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
        let accessibility = { backend.storedItemAttributes(service: service).map { $0[kSecAttrAccessible as String] as? String } }
        #expect(accessibility() != [promoted])

        state.updateShortcutsLockedLoggingEnabled(true)
        #expect(state.settings.shortcutsLockedLoggingEnabled)
        #expect(settingsStore.load().shortcutsLockedLoggingEnabled)
        #expect(accessibility() == [promoted])
        #expect(state.lastErrorMessage == nil)

        // Turning it off does not demote, matching the background toggles.
        state.updateShortcutsLockedLoggingEnabled(false)
        #expect(!state.settings.shortcutsLockedLoggingEnabled)
        #expect(!settingsStore.load().shortcutsLockedLoggingEnabled)
        #expect(accessibility() == [promoted])
    }

    @Test func lockedLoggingToggleStaysOffWhenPromotionFails() throws {
        let defaults = try #require(UserDefaults(suiteName: "ActualistTests.\(UUID().uuidString)"))
        let settingsStore = AppSettingsStore(defaults: defaults)
        let backend = FakeKeychainBackend()
        let keychain = KeychainStore(service: "com.sporez.actualist.tests", account: UUID().uuidString, backend: backend)
        try keychain.saveActualSyncToken("token")
        backend.updateFailureStatus = errSecInteractionNotAllowed
        let state = AppState(settingsStore: settingsStore, keychain: keychain)

        state.updateShortcutsLockedLoggingEnabled(true)

        #expect(!state.settings.shortcutsLockedLoggingEnabled)
        #expect(!settingsStore.load().shortcutsLockedLoggingEnabled)
        #expect(state.lastErrorMessage != nil)
    }

    @Test func persistedBackgroundBankSyncSurvivesAppStateStartup() {
        let defaultsName = "ActualistTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsName)!
        let store = AppSettingsStore(defaults: defaults)
        var settings = AppSettings()
        settings.simplefinBackgroundSyncEnabled = true
        settings.backgroundTransactionRefreshEnabled = true
        store.save(settings)

        let state = AppState(
            settingsStore: store,
            keychain: KeychainStore(
                service: "com.sporez.actualist.tests",
                account: UUID().uuidString
            )
        )

        #expect(state.settings.simplefinBackgroundSyncEnabled)
        #expect(state.settings.backgroundTransactionRefreshEnabled)
        #expect(state.settings.wantsBackgroundAppRefresh)
    }

    @Test func transactionNotificationRoutingSelectsSpending() async {
        let state = makeAppState()
        state.settings.selectedBudgetID = "budget"
        state.selectedTab = .accounts
        state.accountNavigationPath = [
            ActualAccount(id: "checking", name: "Checking", offbudget: false, closed: false)
        ]

        await state.routeToSpendingFromNotification(budgetID: "budget")

        #expect(state.selectedTab == .spending)
        #expect(state.accountNavigationPath.isEmpty)
    }

    @Test func preparingEnabledBackgroundNotificationsRefreshesBadgeAuthorizationAndCount() async {
        var authorizationRequestCount = 0
        var badgeCounts: [Int] = []
        let state = makeAppState(
            notificationAuthorizationRequester: {
                authorizationRequestCount += 1
                return true
            },
            applicationBadgeUpdater: { badgeCounts.append($0) }
        )
        state.settings.backgroundTransactionRefreshEnabled = true
        state.settings.pendingNewTransactionIDsByAccount = [
            "budget|checking": ["txn-1", "txn-2"]
        ]

        await state.prepareBackgroundTransactionNotifications()

        #expect(authorizationRequestCount == 1)
        // No budget is open, so none of its new transactions count.
        #expect(badgeCounts == [0])
    }

    @Test func staleDisappearReviewCannotClearAnotherBudget() async {
        let state = makeAppState()
        state.settings.selectedBudgetID = "new-budget"
        state.settings.pendingNewTransactionIDsByAccount = [
            "old-budget|checking": ["old-1"],
            "new-budget|checking": ["new-1"]
        ]

        await state.clearPendingNewTransactionIDs(.init(
            sessionGeneration: state.localFirstStore.budgetSessionGeneration,
            budgetID: "old-budget", accountID: "checking", transactionIDs: ["old-1"]
        ))

        #expect(state.settings.pendingNewTransactionIDsByAccount["old-budget|checking"] == ["old-1"])
        #expect(state.settings.pendingNewTransactionIDsByAccount["new-budget|checking"] == ["new-1"])
    }

    @Test func defaultAccountIDRoundTripsPerBudget() async throws {
        let state = makeAppState()

        #expect(state.defaultAccountID(forBudgetID: "budget-a") == nil)

        state.setDefaultAccountID("checking", budgetID: "budget-a")
        #expect(state.defaultAccountID(forBudgetID: "budget-a") == "checking")

        let model = SettingsViewModel()
        state.settings.selectedBudgetID = "budget-a"
        let database = try await TestDatabaseFixtures.openedDatabase(at: TestDatabaseFixtures.makeLedgerFixture())
        state.localFirstStore.installTestSession(database: database, budgetID: "budget-a")
        let id = state.defaultAccountID(forBudgetID: "budget-a")
        #expect(model.defaultAccountDetail(id: id, accounts: model.availableAccounts(using: state)) == nil)
        #expect(model.defaultAccountDetail(id: id, accounts: []) == "First in Order")
        try await state.accountRepository.refreshAccountsWithBalances(budgetID: "budget-a")
        let loaded = model.availableAccounts(using: state)
        #expect(model.defaultAccountDetail(id: id, accounts: loaded) == "Checking")
        #expect(model.defaultAccountDetail(id: nil, accounts: loaded) == "First in Order")

        state.setDefaultAccountID("savings", budgetID: "budget-b")
        #expect(state.defaultAccountID(forBudgetID: "budget-a") == "checking")
        #expect(state.defaultAccountID(forBudgetID: "budget-b") == "savings")

        state.setDefaultAccountID(nil, budgetID: "budget-a")
        #expect(state.defaultAccountID(forBudgetID: "budget-a") == nil)
        #expect(state.defaultAccountID(forBudgetID: "budget-b") == "savings")
    }

    private func makeAppState(
        notificationAuthorizationRequester: @escaping @MainActor () async throws -> Bool = {
            true
        },
        applicationBadgeUpdater: @escaping @MainActor (Int) -> Void = { _ in }
    ) -> AppState {
        let defaultsName = "ActualistTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: defaultsName)!
        return AppState(
            settingsStore: AppSettingsStore(defaults: defaults),
            keychain: KeychainStore(
                service: "com.sporez.actualist.tests",
                account: UUID().uuidString
            ),
            notificationAuthorizationRequester: notificationAuthorizationRequester,
            applicationBadgeUpdater: applicationBadgeUpdater
        )
    }
}
