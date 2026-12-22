import Foundation
import Testing
@testable import Actualist

struct SimulatorLaunchCommandTests {
    @Test func trackingDemoFlagUsesExistingOnboardingRoute() {
        let replacement = ["/Actualist", "-actualist-tracking-demo", "-actualist-replace-demo-for-ui-testing"]
        let command = SimulatorLaunchCommand.parse(arguments: replacement)
        #expect(command?.enterDemo == true)
        #expect(command?.trackingDemo == true)
        #expect(command?.replaceDemoForUITesting == true)
        #expect(command?.route == .tab(.budget))
        #if DEBUG
        #expect(command?.useFixtureDates == true)
        #expect(SimulatorLaunchCommand.parse(arguments: ["-actualist-demo"])?.useFixtureDates == false)
        let current = SimulatorLaunchCommand.parse(arguments: replacement + ["-actualist-demo-current-dates"])
        #expect(current?.useFixtureDates == false)
        #endif
    }

    @Test func absentFlagsAreIgnored() {
        #expect(SimulatorLaunchCommand.parse(arguments: ["/Actualist"]) == nil)
        #expect(SimulatorLaunchCommand.parse(arguments: ["/Actualist", "-AppleLanguages", "(en)"]) == nil)
    }

    @Test func parsesDemoAndKnownScreens() {
        let demo = SimulatorLaunchCommand.parse(arguments: ["/Actualist", "-actualist-demo"])
        #expect(demo?.enterDemo == true)
        #expect(demo?.screenPath == [])
        #expect(demo?.route == .tab(.budget))

        let accounts = SimulatorLaunchCommand.parse(
            arguments: ["/Actualist", "-actualist-demo", "-actualist-screen", "Accounts"]
        )
        #expect(accounts?.enterDemo == true)
        #expect(accounts?.screenPath == ["accounts"])
        #expect(accounts?.route == .tab(.accounts))

        let settings = SimulatorLaunchCommand.parse(
            arguments: ["/Actualist", "-actualist-screen", "settings"]
        )
        #expect(settings?.enterDemo == false)
        #expect(settings?.route == .settings)

        let uncategorized = SimulatorLaunchCommand.parse(
            arguments: ["/Actualist", "-actualist-screen", "uncategorized"]
        )
        #expect(uncategorized?.route == .uncategorized(month: ""))

        let reviewPrompt = SimulatorLaunchCommand.parse(arguments: ["/Actualist", "-actualist-review-prompt-now"])
        #expect(reviewPrompt?.reviewPromptNow == true)
        #expect(reviewPrompt?.route == nil)
    }

    @Test func parsesSlashPathsAndSettingsShorthand() {
        let nested = SimulatorLaunchCommand.parse(
            arguments: ["/Actualist", "-actualist-screen", "settings/appearance"]
        )
        #expect(nested?.screenPath == ["settings", "appearance"])
        #expect(nested?.route == .settings)
        #expect(SettingsPage.stack(fromScreenPath: nested?.screenPath ?? []) == [.appearance])

        let shorthand = SimulatorLaunchCommand.parse(
            arguments: ["/Actualist", "-actualist-screen", "Privacy"]
        )
        #expect(shorthand?.screenPath == ["privacy"])
        #expect(shorthand?.route == .settings)
        #expect(SettingsPage.stack(fromScreenPath: shorthand?.screenPath ?? []) == [.privacy])

        let reportsTab = SimulatorLaunchCommand.parse(
            arguments: ["/Actualist", "-actualist-screen", "reports"]
        )
        let reportsTabStack = SettingsPage.stack(fromScreenPath: reportsTab?.screenPath ?? [])
        #expect(reportsTab?.route == .tab(.reports))
        #expect(reportsTabStack == [])

        let reportsSettings = SimulatorLaunchCommand.parse(
            arguments: ["/Actualist", "-actualist-screen", "settings/reports"]
        )
        #expect(reportsSettings?.route == .settings)
        #expect(SettingsPage.stack(fromScreenPath: reportsSettings?.screenPath ?? []) == [.reports])

        let templates = SimulatorLaunchCommand.parse(
            arguments: ["/Actualist", "-actualist-screen", "settings/templates"]
        )
        #expect(templates?.route == .settings)
        #expect(SettingsPage.stack(fromScreenPath: templates?.screenPath ?? []) == [.templates])
        #expect(SettingsPage.stack(fromScreenPath: ["templates"]) == [.templates])
    }

