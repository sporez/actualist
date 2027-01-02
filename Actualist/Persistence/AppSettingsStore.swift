import Foundation

enum AppSwitcherPrivacyMode: String, Codable, CaseIterable, Identifiable {
    case off
    case whenBackgrounded
    case always

    var id: String { rawValue }

    var title: String {
        switch self {
        case .off: "Off"
        case .whenBackgrounded: "When Backgrounded"
        case .always: "Always"
        }
    }

    var detail: String {
        switch self {
        case .off:
            "Never hide amounts in the app switcher."
        case .whenBackgrounded:
            "Hide amounts when you leave Actualist."
        case .always:
            "Also hide amounts when Control Center or a system prompt appears."
        }
    }
}

struct AppSettings: Codable, Equatable {
    var localFirstServerURLString: String = ""
    var fallbackServerURLString: String = ""
    var selectedBudgetID: String?
    var selectedBudgetName: String?
    var selectedLocalFirstFileID: String?
    var selectedLocalFirstGroupID: String?
    /// The fixed theme, and the one older builds read.
    var theme: ActualistThemeOption = .actualPurple
    /// Match System's Light and Dark Themes; `nil` means Match System is off.
    var systemThemes: SystemThemePair?
    var displayDensity: ActualistDisplayDensity = .compact
    var monthDisplayPreference: MonthDisplayPreference = .automatic
    var greenIncomeTransactionAmountsEnabled: Bool = false
    var includeCarryoverCategoriesInOverspentAlerts: Bool = false
    var showTotalAssigned: Bool = false
    var monthSwipingEnabled: Bool = false
    var hideCarryoverArrows: Bool = false
    var showHiddenCategories: Bool = false
    var randomizedDisplayValuesEnabled: Bool = false
    var shortcutsEnabled: Bool = true
    /// Consent for the "(Allow While Locked)" add-only Shortcuts actions.
    /// Enabling it promotes Keychain items to after-first-unlock.
    var shortcutsLockedLoggingEnabled: Bool = false
    var appSwitcherPrivacyMode: AppSwitcherPrivacyMode = .whenBackgrounded
    var accountOrderByBudgetID: [String: [String]] = [:]
    var defaultAccountIDByBudgetID: [String: String] = [:]
    /// Wallet import: budget → FinanceKit account ID → Actual account ID.
    /// Device-local, because FinanceKit IDs differ on every device.
    var walletAccountLinksByBudgetID: [String: [String: String]] = [:]
    var categoryGroupExpansionByBudgetID: [String: BudgetGroupExpansion] = [:]
    /// The saved filter Spending opens with: budget → saved filter ID. Only the ID, so the list
    /// follows the filter as it is now.
    var defaultSpendingFilterIDByBudgetID: [String: String] = [:]
    /// Budget → `ReportCardKind` raw value → the filters that report opens with.
    var rememberedReportFiltersByBudgetID: [String: [String: RememberedReportFilters]] = [:]
    var reportCardOrder: [ReportCardKind] = ReportCardOrderPreference.defaultOrder
    var backgroundTransactionRefreshEnabled: Bool = false
    /// Optional background bank sync for every provider (SimpleFIN and
    /// Enable Banking). Default off; the toggle is consent to auto-apply
    /// bank downloads after a background `/sync/sync`. The name predates
    /// Enable Banking and stays, so stored settings keep decoding. SimpleFIN
    /// may use the key saved on this device; demo mode never runs it. New
    /// Transaction Alerts do not depend on this flag.
    var simplefinBackgroundSyncEnabled: Bool = false
    /// Each budget's alerts and Background Bank Sync. The two flags above are
    /// the selected budget's copy, which background work reads;
    /// `selectBudget(_:)` loads them and the toggles write both.
    var backgroundPreferencesByBudgetID: [String: BackgroundPreferences] = [:]
    /// Dev install only: share App Store links (`/t`) instead of `/dev/t`, so
    /// a recipient without the Dev app can open them.
    var devSharesAppStoreLinks: Bool = false
    var backgroundRefreshDebug = BackgroundRefreshDebugInfo()
    var localFirstSyncDebug = LocalFirstSyncDebugInfo()
    var pendingNewTransactionIDsByAccount: [String: [String]] = [:]
    /// The server's budget list as last received (`ServerBudgetListCoordinator`).
    var serverBudgetList: SavedServerBudgetList?

