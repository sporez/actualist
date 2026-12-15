import Foundation
import GRDB
import Security
import SwiftUI
import Testing
import ZIPFoundation
@testable import Actualist

extension LocalFirstActualStoreTests {
    @Test func settingsDecodeIgnoresRetiredRestKeysAndKeepsLocalFirst() async throws {
        let data = Data("""
        {
          "backendMode": "restAPI",
          "serverURLString": "http://localhost:5007/v1",
          "localFirstServerURLString": "https://actual.example.com",
          "selectedBudgetID": "budget",
          "enabledExperimentalFeatures": ["retiredFeature"]
        }
        """.utf8)

        let settings = try JSONDecoder.actual.decode(AppSettings.self, from: data)

        #expect(settings.localFirstServerURLString == "https://actual.example.com")
        #expect(settings.selectedBudgetID == "budget")
        #expect(settings.selectedLocalFirstFileID == nil)
        #expect(!settings.simplefinBackgroundSyncEnabled)
        #expect(settings.reportCardOrder == ReportCardOrderPreference.defaultOrder)
        #expect(settings.localFirstSyncDebug == LocalFirstSyncDebugInfo())
        #expect(!settings.greenIncomeTransactionAmountsEnabled)
        #expect(!settings.includeCarryoverCategoriesInOverspentAlerts)
        #expect(!settings.showTotalAssigned)
        #expect(!settings.hideCarryoverArrows)
        #expect(!settings.showHiddenCategories)
        #expect(settings.appSwitcherPrivacyMode == .whenBackgrounded)
        #expect(settings.shortcutsEnabled)
    }

    /// One row per Boolean preference. `update` is the AppState intent that changes it, when there is one.
    struct BoolPreference: Sendable, CustomTestStringConvertible {
        let name: String
        let defaultValue: Bool
        let read: @Sendable (AppSettings) -> Bool
        let write: @Sendable (inout AppSettings, Bool) -> Void
        let update: (@Sendable @MainActor (AppState, Bool) -> Void)?

        var testDescription: String { name }
    }

    nonisolated static let boolPreferences: [BoolPreference] = [
        BoolPreference(name: "shortcutsEnabled", defaultValue: true, read: { $0.shortcutsEnabled }, write: { $0.shortcutsEnabled = $1 }, update: nil),
        BoolPreference(name: "greenIncomeTransactionAmountsEnabled", defaultValue: false, read: { $0.greenIncomeTransactionAmountsEnabled }, write: { $0.greenIncomeTransactionAmountsEnabled = $1 }, update: nil),
        BoolPreference(name: "includeCarryoverCategoriesInOverspentAlerts", defaultValue: false, read: { $0.includeCarryoverCategoriesInOverspentAlerts }, write: { $0.includeCarryoverCategoriesInOverspentAlerts = $1 }, update: nil),
        BoolPreference(name: "randomizedDisplayValuesEnabled", defaultValue: false, read: { $0.randomizedDisplayValuesEnabled }, write: { $0.randomizedDisplayValuesEnabled = $1 }, update: nil),
        BoolPreference(name: "showTotalAssigned", defaultValue: false, read: { $0.showTotalAssigned }, write: { $0.showTotalAssigned = $1 }, update: { $0.updateShowTotalAssigned($1) }),
        BoolPreference(name: "monthSwipingEnabled", defaultValue: false, read: { $0.monthSwipingEnabled }, write: { $0.monthSwipingEnabled = $1 }, update: { $0.updateMonthSwipingEnabled($1) }),
        BoolPreference(name: "hideCarryoverArrows", defaultValue: false, read: { $0.hideCarryoverArrows }, write: { $0.hideCarryoverArrows = $1 }, update: { $0.updateHideCarryoverArrows($1) }),
        BoolPreference(name: "showHiddenCategories", defaultValue: false, read: { $0.showHiddenCategories }, write: { $0.showHiddenCategories = $1 }, update: { $0.updateShowHiddenCategories($1) }),
    ]