    @Test func bankSyncLaunchPathIsAvailableDirectly() {
        let path = ["settings", "budget-data", "bank-sync"]
        #expect(SettingsPage.stack(fromScreenPath: path) == [.budgetData, .bankSync])
        #expect(SettingsPage.stack(fromScreenPath: ["bank-sync"]) == [.bankSync])
        let preview = SimulatorLaunchCommand.parse(arguments: [
            "/Actualist", "-actualist-bank-sync-preview", "-actualist-screen", path.joined(separator: "/"),
        ])
        #expect(preview?.bankSyncPreview == true)
        #expect(preview?.route == .settings)
        #expect(preview?.screenPath == path)
    }

    @Test func unknownScreenKeepsDemoRoute() {
        let command = SimulatorLaunchCommand.parse(
            arguments: ["/Actualist", "-actualist-demo", "-actualist-screen", "wallet"]
        )
        let unknownStack = SettingsPage.stack(fromScreenPath: command?.screenPath ?? [])
        #expect(command?.enterDemo == true)
        #expect(command?.screenPath == ["wallet"])
        #expect(command?.route == .tab(.budget))
        #expect(unknownStack == [])
    }

    @Test func launchFlagParsingIsPureAndNeverReadsProcessState() {
        let arguments = ["/Actualist", "-actualist-demo", "-actualist-screen", "settings"]
        let first = SimulatorLaunchCommand.parse(arguments: arguments)
        #expect(first == SimulatorLaunchCommand.parse(arguments: arguments))
        #expect(first?.enterDemo == true)
        #expect(SimulatorLaunchCommand.parse(arguments: ["/Actualist"]) == nil)
    }
}

@MainActor
struct SimulatorLaunchApplierTests {
    @Test func settingsLaunchPreparesTheSharedNavigationPath() async throws {
        let suite = "SimulatorSettingsRouteTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let state = AppState(settingsStore: AppSettingsStore(defaults: defaults))

        await SimulatorLaunchApplier.apply(
            SimulatorLaunchCommand(screenPath: ["settings", "budget-data", "bank-sync"]),
            to: state
        )
        #expect(state.routeCoordinator.settingsPath == [.budgetData, .bankSync])
        #expect(state.routeCoordinator.pendingRoute == .settings)

        await SimulatorLaunchApplier.apply(SimulatorLaunchCommand(screenPath: ["settings"]), to: state)
        #expect(state.routeCoordinator.settingsPath.isEmpty)
    }

    @Test func demoFlagEntersDemoFromOnboardingAndSelectsTab() async throws {
        let transport = RecordingSyncTransport()
        let root = FileManager.default.temporaryDirectory
            .appending(path: "ActualistSimLaunch-\(UUID().uuidString)", directoryHint: .isDirectory)
        let fileManager = BudgetFileManager(applicationSupportURL: root)
        let keychain = KeychainStore(
            service: "com.sporez.actualist.tests",
            account: UUID().uuidString
        )
        let defaults = try #require(UserDefaults(suiteName: "ActualistTests.\(UUID().uuidString)"))
        let store = LocalFirstActualStore(
            keychain: keychain,
            fileManager: fileManager,
            syncTransportFactory: { _ in transport },
            connectionTransportFactory: { _ in StubConnectionTransport() }
        )
        let state = AppState(
            settingsStore: AppSettingsStore(defaults: defaults),
            keychain: keychain,
            localFirstStore: store
        )
        #expect(state.setupPhase == .needsConnection)

        await SimulatorLaunchApplier.apply(
            SimulatorLaunchCommand(enterDemo: true, screenPath: ["accounts"]),
            to: state
        )

        #expect(state.isDemoMode)
        #expect(state.setupPhase == .ready)
        #expect(state.selectedTab == .accounts)
        #expect(state.routeCoordinator.pendingRoute == .tab(.accounts))
        #expect(await transport.messageCounts().isEmpty)
    }