    init(
        localFirstServerURLString: String = "",
        fallbackServerURLString: String = "",
        selectedBudgetID: String? = nil,
        selectedBudgetName: String? = nil,
        selectedLocalFirstFileID: String? = nil,
        selectedLocalFirstGroupID: String? = nil,
        theme: ActualistThemeOption = .actualPurple,
        systemThemes: SystemThemePair? = nil,
        displayDensity: ActualistDisplayDensity = .compact,
        monthDisplayPreference: MonthDisplayPreference = .automatic,
        greenIncomeTransactionAmountsEnabled: Bool = false,
        includeCarryoverCategoriesInOverspentAlerts: Bool = false,
        showTotalAssigned: Bool = false,
        monthSwipingEnabled: Bool = false,
        hideCarryoverArrows: Bool = false,
        showHiddenCategories: Bool = false,
        randomizedDisplayValuesEnabled: Bool = false,
        shortcutsEnabled: Bool = true,
        shortcutsLockedLoggingEnabled: Bool = false,
        appSwitcherPrivacyMode: AppSwitcherPrivacyMode = .whenBackgrounded,
        accountOrderByBudgetID: [String: [String]] = [:],
        defaultAccountIDByBudgetID: [String: String] = [:],
        walletAccountLinksByBudgetID: [String: [String: String]] = [:],
        categoryGroupExpansionByBudgetID: [String: BudgetGroupExpansion] = [:],
        defaultSpendingFilterIDByBudgetID: [String: String] = [:],
        rememberedReportFiltersByBudgetID: [String: [String: RememberedReportFilters]] = [:],
        reportCardOrder: [ReportCardKind] = ReportCardOrderPreference.defaultOrder,
        backgroundTransactionRefreshEnabled: Bool = false,
        simplefinBackgroundSyncEnabled: Bool = false,
        backgroundPreferencesByBudgetID: [String: BackgroundPreferences] = [:],
        backgroundRefreshDebug: BackgroundRefreshDebugInfo = BackgroundRefreshDebugInfo(),
        localFirstSyncDebug: LocalFirstSyncDebugInfo = LocalFirstSyncDebugInfo(),
        pendingNewTransactionIDsByAccount: [String: [String]] = [:],
        serverBudgetList: SavedServerBudgetList? = nil
    ) {
        self.localFirstServerURLString = localFirstServerURLString
        self.fallbackServerURLString = fallbackServerURLString
        self.selectedBudgetID = selectedBudgetID
        self.selectedBudgetName = selectedBudgetName
        self.selectedLocalFirstFileID = selectedLocalFirstFileID
        self.selectedLocalFirstGroupID = selectedLocalFirstGroupID
        self.theme = theme
        self.systemThemes = systemThemes
        self.displayDensity = displayDensity
        self.monthDisplayPreference = monthDisplayPreference
        self.greenIncomeTransactionAmountsEnabled = greenIncomeTransactionAmountsEnabled
        self.includeCarryoverCategoriesInOverspentAlerts = includeCarryoverCategoriesInOverspentAlerts
        self.showTotalAssigned = showTotalAssigned
        self.monthSwipingEnabled = monthSwipingEnabled
        self.hideCarryoverArrows = hideCarryoverArrows
        self.showHiddenCategories = showHiddenCategories
        self.randomizedDisplayValuesEnabled = randomizedDisplayValuesEnabled
        self.shortcutsEnabled = shortcutsEnabled
        self.shortcutsLockedLoggingEnabled = shortcutsLockedLoggingEnabled
        self.appSwitcherPrivacyMode = appSwitcherPrivacyMode
        self.accountOrderByBudgetID = accountOrderByBudgetID
        self.defaultAccountIDByBudgetID = defaultAccountIDByBudgetID
        self.walletAccountLinksByBudgetID = walletAccountLinksByBudgetID
        self.categoryGroupExpansionByBudgetID = categoryGroupExpansionByBudgetID
        self.defaultSpendingFilterIDByBudgetID = defaultSpendingFilterIDByBudgetID
        self.rememberedReportFiltersByBudgetID = rememberedReportFiltersByBudgetID
        self.reportCardOrder = ReportCardOrderPreference.normalized(reportCardOrder)
        self.backgroundTransactionRefreshEnabled = backgroundTransactionRefreshEnabled
        self.simplefinBackgroundSyncEnabled = simplefinBackgroundSyncEnabled
        self.backgroundPreferencesByBudgetID = backgroundPreferencesByBudgetID
        self.backgroundRefreshDebug = backgroundRefreshDebug
        self.localFirstSyncDebug = localFirstSyncDebug
        self.pendingNewTransactionIDsByAccount = pendingNewTransactionIDsByAccount
        self.serverBudgetList = serverBudgetList
    }