    @Test(arguments: boolPreferences)
    func boolPreferenceDefaultsAndPersists(_ preference: BoolPreference) throws {
        let defaults = try #require(UserDefaults(suiteName: "ActualistTests.\(UUID().uuidString)"))
        let store = AppSettingsStore(defaults: defaults)

        #expect(preference.read(AppSettings()) == preference.defaultValue)
        let decoded = try JSONDecoder.actual.decode(AppSettings.self, from: Data("{}".utf8))
        #expect(preference.read(decoded) == preference.defaultValue)

        var changed = AppSettings()
        preference.write(&changed, !preference.defaultValue)
        store.save(changed)

        #expect(preference.read(store.load()) == !preference.defaultValue)
    }

    @Test(arguments: boolPreferences.filter { $0.update != nil })
    func boolPreferenceUpdatesThroughAppState(_ preference: BoolPreference) throws {
        let update = try #require(preference.update)
        let defaults = try #require(UserDefaults(suiteName: "ActualistTests.\(UUID().uuidString)"))
        let state = AppState(settingsStore: AppSettingsStore(defaults: defaults))

        #expect(preference.read(state.settings) == preference.defaultValue)
        update(state, !preference.defaultValue)
        #expect(preference.read(state.settings) == !preference.defaultValue)
        #expect(preference.read(AppSettingsStore(defaults: defaults).load()) == !preference.defaultValue)
        update(state, preference.defaultValue)
        #expect(preference.read(state.settings) == preference.defaultValue)
        #expect(preference.read(AppSettingsStore(defaults: defaults).load()) == preference.defaultValue)
    }

    @Test func appSwitcherPrivacyPreferenceDefaultsToBackgroundAndPersists() throws {
        let defaults = try #require(UserDefaults(suiteName: "ActualistTests.\(UUID().uuidString)"))
        let store = AppSettingsStore(defaults: defaults)

        #expect(AppSettings().appSwitcherPrivacyMode == .whenBackgrounded)

        let settings = AppSettings(appSwitcherPrivacyMode: .always)
        store.save(settings)

        #expect(store.load().appSwitcherPrivacyMode == .always)
    }