    @Test func demoFlagDoesNotEraseAReadyRealBudget() async {
        let defaults = UserDefaults(suiteName: "ActualistTests.\(UUID().uuidString)")
        let state = AppState(settingsStore: AppSettingsStore(defaults: defaults ?? .standard))
        state.setupPhase = .ready
        state.settings.selectedBudgetID = "real-budget"
        state.settings.selectedLocalFirstFileID = "real-file"
        state.settings.theme = .coastalSageLight

        await SimulatorLaunchApplier.apply(
            SimulatorLaunchCommand(
                enterDemo: true,
                trackingDemo: true,
                replaceDemoForUITesting: true,
                screenPath: ["spending"]
            ),
            to: state
        )

        #expect(state.isDemoMode == false)
        #expect(state.settings.selectedBudgetID == "real-budget")
        #expect(state.settings.theme == .coastalSageLight)
        #expect(state.selectedTab == .spending)
        #expect(state.routeCoordinator.pendingRoute == .tab(.spending))
    }

    @Test func replacementFlagRecognizesAPreviousVersionedDemo() {
        let defaults = UserDefaults(suiteName: "ActualistTests.\(UUID().uuidString)")
        let state = AppState(settingsStore: AppSettingsStore(defaults: defaults ?? .standard))
        state.setupPhase = .ready
        state.settings.selectedBudgetID = "actualist-demo-group-v1"
        state.settings.selectedLocalFirstFileID = "actualist-demo-budget-v4"
        state.settings.selectedLocalFirstGroupID = "actualist-demo-group-v1"

        SimulatorLaunchApplier.prepareDemoReplacementIfNeeded(
            SimulatorLaunchCommand(replaceDemoForUITesting: true),
            appState: state
        )

        #expect(state.setupPhase == .needsConnection)
        #expect(state.settings.selectedLocalFirstFileID == nil)
        #expect(state.settings.selectedLocalFirstGroupID == nil)
    }

    @Test func replacementFlagResetsPreferencesLeftByAnEarlierDemoSession() throws {
        let defaults = try #require(UserDefaults(suiteName: "ActualistTests.\(UUID().uuidString)"))
        let state = AppState(settingsStore: AppSettingsStore(defaults: defaults))
        state.setupPhase = .ready
        state.settings.selectedBudgetID = DemoBudget.groupID
        state.settings.selectedLocalFirstFileID = DemoBudget.fileID
        state.settings.selectedLocalFirstGroupID = DemoBudget.groupID
        state.settings.theme = .actualPurpleLight
        state.settings.randomizedDisplayValuesEnabled = true
        state.settings.monthSwipingEnabled = true
        state.settings.categoryGroupExpansionByBudgetID[DemoBudget.groupID] =
            BudgetGroupExpansion(choices: ["lifestyle": false])
        state.settings.shortcutsLockedLoggingEnabled = true

        SimulatorLaunchApplier.prepareDemoReplacementIfNeeded(
            SimulatorLaunchCommand(replaceDemoForUITesting: true),
            appState: state
        )

        #expect(state.setupPhase == .needsConnection)
        #expect(state.settings == AppSettings(shortcutsLockedLoggingEnabled: true))
        #expect(AppSettingsStore(defaults: defaults).load() == state.settings)
    }

    @Test func replacementFlagResetsPreferencesAtOnboardingWithNoSelection() throws {
        let defaults = try #require(UserDefaults(suiteName: "ActualistTests.\(UUID().uuidString)"))
        let state = AppState(settingsStore: AppSettingsStore(defaults: defaults))
        state.setupPhase = .needsConnection
        state.settings.theme = .actualPurpleLight
        state.settings.appSwitcherPrivacyMode = .always

        SimulatorLaunchApplier.prepareDemoReplacementIfNeeded(
            SimulatorLaunchCommand(replaceDemoForUITesting: true),
            appState: state
        )

        #expect(state.settings == AppSettings())
    }