    /// A mistyped or unknown value in one field falls back to that field's
    /// default instead of discarding the whole settings blob.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        localFirstServerURLString = container.lenient(String.self, forKey: .localFirstServerURLString) ?? ""
        fallbackServerURLString = container.lenient(String.self, forKey: .fallbackServerURLString) ?? ""
        // The four selection fields describe one budget, so they decode as one
        // unit: if any is unreadable the selection is absent, not torn into a
        // partial one that restore would send to discovery.
        let selection = container.selectedBudgetFields(
            .selectedBudgetID, .selectedBudgetName, .selectedLocalFirstFileID, .selectedLocalFirstGroupID
        )
        selectedBudgetID = selection?[0]
        selectedBudgetName = selection?[1]
        selectedLocalFirstFileID = selection?[2]
        selectedLocalFirstGroupID = selection?[3]
        theme = container.lenient(ActualistThemeOption.self, forKey: .theme) ?? .actualPurple
        systemThemes = container.lenient(SystemThemePair.self, forKey: .systemThemes)
        displayDensity = container.lenient(ActualistDisplayDensity.self, forKey: .displayDensity) ?? .compact
        monthDisplayPreference = container.lenient(MonthDisplayPreference.self, forKey: .monthDisplayPreference) ?? .automatic
        greenIncomeTransactionAmountsEnabled = container.lenient(
            Bool.self,
            forKey: .greenIncomeTransactionAmountsEnabled
        ) ?? false
        includeCarryoverCategoriesInOverspentAlerts = container.lenient(
            Bool.self,
            forKey: .includeCarryoverCategoriesInOverspentAlerts
        ) ?? false
        showTotalAssigned = container.lenient(
            Bool.self,
            forKey: .showTotalAssigned
        ) ?? false
        monthSwipingEnabled = container.lenient(Bool.self, forKey: .monthSwipingEnabled) ?? false
        hideCarryoverArrows = container.lenient(
            Bool.self,
            forKey: .hideCarryoverArrows
        ) ?? false
        showHiddenCategories = container.lenient(
            Bool.self,
            forKey: .showHiddenCategories
        ) ?? false
        randomizedDisplayValuesEnabled = container.lenient(
            Bool.self,
            forKey: .randomizedDisplayValuesEnabled
        ) ?? false
        shortcutsEnabled = container.lenient(
            Bool.self,
            forKey: .shortcutsEnabled
        ) ?? true
        shortcutsLockedLoggingEnabled = container.lenient(
            Bool.self,
            forKey: .shortcutsLockedLoggingEnabled
        ) ?? false
        appSwitcherPrivacyMode = container.lenient(
            AppSwitcherPrivacyMode.self,
            forKey: .appSwitcherPrivacyMode
        ) ?? .whenBackgrounded
        accountOrderByBudgetID = container.lenient(
            [String: [String]].self,
            forKey: .accountOrderByBudgetID
        ) ?? [:]
        defaultAccountIDByBudgetID = container.lenient(
            [String: String].self,
            forKey: .defaultAccountIDByBudgetID
        ) ?? [:]
        walletAccountLinksByBudgetID = container.lenient(
            [String: [String: String]].self,
            forKey: .walletAccountLinksByBudgetID
        ) ?? [:]
        categoryGroupExpansionByBudgetID = container.lenient(
            [String: BudgetGroupExpansion].self,
            forKey: .categoryGroupExpansionByBudgetID
        ) ?? [:]
        defaultSpendingFilterIDByBudgetID = container.lenient(
            [String: String].self,
            forKey: .defaultSpendingFilterIDByBudgetID
        ) ?? [:]
        rememberedReportFiltersByBudgetID = container.lenient(
            [String: [String: RememberedReportFilters]].self,
            forKey: .rememberedReportFiltersByBudgetID
        ) ?? [:]
        let persistedReportCardOrder = container.lenient(
            [String].self,
            forKey: .reportCardOrder
        ) ?? []
        reportCardOrder = ReportCardOrderPreference.normalized(
            persistedReportCardOrder.compactMap(ReportCardKind.init(rawValue:))
        )
        backgroundTransactionRefreshEnabled = container.lenient(
            Bool.self,
            forKey: .backgroundTransactionRefreshEnabled
        ) ?? false
        simplefinBackgroundSyncEnabled = container.lenient(
            Bool.self,
            forKey: .simplefinBackgroundSyncEnabled
        ) ?? false
        devSharesAppStoreLinks = container.lenient(Bool.self, forKey: .devSharesAppStoreLinks) ?? false
        backgroundRefreshDebug = container.lenient(
            BackgroundRefreshDebugInfo.self,
            forKey: .backgroundRefreshDebug
        ) ?? BackgroundRefreshDebugInfo()
        localFirstSyncDebug = container.lenient(
            LocalFirstSyncDebugInfo.self,
            forKey: .localFirstSyncDebug
        ) ?? LocalFirstSyncDebugInfo()
        pendingNewTransactionIDsByAccount = container.lenient(
            [String: [String]].self,
            forKey: .pendingNewTransactionIDsByAccount
        ) ?? [:]
        serverBudgetList = container.lenient(SavedServerBudgetList.self, forKey: .serverBudgetList)
        // Settings saved before the map held one pair for every budget: it
        // becomes the selected budget's.
        backgroundPreferencesByBudgetID = container.lenient(
            [String: BackgroundPreferences].self,
            forKey: .backgroundPreferencesByBudgetID
        ) ?? selectedBudgetID.map { [$0: backgroundPreferences] } ?? [:]
    }

    /// The one value every theme reader uses.
    var appearance: ActualistAppearance {
        systemThemes.map(ActualistAppearance.matchingSystem) ?? .fixed(theme)
    }

    /// BGAppRefresh stays registered for alerts or background bank auto-apply.
    /// Alerts do not depend on Bank Sync.
    var wantsBackgroundAppRefresh: Bool {
        backgroundTransactionRefreshEnabled || simplefinBackgroundSyncEnabled
    }

    /// The selected budget's background settings.
    var backgroundPreferences: BackgroundPreferences {
        BackgroundPreferences(
            transactionAlertsEnabled: backgroundTransactionRefreshEnabled,
            bankSyncEnabled: simplefinBackgroundSyncEnabled
        )
    }

    /// Saves one budget's background settings. The selected budget's take
    /// effect at once; another budget's wait until it is selected.
    mutating func setBackgroundPreferences(_ preferences: BackgroundPreferences, budgetID: String) {
        backgroundPreferencesByBudgetID[budgetID] = preferences
        if budgetID == selectedBudgetID { useBackgroundPreferences(preferences) }
    }

    /// A server change, erase or demo forgets every budget's background settings.
    mutating func clearBackgroundPreferences() {
        backgroundPreferencesByBudgetID = [:]
        useBackgroundPreferences(BackgroundPreferences())
    }

    private mutating func useBackgroundPreferences(_ preferences: BackgroundPreferences) {
        backgroundTransactionRefreshEnabled = preferences.transactionAlertsEnabled
        simplefinBackgroundSyncEnabled = preferences.bankSyncEnabled
    }

    /// Makes `budget` the selection; nil clears it. A sync reset on the server
    /// gives the same file a new budget ID; the settings kept per budget then
    /// move to it. Nothing moves for another file. Another budget brings its
    /// own background settings, off when it has none. With no selection,
    /// background work stays off.
    mutating func selectBudget(_ budget: ActualBudget?, replacing requested: ActualBudget? = nil) {
        let previousID = selectedBudgetID
        // A stale picker entry may belong to a different file than the outgoing selection.
        let oldID = requested?.syncID ?? previousID
        if let budget, let oldID, oldID != budget.syncID,
           let fileID = requested?.localFirstFileID ?? selectedLocalFirstFileID, fileID == budget.localFirstFileID {
            movePerBudgetEntries(from: oldID, to: budget.syncID)
        }
        selectedBudgetID = budget?.syncID
        selectedBudgetName = budget?.name
        selectedLocalFirstFileID = budget?.localFirstFileID
        selectedLocalFirstGroupID = budget?.groupId
        if selectedBudgetID != previousID {
            let preferences = selectedBudgetID.flatMap { backgroundPreferencesByBudgetID[$0] }
            useBackgroundPreferences(preferences ?? BackgroundPreferences())
        }
    }

    /// An erase forgets how every budget was arranged and filtered on this device.
    mutating func clearBudgetViewPreferences() {
        accountOrderByBudgetID = [:]
        defaultAccountIDByBudgetID = [:]
        categoryGroupExpansionByBudgetID = [:]
        defaultSpendingFilterIDByBudgetID = [:]
        rememberedReportFiltersByBudgetID = [:]
    }

    private mutating func movePerBudgetEntries(from oldID: String, to newID: String) {
        func move<Value>(_ entries: inout [String: Value]) {
            if let entry = entries.removeValue(forKey: oldID) { entries[newID] = entry }
        }
        move(&accountOrderByBudgetID)
        move(&defaultAccountIDByBudgetID)
        move(&walletAccountLinksByBudgetID)
        move(&categoryGroupExpansionByBudgetID)
        move(&defaultSpendingFilterIDByBudgetID)
        move(&rememberedReportFiltersByBudgetID)
        move(&backgroundPreferencesByBudgetID)
        // Keyed by `<budget ID>|<account ID>`.
        for (key, transactionIDs) in pendingNewTransactionIDsByAccount where key.hasPrefix("\(oldID)|") {
            pendingNewTransactionIDsByAccount[key] = nil
            pendingNewTransactionIDsByAccount[newID + key.dropFirst(oldID.count)] = transactionIDs
        }
    }

    /// The installation whose link form a shared transaction uses.
    func shareLinkInstallation(current: AppInstallationIdentity = .current) -> AppInstallationIdentity {
        current == .development && devSharesAppStoreLinks ? .production : current
    }
}

