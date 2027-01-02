import Foundation
import Testing
@testable import Actualist

struct AppSettingsLenientDecodingTests {
    private let key = "actualist.settings.v1"

    private func makeDefaults() throws -> UserDefaults {
        try #require(UserDefaults(suiteName: "ActualistTests.Lenient.\(UUID().uuidString)"))
    }

    @Test func oneBadFieldKeepsServerAndBudgetSelection() throws {
        let defaults = try makeDefaults()
        let json = """
        {
          "localFirstServerURLString": "https://sync.example",
          "selectedBudgetID": "group-1",
          "selectedLocalFirstFileID": "file-1",
          "theme": "no-such-theme",
          "backgroundRefreshDebug": "not an object",
          "shortcutsEnabled": "yes",
          "showTotalAssigned": true,
          "defaultSpendingFilterIDByBudgetID": ["filter"],
          "rememberedReportFiltersByBudgetID": {"group-1": {"cashFlow": 7}},
          "serverBudgetList": {"serverURLString": "https://sync.example", "budgets": "not a list"}
        }
        """
        defaults.set(Data(json.utf8), forKey: key)

        let settings = AppSettingsStore(defaults: defaults).load()

        #expect(settings.localFirstServerURLString == "https://sync.example")
        #expect(settings.selectedBudgetID == "group-1")
        #expect(settings.selectedLocalFirstFileID == "file-1")
        #expect(settings.theme == .actualPurple)
        #expect(settings.backgroundRefreshDebug == BackgroundRefreshDebugInfo())
        #expect(settings.shortcutsEnabled)
        #expect(settings.showTotalAssigned)
        #expect(settings.defaultSpendingFilterIDByBudgetID.isEmpty)
        #expect(settings.rememberedReportFiltersByBudgetID.isEmpty)
        #expect(settings.serverBudgetList == nil)
        #expect(defaults.data(forKey: AppSettingsStore.corruptBackupKey) == nil)
    }

    /// An unreadable selection field drops the whole selection, not just that
    /// field; the other settings are kept. A null field is merely absent.
    @Test(arguments: [
        ("selectedBudgetName", "7", false),
        ("selectedLocalFirstFileID", #"["file-1"]"#, false),
        ("selectedLocalFirstGroupID", #"{"id": "group-1"}"#, false),
        ("selectedLocalFirstGroupID", "null", true)
    ])
    func unreadableSelectionFieldDropsTheWholeSelection(key badKey: String, value: String, selectionSurvives: Bool) throws {
        let defaults = try makeDefaults()
        var fields = [
            "selectedBudgetID": #""group-1""#,
            "selectedBudgetName": #""Budget""#,
            "selectedLocalFirstFileID": #""file-1""#,
            "selectedLocalFirstGroupID": #""group-1""#
        ]
        fields[badKey] = value
        let selection = fields.map { "\"\($0.key)\": \($0.value)" }.joined(separator: ",")
        let json = #"{"localFirstServerURLString": "https://sync.example", "showTotalAssigned": true, \#(selection)}"#
        defaults.set(Data(json.utf8), forKey: key)

        let settings = AppSettingsStore(defaults: defaults).load()

        #expect(settings.localFirstServerURLString == "https://sync.example")
        #expect(settings.showTotalAssigned)
        #expect(settings.selectedBudgetID == (selectionSurvives ? "group-1" : nil))
        #expect(settings.selectedBudgetName == (selectionSurvives ? "Budget" : nil))
        #expect(settings.selectedLocalFirstFileID == (selectionSurvives ? "file-1" : nil))
        #expect(settings.selectedLocalFirstGroupID == nil)
    }

    @Test func devShareLinkToggleRoundTripsAndDefaultsOff() throws {
        let defaults = try makeDefaults()
        let store = AppSettingsStore(defaults: defaults)
        #expect(!store.load().devSharesAppStoreLinks)

        var settings = store.load()
        settings.devSharesAppStoreLinks = true
        store.save(settings)
        #expect(AppSettingsStore(defaults: defaults).load().devSharesAppStoreLinks)
    }

    @Test func malformedSyncDebugBlobDoesNotResetSettings() throws {
        let defaults = try makeDefaults()
        let json = """
        {
          "localFirstServerURLString": "https://sync.example",
          "selectedBudgetID": "group-1",
          "localFirstSyncDebug": {"totalEventCount": 1, "recentEvents": [{"id": "bad"}]}
        }
        """
        defaults.set(Data(json.utf8), forKey: key)

        let settings = AppSettingsStore(defaults: defaults).load()

        #expect(settings.localFirstServerURLString == "https://sync.example")
        #expect(settings.selectedBudgetID == "group-1")
        #expect(settings.localFirstSyncDebug == LocalFirstSyncDebugInfo())
        // Settings saved before the budget list was kept have none.
        #expect(settings.serverBudgetList == nil)
    }

    @Test func nonJSONBlobIsBackedUpAndNotOverwrittenByLaterCorruption() throws {
        let defaults = try makeDefaults()
        let store = AppSettingsStore(defaults: defaults)
        let first = Data("not json at all".utf8)
        defaults.set(first, forKey: key)

        #expect(store.load() == AppSettings())
        #expect(defaults.data(forKey: AppSettingsStore.corruptBackupKey) == first)

        store.save(AppSettings(localFirstServerURLString: "https://new.example"))
        #expect(defaults.data(forKey: AppSettingsStore.corruptBackupKey) == first)

        defaults.set(Data("second corruption".utf8), forKey: key)
        _ = store.load()
        #expect(defaults.data(forKey: AppSettingsStore.corruptBackupKey) == first)
    }
}