    @Test func repeatedReplacementDoesNotRebuildTheRootView() throws {
        let defaults = try #require(UserDefaults(suiteName: "ActualistTests.\(UUID().uuidString)"))
        let state = AppState(settingsStore: AppSettingsStore(defaults: defaults))
        state.setupPhase = .needsConnection
        state.settings.theme = .actualPurpleLight
        let replace = SimulatorLaunchCommand(replaceDemoForUITesting: true)

        SimulatorLaunchApplier.prepareDemoReplacementIfNeeded(replace, appState: state)
        let revision = state.themeRevision
        SimulatorLaunchApplier.prepareDemoReplacementIfNeeded(replace, appState: state)

        #expect(revision == 1)
        #expect(state.themeRevision == revision)
        #expect(state.settings == AppSettings())
    }

    @Test func replacementWithDefaultThemeKeepsTheRootView() throws {
        let defaults = try #require(UserDefaults(suiteName: "ActualistTests.\(UUID().uuidString)"))
        let state = AppState(settingsStore: AppSettingsStore(defaults: defaults))
        state.setupPhase = .needsConnection
        state.settings.randomizedDisplayValuesEnabled = true

        SimulatorLaunchApplier.prepareDemoReplacementIfNeeded(
            SimulatorLaunchCommand(replaceDemoForUITesting: true),
            appState: state
        )

        #expect(state.themeRevision == 0)
        #expect(state.settings == AppSettings())
    }

    @Test func demoFlagAloneKeepsPreferences() throws {
        let defaults = try #require(UserDefaults(suiteName: "ActualistTests.\(UUID().uuidString)"))
        let state = AppState(settingsStore: AppSettingsStore(defaults: defaults))
        state.setupPhase = .needsConnection
        state.settings.theme = .actualPurpleLight

        SimulatorLaunchApplier.prepareDemoReplacementIfNeeded(
            SimulatorLaunchCommand(enterDemo: true),
            appState: state
        )

        #expect(state.settings.theme == .actualPurpleLight)
    }

    @Test func replacementFlagReinstallsTrackingFixtureOverExistingDemo() async throws {
        let transport = RecordingSyncTransport()
        let root = FileManager.default.temporaryDirectory
            .appending(path: "ActualistSimLaunch-\(UUID().uuidString)", directoryHint: .isDirectory)
        let fileManager = BudgetFileManager(applicationSupportURL: root)
        let keychain = KeychainStore(
            service: "com.sporez.actualist.tests",
            account: UUID().uuidString
        )
        let defaults = try #require(UserDefaults(suiteName: "ActualistTests.\(UUID().uuidString)"))
        let store = LocalFirstActualStore(
            keychain: keychain,
            fileManager: fileManager,
            syncTransportFactory: { _ in transport },
            connectionTransportFactory: { _ in StubConnectionTransport() }
        )
        let state = AppState(
            settingsStore: AppSettingsStore(defaults: defaults),
            keychain: keychain,
            localFirstStore: store
        )
        await state.enterDemoMode()
        let ordinary = try await store.budgetMonth(
            budgetID: DemoBudget.groupID,
            selectedMonth: DemoBudget.fixtureMonth
        )
        #expect(ordinary.isTrackingBudget == false)

        await SimulatorLaunchApplier.apply(
            SimulatorLaunchCommand(
                enterDemo: true,
                trackingDemo: true,
                replaceDemoForUITesting: true,
                screenPath: ["budget"]
            ),
            to: state
        )

        let tracking = try await store.budgetMonth(
            budgetID: DemoBudget.groupID,
            selectedMonth: "2026-08"
        )
        #expect(state.isDemoMode)
        #expect(state.setupPhase == .ready)
        #expect(tracking.isTrackingBudget)
        #expect(tracking.month.categoryGroups.flatMap(\.categories).contains { $0.id == "paycheck" })
        #expect(await transport.messageCounts().isEmpty)
    }
}