/// The server's budget list and the server it came from. Each entry holds a
/// budget's IDs, name and state only; nothing that opens it.
struct SavedServerBudgetList: Codable, Equatable {
    let serverURLString: String
    let budgets: [ActualBudget]
}

/// One budget's background work. Both are off until turned on for that budget.
struct BackgroundPreferences: Codable, Equatable {
    var transactionAlertsEnabled = false
    var bankSyncEnabled = false

    init(transactionAlertsEnabled: Bool = false, bankSyncEnabled: Bool = false) {
        self.transactionAlertsEnabled = transactionAlertsEnabled
        self.bankSyncEnabled = bankSyncEnabled
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        transactionAlertsEnabled = container.lenient(Bool.self, forKey: .transactionAlertsEnabled) ?? false
        bankSyncEnabled = container.lenient(Bool.self, forKey: .bankSyncEnabled) ?? false
    }
}

struct BackgroundRefreshDebugInfo: Codable, Equatable {
    var totalWakeCount: Int = 0
    var recentRuns: [BackgroundRefreshDebugRun] = []
    var totalScheduleAttemptCount: Int = 0
    var recentScheduleAttempts: [BackgroundRefreshScheduleAttempt] = []
    var recentPendingIDClears: [BackgroundPendingIDClearEvent] = []

