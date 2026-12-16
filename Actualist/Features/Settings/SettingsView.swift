import SwiftUI

/// Slugs for Settings pages. Launch paths use these values (`appearance`,
/// `settings/privacy`). Unique slugs also work as `-actualist-screen` shorthand.
///
/// Push these pages with `NavigationLink(value:)`. A resize across
/// `SettingsContainerLayout.splitMinimumWidth`, or unfolding or folding iPhone
/// Duo, rebuilds Settings from `AppRouteCoordinator.settingsPath`, so a page
/// pushed with a destination closure is lost.
enum SettingsPage: String, CaseIterable, Hashable, Sendable {
    case connection
    case customHeaders = "custom-headers"
    case budgetData = "budget-data"
    case templates
    case payees
    case rules
    case bankSync = "bank-sync"
    case appearance
    case privacy
    case reports
    #if DEBUG
    // Developer tools exist only in Debug and Dev builds. App Store builds
    // must not contain hidden features (App Review Guideline 2.5.19).
    case developer
    #endif
    case support
    case licenses

    static func stack(fromScreenPath path: [String]) -> [SettingsPage] {
        if path.first == "settings" {
            return path.dropFirst().compactMap(SettingsPage.init(rawValue:))
        }
        if let first = path.first, AppTab(rawValue: first) != nil {
            return []
        }
        return path.compactMap(SettingsPage.init(rawValue:))
    }
}

/// Chooses the adaptive Settings container: a split view from 700 pt wide, a
/// stack below. A change of container rebuilds every Settings page, closing
/// its sheets and dropping what was typed, so the container on screen stays
/// while the scene is not active. A folded iPhone Duo lays the app out wider
/// for its background snapshot and back again before it returns; a real
/// resize that happens in the background applies once the scene is active.
enum SettingsContainerLayout {
    private static let splitMinimumWidth: CGFloat = 700

    static func isSplit(width: CGFloat, scenePhase: ScenePhase, shown: Bool?) -> Bool {
        if scenePhase != .active, let shown { return shown }
        return width >= splitMinimumWidth
    }
}