    @Test(arguments: [
        (AppSwitcherPrivacyMode.off, ScenePhase.active, false, false),
        (.off, .inactive, false, false),
        (.off, .background, false, false),
        (.whenBackgrounded, .active, false, false),
        (.whenBackgrounded, .inactive, false, false),
        (.whenBackgrounded, .background, false, true),
        (.whenBackgrounded, .background, true, true),
        (.always, .active, false, false),
        (.always, .inactive, false, true),
        (.always, .background, false, true),
        (.always, .inactive, true, false),
        (.always, .background, true, false)
    ])
    func appSwitcherSnapshotPolicyMatchesConfiguredLifecycleBehavior(
        mode: AppSwitcherPrivacyMode,
        phase: ScenePhase,
        isSuppressed: Bool,
        expected: Bool
    ) {
        #expect(
            AppSwitcherSnapshotPolicy.shouldCover(
                mode: mode,
                scenePhase: phase,
                isAppInitiatedSystemUISuppressed: isSuppressed
            ) == expected
        )
    }

    @Test func appSwitcherSystemUISuppressionOnlyAppliesToAlwaysModeAndClears() throws {
        let defaults = try #require(UserDefaults(suiteName: "ActualistTests.\(UUID().uuidString)"))
        let state = AppState(settingsStore: AppSettingsStore(defaults: defaults))

        state.beginAppInitiatedSystemUIPresentation()
        #expect(!state.isAppSwitcherCoverSuppressedForSystemUI)

        state.updateAppSwitcherPrivacyMode(.always)
        state.beginAppInitiatedSystemUIPresentation()
        #expect(state.isAppSwitcherCoverSuppressedForSystemUI)

        state.clearAppInitiatedSystemUIPresentationSuppression()
        #expect(!state.isAppSwitcherCoverSuppressedForSystemUI)
    }

    @Test func localFirstSyncDiagnosticsPersistInSettings() async throws {
        let defaults = try #require(UserDefaults(suiteName: "ActualistTests.\(UUID().uuidString)"))
        let store = AppSettingsStore(defaults: defaults)
        let event = LocalFirstSyncDebugEvent(
            id: UUID(),
            date: Date(timeIntervalSince1970: 1_788_000_000),
            outcome: .failed,
            pendingBefore: 5,
            uploadedCount: 0,
            downloadedCount: 0,
            pendingAfter: 5,
            message: ActualAPIError.transport(.notConnectedToInternet).localizedDescription
        )
        var settings = AppSettings()
        settings.localFirstSyncDebug = LocalFirstSyncDebugInfo(totalEventCount: 1, recentEvents: [event])

        store.save(settings)

        #expect(store.load().localFirstSyncDebug == settings.localFirstSyncDebug)
    }

    @Test func newRejectedSyncEventPersistsAppOwnedWording() throws {
        let defaults = try #require(UserDefaults(suiteName: "ActualistTests.\(UUID().uuidString)"))
        let settingsStore = AppSettingsStore(defaults: defaults)
        let state = AppState(settingsStore: settingsStore)
        let error = ActualAPIError.serverRejected(status: 500, reason: .unknown)
        state.localFirstStore.recordSyncDebugEvent(
            outcome: .failed, pendingBefore: 3, pendingAfter: 3,
            message: SafeSyncDiagnostic.description(for: error), endpoint: .primary
        )
        state.syncDebugHistory.flush()
        let loaded = settingsStore.load().localFirstSyncDebug
        #expect(loaded.totalEventCount == 1)
        #expect(loaded.recentEvents.first?.pendingBefore == 3)
        #expect(loaded.recentEvents.first?.endpoint == .primary)
        #expect(loaded.recentEvents.first?.message == ActualServerErrorCategory.unknown.description)
        #expect(!String(reflecting: error).contains("unlabeled-token-qq7"))
    }

    @Test func backgroundBankSyncPreferencePersistsWithoutRetiredExperimentState() throws {
        let defaults = try #require(UserDefaults(suiteName: "ActualistTests.\(UUID().uuidString)"))
        let store = AppSettingsStore(defaults: defaults)

        for isEnabled in [true, false] {
            let settings = AppSettings(simplefinBackgroundSyncEnabled: isEnabled)
            store.save(settings)

            #expect(store.load().simplefinBackgroundSyncEnabled == isEnabled)
            let data = try JSONEncoder.actual.encode(settings)
            let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(object["enabledExperimentalFeatures"] == nil)
        }
    }

    @Test func retiredExperimentalFlagsNeverOverrideBackgroundBankSyncOrUnrelatedPreferences() throws {
        let payloads: [(String, Bool)] = [
            (#"{"shortcutsEnabled":false,"backgroundTransactionRefreshEnabled":true,"simplefinBackgroundSyncEnabled":true}"#, true),
            (#"{"shortcutsEnabled":false,"backgroundTransactionRefreshEnabled":true,"simplefinBackgroundSyncEnabled":true,"enabledExperimentalFeatures":[]}"#, true),
            (#"{"shortcutsEnabled":false,"backgroundTransactionRefreshEnabled":true,"simplefinBackgroundSyncEnabled":true,"enabledExperimentalFeatures":["retiredFeature"]}"#, true),
            (#"{"shortcutsEnabled":false,"backgroundTransactionRefreshEnabled":true,"simplefinBackgroundSyncEnabled":true,"enabledExperimentalFeatures":["bankSync"]}"#, true),
            (#"{"shortcutsEnabled":false,"backgroundTransactionRefreshEnabled":true,"simplefinBackgroundSyncEnabled":false}"#, false),
            (#"{"shortcutsEnabled":false,"backgroundTransactionRefreshEnabled":true,"simplefinBackgroundSyncEnabled":false,"enabledExperimentalFeatures":[]}"#, false),
            (#"{"shortcutsEnabled":false,"backgroundTransactionRefreshEnabled":true,"simplefinBackgroundSyncEnabled":false,"enabledExperimentalFeatures":["retiredFeature"]}"#, false),
            (#"{"shortcutsEnabled":false,"backgroundTransactionRefreshEnabled":true,"simplefinBackgroundSyncEnabled":false,"enabledExperimentalFeatures":["bankSync"]}"#, false)
        ]

        for (payload, expectedBackgroundBankSync) in payloads {
            let settings = try JSONDecoder.actual.decode(
                AppSettings.self,
                from: Data(payload.utf8)
            )
            #expect(settings.simplefinBackgroundSyncEnabled == expectedBackgroundBankSync)
            #expect(settings.backgroundTransactionRefreshEnabled)
            #expect(!settings.shortcutsEnabled)
        }
    }

    @Test func backgroundBankSyncAndAlertsIndependentlyRequestBackgroundRefresh() {
        var settings = AppSettings()

        #expect(!settings.simplefinBackgroundSyncEnabled)
        #expect(!settings.wantsBackgroundAppRefresh)

        settings.simplefinBackgroundSyncEnabled = true
        #expect(settings.wantsBackgroundAppRefresh)

        settings.backgroundTransactionRefreshEnabled = true
        #expect(settings.wantsBackgroundAppRefresh)

        settings.simplefinBackgroundSyncEnabled = false
        #expect(settings.wantsBackgroundAppRefresh)

        settings.backgroundTransactionRefreshEnabled = false
        #expect(!settings.wantsBackgroundAppRefresh)
    }

    /// Settings saved before background settings were kept per budget give
    /// theirs to the selected budget. A saved map is read as it is, and a
    /// malformed value is read leniently.
    @Test(arguments: [
        (#"{"selectedBudgetID":"group-1","backgroundTransactionRefreshEnabled":true,"simplefinBackgroundSyncEnabled":false}"#,
         ["group-1": BackgroundPreferences(transactionAlertsEnabled: true)]),
        (#"{"backgroundTransactionRefreshEnabled":true,"simplefinBackgroundSyncEnabled":true}"#,
         [:]),
        (#"{"selectedBudgetID":"group-1","simplefinBackgroundSyncEnabled":true,"backgroundPreferencesByBudgetID":{"group-1":{"bankSyncEnabled":true},"group-2":{"transactionAlertsEnabled":"yes"}}}"#,
         ["group-1": BackgroundPreferences(bankSyncEnabled: true), "group-2": BackgroundPreferences()]),
        (#"{"selectedBudgetID":"group-1","simplefinBackgroundSyncEnabled":true,"backgroundPreferencesByBudgetID":[]}"#,
         ["group-1": BackgroundPreferences(bankSyncEnabled: true)])
    ])
    func backgroundSettingsMoveIntoTheSelectedBudget(json: String, expected: [String: BackgroundPreferences]) throws {
        let settings = try JSONDecoder.actual.decode(AppSettings.self, from: Data(json.utf8))
        #expect(settings.backgroundPreferencesByBudgetID == expected)

        let reloaded = try JSONDecoder.actual.decode(AppSettings.self, from: JSONEncoder.actual.encode(settings))
        #expect(reloaded == settings)
    }

    @Test func reportCardOrderPersistsAndRepairsMissingCards() throws {
        let defaults = try #require(UserDefaults(suiteName: "ActualistTests.\(UUID().uuidString)"))
        let store = AppSettingsStore(defaults: defaults)
        let customOrder = Array(ReportCardOrderPreference.defaultOrder.reversed())
        let settings = AppSettings(reportCardOrder: customOrder)

        store.save(settings)

        #expect(store.load().reportCardOrder == customOrder)

        let partialData = Data(#"{"reportCardOrder":["cashFlow","unknown","cashFlow"]}"#.utf8)
        let repaired = try JSONDecoder.actual.decode(AppSettings.self, from: partialData)
        #expect(repaired.reportCardOrder.first == .cashFlow)
        #expect(repaired.reportCardOrder.count == ReportCardKind.allCases.count)
        #expect(Set(repaired.reportCardOrder) == Set(ReportCardKind.allCases))
    }
}