    private enum CodingKeys: String, CodingKey {
        case totalWakeCount, recentRuns, totalScheduleAttemptCount, recentScheduleAttempts
        case recentPendingIDClears
    }

    init(
        totalWakeCount: Int = 0,
        recentRuns: [BackgroundRefreshDebugRun] = [],
        totalScheduleAttemptCount: Int = 0,
        recentScheduleAttempts: [BackgroundRefreshScheduleAttempt] = [],
        recentPendingIDClears: [BackgroundPendingIDClearEvent] = []
    ) {
        self.totalWakeCount = totalWakeCount
        self.recentRuns = recentRuns
        self.totalScheduleAttemptCount = totalScheduleAttemptCount
        self.recentScheduleAttempts = recentScheduleAttempts
        self.recentPendingIDClears = recentPendingIDClears
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        totalWakeCount = try container.decodeIfPresent(Int.self, forKey: .totalWakeCount) ?? 0
        recentRuns = try container.decodeIfPresent([BackgroundRefreshDebugRun].self, forKey: .recentRuns) ?? []
        totalScheduleAttemptCount = try container.decodeIfPresent(Int.self, forKey: .totalScheduleAttemptCount) ?? 0
        recentScheduleAttempts = try container.decodeIfPresent(
            [BackgroundRefreshScheduleAttempt].self,
            forKey: .recentScheduleAttempts
        ) ?? []
        recentPendingIDClears = try container.decodeIfPresent(
            [BackgroundPendingIDClearEvent].self,
            forKey: .recentPendingIDClears
        ) ?? []
    }
}