struct SettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    /// The adaptive container on screen, held while the scene is not active.
    @State private var shownSplit: Bool?
    enum Presentation {
        case adaptive, directory, detail
    }

    let presentation: Presentation
    let showsDismissButton: Bool

    init(showsDismissButton: Bool = false, presentation: Presentation = .adaptive) {
        self.presentation = presentation
        self.showsDismissButton = showsDismissButton
    }

    var body: some View {
        Group {
            switch presentation {
            case .directory:
                directory(isSplit: true)
            case .detail:
                detail
            case .adaptive:
                GeometryReader { geometry in
                    let isSplit = SettingsContainerLayout.isSplit(
                        width: geometry.size.width,
                        scenePhase: scenePhase,
                        shown: shownSplit
                    )
                    adaptiveContainer(isSplit: isSplit)
                        .onChange(of: isSplit, initial: true) { _, isSplit in shownSplit = isSplit }
                }
            }
        }
    }

    @ViewBuilder
    private func adaptiveContainer(isSplit: Bool) -> some View {
        if isSplit {
            NavigationSplitView {
                directory(isSplit: true)
                    .navigationSplitViewColumnWidth(min: 280, ideal: 300, max: 340)
            } detail: {
                detail
            }
            .navigationSplitViewStyle(.balanced)
        } else {
            @Bindable var routes = appState.routeCoordinator
            NavigationStack(path: $routes.settingsPath) {
                directory(isSplit: false)
                    .navigationDestination(for: SettingsPage.self) { destination($0) }
            }
        }
    }

    private var detail: some View {
        NavigationStack(path: detailPath) {
            destination(appState.routeCoordinator.settingsPath.first ?? .connection)
                .navigationDestination(for: SettingsPage.self) { destination($0) }
        }
    }

    private var selectedPage: Binding<SettingsPage?> {
        Binding(
            get: { appState.routeCoordinator.settingsPath.first ?? .connection },
            set: { if let page = $0 { appState.routeCoordinator.settingsPath = [page] } }
        )
    }

    private var detailPath: Binding<[SettingsPage]> {
        Binding(
            get: { Array(appState.routeCoordinator.settingsPath.dropFirst()) },
            set: { appState.routeCoordinator.settingsPath = [selectedPage.wrappedValue ?? .connection] + $0 }
        )
    }

    private func directory(isSplit: Bool) -> some View {
        List(selection: isSplit ? selectedPage : nil) {
            Section {
                NavigationLink(value: SettingsPage.connection) {
                    SettingsCategoryRow(
                        systemImage: "antenna.radiowaves.left.and.right",
                        title: "Connection & Sync",
                        subtitle: isSplit ? nil : connectionSubtitle,
                        subtitleColor: connectionSubtitleColor
                    )
                }

                NavigationLink(value: SettingsPage.budgetData) {
                    SettingsCategoryRow(
                        systemImage: "banknote",
                        title: "Budget & Data",
                        subtitle: isSplit ? nil : budgetSubtitle
                    )
                }
            }
            .settingsSectionChrome(isSidebar: isSplit)

            Section {
                NavigationLink(value: SettingsPage.templates) {
                    SettingsCategoryRow(
                        systemImage: "sparkles",
                        title: "Templates",
                        subtitle: isSplit ? nil : templatesSubtitle
                    )
                }
            }
            .settingsSectionChrome(isSidebar: isSplit)

            Section {
                NavigationLink(value: SettingsPage.appearance) {
                    SettingsCategoryRow(
                        systemImage: "paintbrush",
                        title: "Appearance",
                        subtitle: isSplit ? nil : appearanceSubtitle
                    )
                }

                NavigationLink(value: SettingsPage.privacy) {
                    SettingsCategoryRow(
                        systemImage: "hand.raised.fill",
                        title: "Privacy & Notifications",
                        subtitle: isSplit ? nil : privacySubtitle
                    )
                }

                NavigationLink(value: SettingsPage.reports) {
                    SettingsCategoryRow(
                        systemImage: "chart.xyaxis.line",
                        title: "Reports",
                        subtitle: isSplit ? nil : reportsSubtitle
                    )
                }
            }
            .settingsSectionChrome(isSidebar: isSplit)

            Section {
                #if DEBUG
                NavigationLink(value: SettingsPage.developer) {
                    SettingsCategoryRow(
                        systemImage: "wrench.and.screwdriver",
                        title: "Developer",
                        subtitle: isSplit ? nil : "Sync diagnostics and test tools"
                    )
                }
                #endif

                NavigationLink(value: SettingsPage.support) {
                    SettingsCategoryRow(
                        systemImage: "questionmark.circle",
                        title: "Support",
                        subtitle: isSplit ? nil : supportSubtitle
                    )
                }
            } footer: {
                Text(appVersionText)
                    .font(.caption2)
                    .foregroundStyle(ActualistTheme.secondaryText)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.top, 8)
            }
            .settingsSectionChrome(isSidebar: isSplit)
        }
        .themedList()
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showsDismissButton {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("Close Settings")
                }
            }
        }
    }

    /// Passes `AppState` to the page itself. When the root split view collapses
    /// or expands (an unfolded iPhone Duo's background snapshot is laid out at
    /// the folded width) while a pushed page's search is active, SwiftUI hosts
    /// that page again and evaluates it once before it inherits the environment.
    private func destination(_ page: SettingsPage) -> some View {
        pageContent(page)
            .environment(appState)
    }

    @ViewBuilder
    private func pageContent(_ page: SettingsPage) -> some View {
        switch page {
        case .connection:
            ConnectionSyncSettingsView()
        case .customHeaders:
            CustomHeadersSettingsView(
                store: appState.localFirstStore,
                primaryURLString: appState.settings.localFirstServerURLString,
                fallbackURLString: appState.settings.fallbackServerURLString
            )
        case .budgetData:
            BudgetDataSettingsView()
        case .templates:
            BudgetTemplatesBrowserView()
        case .payees:
            PayeesView()
        case .rules:
            BudgetRulesView()
        case .bankSync:
            BankSyncView()
        case .appearance:
            AppearanceSettingsView()
        case .privacy:
            PrivacySettingsView()
        case .reports:
            ReportsSettingsView()
        #if DEBUG
        case .developer:
            DeveloperSettingsView()
        #endif
        case .support:
            SupportSettingsView()
        case .licenses:
            OpenSourceLicensesView()
        }
    }

    // MARK: - Live status subtitles

    private var connectionSubtitle: String {
        if appState.isDemoMode {
            return "Demo mode"
        }
        let statusWord: String
        switch appState.connectionStatus {
        case .online: statusWord = "Connected"
        case .connecting: statusWord = "Checking"
        case .offline: statusWord = "Offline"
        case .syncBlocked: statusWord = "Needs Attention"
        }

        if let lastSyncedAt = appState.localFirstSyncStatus?.lastSyncedAt {
            return "\(statusWord) · \(CompactAgeText.text(since: lastSyncedAt, now: Date()))"
        }
        return statusWord
    }

    private var connectionSubtitleColor: Color {
        if appState.isDemoMode {
            return ActualistTheme.secondaryText
        }
        switch appState.connectionStatus {
        case .online: return ActualistTheme.positive
        case .connecting: return ActualistTheme.warning
        case .offline: return ActualistTheme.danger
        case .syncBlocked: return ActualistTheme.warning
        }
    }

    private var templatesSubtitle: String {
        appState.settings.selectedBudgetID == nil ? "None" : "Category templates"
    }

    private var budgetSubtitle: String {
        guard appState.settings.selectedBudgetID != nil else {
            return "Nothing"
        }
        let security = appState.localFirstSyncStatus?.encryptionKeyID != nil
            ? "Encrypted"
            : "Not encrypted"
        return "\(selectedBudgetDisplayName) · \(security)"
    }

    private var appearanceSubtitle: String {
        let themeName = appState.settings.systemThemes != nil
            ? "Match System"
            : appState.settings.theme.title
                .replacingOccurrences(of: " (dark)", with: "")
                .replacingOccurrences(of: " (light)", with: "")
        return "\(themeName) · \(appState.settings.displayDensity.title)"
    }

    private var privacySubtitle: String {
        appState.settings.backgroundTransactionRefreshEnabled
            ? "Alerts on"
            : "Alerts off"
    }

    private var reportsSubtitle: String {
        appState.settings.reportCardOrder == ReportCardOrderPreference.defaultOrder
            ? "Default order"
            : "Custom order"
    }

    private var supportSubtitle: String {
        "Get Help"
    }

    private var selectedBudgetDisplayName: String {
        PrivacyDisplay.selectedBudgetName(
            name: appState.settings.selectedBudgetName,
            id: appState.settings.selectedBudgetID,
            fileID: appState.settings.selectedLocalFirstFileID,
            budgets: appState.budgets,
            randomized: appState.settings.randomizedDisplayValuesEnabled
        )
    }

    private var appVersionText: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String

        guard let version, !version.isEmpty,
              let build, !build.isEmpty else {
            return "Actualist"
        }

        return "Actualist \(version) (\(build))"
    }
}
