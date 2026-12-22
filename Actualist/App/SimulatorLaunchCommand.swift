import Foundation

/// Process-launch flags for agent-driven simulator verification.
///
/// Parsed from `ProcessInfo` arguments. Absent flags mean a normal user launch.
/// `-actualist-demo` installs the bundled demo budget only from onboarding; it
/// never erases a real selected budget. UI tests may additionally request that
/// an already-selected bundled demo be replaced and every preference reset, so
/// each test starts from the same state. Replacement keeps the archived dates
/// unless the installing launch includes `-actualist-demo-current-dates`.
/// Real budgets ignore replacement. Use the simulator helper `--reset` for a clean install.
///
/// `-actualist-screen` takes a slash path, not a closed enum. Roots are tabs,
/// `settings`, `history`, and `uncategorized`. Nested settings pages use the
/// `SettingsPage` slug (`settings/appearance`). Unique slugs also work as
/// shorthand (`appearance`). Unknown paths are kept but do not change routing.
///
/// `-actualist-review-prompt-now` makes every successful budgeting action ask
/// for an App Store rating, skipping the usage and 90-day rules and the demo
/// exclusion, so the prompt can be checked in a development build.
struct SimulatorLaunchCommand: Equatable, Sendable {
    var enterDemo = false
    var trackingDemo = false
    var replaceDemoForUITesting = false
    #if DEBUG
    var useFixtureDates = false
    #endif
    var bankSyncPreview = false
    var reviewPromptNow = false
    var screenPath: [String] = []

    var isEmpty: Bool {
        !enterDemo && !replaceDemoForUITesting && !bankSyncPreview && !reviewPromptNow && screenPath.isEmpty
    }

    static func parse(arguments: [String]) -> SimulatorLaunchCommand? {
        var command = SimulatorLaunchCommand()
        var index = arguments.startIndex
        while index < arguments.endIndex {
            let argument = arguments[index]
            if argument == "-actualist-tracking-demo" {
                command.enterDemo = true
                command.trackingDemo = true
            } else if argument == "-actualist-demo" {
                command.enterDemo = true
            } else if argument == "-actualist-replace-demo-for-ui-testing" {
                command.replaceDemoForUITesting = true
            } else if argument == "-actualist-bank-sync-preview" {
                command.bankSyncPreview = true
            } else if argument == "-actualist-review-prompt-now" {
                command.reviewPromptNow = true
            } else if argument == "-actualist-screen" {
                let next = arguments.index(after: index)
                guard next < arguments.endIndex else {
                    index = arguments.index(after: index)
                    continue
                }
                let path = Self.path(from: arguments[next])
                if !path.isEmpty {
                    command.screenPath = path
                }
                index = next
            }
            index = arguments.index(after: index)
        }
        #if DEBUG
        command.useFixtureDates = command.replaceDemoForUITesting && !arguments.contains("-actualist-demo-current-dates")
        #endif
        return command.isEmpty ? nil : command
    }

    static func path(from rawValue: String) -> [String] {
        rawValue
            .split(separator: "/")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
    }

    #if DEBUG
    /// Debug and Dev only. Release builds never read test-only launch flags,
    /// so a Release launch cannot be told to enter the demo or erase one.
    static func fromProcessInfo(
        _ processInfo: ProcessInfo = .processInfo
    ) -> SimulatorLaunchCommand? {
        parse(arguments: processInfo.arguments)
    }
    #endif

    var route: AppRoute? {
        guard let first = screenPath.first else {
            return enterDemo ? .tab(.budget) : nil
        }
        if let tab = AppTab(rawValue: first) {
            return .tab(tab)
        }
        if first == "uncategorized" {
            return .uncategorized(month: "")
        }
        if first == "history" {
            return .history
        }
        if first == "settings" || SettingsPage(rawValue: first) != nil {
            return .settings
        }
        return enterDemo ? .tab(.budget) : nil
    }
}

@MainActor
enum SimulatorLaunchApplier {
    static func prepareDemoReplacementIfNeeded(
        _ command: SimulatorLaunchCommand,
        appState: AppState
    ) {
        guard command.replaceDemoForUITesting else { return }
        if appState.isDemoMode {
            appState.disconnectAndEraseLocalDataBeforeFirstSession()
        }
        #if DEBUG
        // Preferences outlive the demo erase. Reset them only when no budget is
        // selected, so a real budget's preferences are never touched.
        if appState.setupPhase == .needsConnection, appState.settings.selectedLocalFirstFileID == nil {
            appState.resetPreferencesForUITesting()
        }
        #endif
    }

    static func apply(_ command: SimulatorLaunchCommand, to appState: AppState) async {
        prepareDemoReplacementIfNeeded(command, appState: appState)
        if command.enterDemo, appState.setupPhase == .needsConnection {
            await appState.enterDemoMode(tracking: command.trackingDemo)
        }

        guard let route = command.route else {
            return
        }

        if route == .settings {
            appState.routeCoordinator.settingsPath = SettingsPage.stack(fromScreenPath: command.screenPath)
        }
        appState.accountNavigationPath = []
        switch route {
        case .tab(let tab):
            appState.selectedTab = tab
        case .spendingSearch:
            appState.selectedTab = .spending
        case .account:
            appState.selectedTab = .accounts
        case .category, .uncategorized, .history, .settings:
            appState.selectedTab = .budget
        case .newTransaction, .sharedTransaction:
            break
        }
        appState.routeCoordinator.enqueue(route)
    }
}