struct BackgroundPendingIDClearEvent: Codable, Equatable, Identifiable {
    enum Scope: String, Codable, Equatable, Sendable {
        case account
        case budget
    }

    let id: UUID
    let date: Date
    let scope: Scope
    let clearedCount: Int
}

struct BackgroundRefreshDebugRun: Codable, Equatable, Identifiable {
    let id: UUID
    var wakeDate: Date
    var completionDate: Date?
    var succeeded: Bool?
    var message: String
    var diagnosticDetails: BackgroundRefreshDiagnosticDetails? = nil
}

struct BackgroundRefreshScheduleAttempt: Codable, Equatable, Identifiable {
    let id: UUID
    var date: Date
    var earliestBeginDate: Date?
    var succeeded: Bool
    var message: String
}

struct LocalFirstSyncDebugInfo: Codable, Equatable {
    var totalEventCount: Int = 0
    var recentEvents: [LocalFirstSyncDebugEvent] = []
}

struct LocalFirstSyncDebugEvent: Codable, Equatable, Identifiable, Sendable {
    enum Outcome: String, Codable, Equatable, Sendable {
        case queued
        case succeeded
        case failed
    }

    /// Which server endpoint a sync attempt used. `nil` for events that are
    /// not a server round-trip (e.g. a local queue event).
    enum Endpoint: String, Codable, Equatable, Sendable {
        case primary
        case fallback
    }

    let id: UUID
    let date: Date
    let outcome: Outcome
    let pendingBefore: Int
    let uploadedCount: Int
    let downloadedCount: Int
    let pendingAfter: Int
    let message: String
    let endpoint: Endpoint?

    var diagnosticMessage: String {
        SafeSyncDiagnostic.eventMessage(message, outcome: outcome)
    }

    init(
        id: UUID,
        date: Date,
        outcome: Outcome,
        pendingBefore: Int,
        uploadedCount: Int,
        downloadedCount: Int,
        pendingAfter: Int,
        message: String,
        endpoint: Endpoint? = nil
    ) {
        self.id = id
        self.date = date
        self.outcome = outcome
        self.pendingBefore = pendingBefore
        self.uploadedCount = uploadedCount
        self.downloadedCount = downloadedCount
        self.pendingAfter = pendingAfter
        self.message = message
        self.endpoint = endpoint
    }

    private enum CodingKeys: String, CodingKey {
        case id, date, outcome, pendingBefore, uploadedCount, downloadedCount
        case pendingAfter, message, endpoint
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        date = try container.decode(Date.self, forKey: .date)
        outcome = try container.decode(Outcome.self, forKey: .outcome)
        pendingBefore = try container.decode(Int.self, forKey: .pendingBefore)
        uploadedCount = try container.decode(Int.self, forKey: .uploadedCount)
        downloadedCount = try container.decode(Int.self, forKey: .downloadedCount)
        pendingAfter = try container.decode(Int.self, forKey: .pendingAfter)
        // Older releases persisted free-form server responses. Decode the
        // metadata, but never expose their untrusted message again.
        let storedMessage = try container.decode(String.self, forKey: .message)
        message = SafeSyncDiagnostic.eventMessage(storedMessage, outcome: outcome)
        endpoint = try container.decodeIfPresent(Endpoint.self, forKey: .endpoint)
    }
}

private extension KeyedDecodingContainer {
    func lenient<T: Decodable>(_ type: T.Type, forKey key: Key) -> T? {
        (try? decodeIfPresent(type, forKey: key)) ?? nil
    }

    /// The given string fields in order (nil for an absent one), or nil when
    /// any of them is present but unreadable.
    func selectedBudgetFields(_ keys: Key...) -> [String?]? {
        var values: [String?] = []
        for key in keys {
            do {
                values.append(try decodeIfPresent(String.self, forKey: key))
            } catch {
                return nil
            }
        }
        return values
    }
}

struct AppSettingsStore {
    @MainActor
    static let live = AppSettingsStore(defaults: .standard)

    let defaults: UserDefaults
    private let key = "actualist.settings.v1"

    /// Holds the first blob that could not be read as a settings object so a
    /// later save cannot destroy the only copy.
    static let corruptBackupKey = "actualist.settings.v1.corrupt-backup"

    /// Sync debug history lives under its own key so recording an event does
    /// not re-encode and save every other setting.
    static let syncDebugHistoryKey = "actualist.syncDebugHistory.v1"

    func load() -> AppSettings {
        var settings = AppSettings()
        if let data = defaults.data(forKey: key) {
            guard let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) else {
                if defaults.data(forKey: Self.corruptBackupKey) == nil {
                    defaults.set(data, forKey: Self.corruptBackupKey)
                }
                return AppSettings()
            }
            settings = decoded
        }

        if let history = loadSyncDebugHistory() {
            settings.localFirstSyncDebug = history
        } else if settings.localFirstSyncDebug != LocalFirstSyncDebugInfo() {
            // One-time migration: history used to live inside the settings blob.
            saveSyncDebugHistory(settings.localFirstSyncDebug)
        }
        return settings
    }

    func loadSyncDebugHistory() -> LocalFirstSyncDebugInfo? {
        defaults.data(forKey: Self.syncDebugHistoryKey)
            .flatMap { try? JSONDecoder().decode(LocalFirstSyncDebugInfo.self, from: $0) }
    }

    func saveSyncDebugHistory(_ history: LocalFirstSyncDebugInfo) {
        guard let data = try? JSONEncoder().encode(history) else { return }
        defaults.set(data, forKey: Self.syncDebugHistoryKey)
    }

    func save(_ settings: AppSettings) {
        guard let data = try? JSONEncoder().encode(settings) else {
            return
        }

        defaults.set(data, forKey: key)
    }
}
