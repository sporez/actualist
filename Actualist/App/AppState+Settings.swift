import Foundation
import SwiftUI

extension AppState {
    /// Updates the optional fallback server URL used when the primary server is
    /// unreachable (e.g. a Tailscale URL when away from home Wi-Fi). An empty
    /// string clears it. This does not affect the saved connection, sync token,
    /// or budget selection — the fallback is the same logical server reached via
    /// a different network path.
    /// Returns the rejection message, leaving every setting unchanged, when the
    /// address fails `ActualServerConnectionSecurity.rejection(for:)`.
    @discardableResult
    func updateFallbackServerURL(_ serverURL: String) -> String? {
        let normalized = ActualServerURLNormalizer.normalize(serverURL)
        if let rejection = ActualServerConnectionSecurity.rejection(for: normalized) {
            return rejection
        }
        settings.fallbackServerURLString = normalized
        localFirstStore.fallbackServerURLString = normalized.isEmpty ? nil : normalized
        settingsStore.save(settings)
        return nil
    }

    func updateDisplayDensity(_ density: ActualistDisplayDensity) {
        settings.displayDensity = density
        settingsStore.save(settings)
    }

    func updateMonthDisplayPreference(_ preference: MonthDisplayPreference) {
        settings.monthDisplayPreference = preference
        settingsStore.save(settings)
    }

    func updateGreenIncomeTransactionAmountsEnabled(_ isEnabled: Bool) {
        settings.greenIncomeTransactionAmountsEnabled = isEnabled
        settingsStore.save(settings)
    }

    func updateIncludeCarryoverCategoriesInOverspentAlerts(_ isEnabled: Bool) {
        settings.includeCarryoverCategoriesInOverspentAlerts = isEnabled
        settingsStore.save(settings)
    }

    func updateShowTotalAssigned(_ isEnabled: Bool) {
        settings.showTotalAssigned = isEnabled
        settingsStore.save(settings)
    }

    func updateMonthSwipingEnabled(_ isEnabled: Bool) {
        settings.monthSwipingEnabled = isEnabled
        settingsStore.save(settings)
    }

    func updateHideCarryoverArrows(_ isHidden: Bool) {
        settings.hideCarryoverArrows = isHidden
        settingsStore.save(settings)
    }

    func updateShowHiddenCategories(_ isEnabled: Bool) {
        settings.showHiddenCategories = isEnabled
        settingsStore.save(settings)
    }

    func updateRandomizedDisplayValuesEnabled(_ isEnabled: Bool) {
        settings.randomizedDisplayValuesEnabled = isEnabled
        settingsStore.save(settings)
    }

    func updateDevSharesAppStoreLinks(_ isEnabled: Bool) {
        settings.devSharesAppStoreLinks = isEnabled
        settingsStore.save(settings)
    }

    func updateShortcutsEnabled(_ isEnabled: Bool) {
        settings.shortcutsEnabled = isEnabled
        settingsStore.save(settings)
    }

    /// The locked-capable actions need credentials readable while locked: an
    /// encrypted budget reads its key to open. Promotion is one-way, so turning
    /// this off leaves the items promoted, like the background toggles.
    func updateShortcutsLockedLoggingEnabled(_ isEnabled: Bool) {
        if isEnabled {
            do {
                try keychain.promoteAllItemsForBackgroundRefresh()
            } catch {
                lastErrorMessage = error.userFacingMessage
                settings.shortcutsLockedLoggingEnabled = false
                settingsStore.save(settings)
                return
            }
        }
        settings.shortcutsLockedLoggingEnabled = isEnabled
        settingsStore.save(settings)
    }

    /// Changes with every theme change the user makes. The palette is static,
    /// so a view that must redraw in a new theme uses this as its `.id`. A
    /// system light/dark switch leaves it alone: Match System's palette is
    /// adaptive, and a rebuild would drop open sheets and drafts.
    var themeIdentity: String {
        let themes = settings.systemThemes.map { "\($0.light.rawValue)+\($0.dark.rawValue)" }
            ?? settings.theme.rawValue
        return "\(themes)-\(themeRevision)"
    }

    func updateTheme(_ theme: ActualistThemeOption) {
        settings.theme = theme
        applyAppearanceChange()
    }

    /// On: the fixed theme keeps its own slot and Actual Purple of the other
    /// scheme fills the other. Off: the theme showing in `colorScheme` becomes
    /// the fixed theme, so what the user sees does not change.
    func updateMatchSystem(_ isOn: Bool, currentColorScheme colorScheme: ColorScheme) {
        guard isOn != (settings.systemThemes != nil) else { return }
        if isOn {
            settings.systemThemes = .seeded(from: settings.theme)
        } else {
            settings.theme = settings.appearance.option(for: colorScheme)
            settings.systemThemes = nil
        }
        applyAppearanceChange()
    }

    /// Changes Match System's Light Theme or Dark Theme, whichever scheme
    /// `theme` belongs to. Ignored while Match System is off.
    func updateSystemTheme(_ theme: ActualistThemeOption) {
        guard let pair = settings.systemThemes else { return }
        settings.systemThemes = theme.colorScheme == .light
            ? SystemThemePair(light: theme, dark: pair.dark)
            : SystemThemePair(light: pair.light, dark: theme)
        applyAppearanceChange()
    }

    private func applyAppearanceChange() {
        ActualistTheme.activate(settings.appearance)
        themeRevision += 1
        settingsStore.save(settings)
    }

    func orderedAccounts(_ accounts: [ActualAccount], budgetID: String) -> [ActualAccount] {
        AccountOrderPreference.ordered(
            accounts,
            preferredIDs: settings.accountOrderByBudgetID[budgetID] ?? []
        )
    }

    func updateAccountOrder(_ accountIDs: [String], budgetID: String) {
        settings.accountOrderByBudgetID[budgetID] = accountIDs
        settingsStore.save(settings)
    }

    func resetAccountOrder(budgetID: String) {
        settings.accountOrderByBudgetID[budgetID] = nil
        settingsStore.save(settings)
    }

    func defaultAccountID(forBudgetID budgetID: String) -> String? {
        settings.defaultAccountIDByBudgetID[budgetID]
    }

    func setDefaultAccountID(_ accountID: String?, budgetID: String) {
        settings.defaultAccountIDByBudgetID[budgetID] = accountID
        settingsStore.save(settings)
    }

    func walletAccountLinks(budgetID: String) -> [String: String] {
        settings.walletAccountLinksByBudgetID[budgetID] ?? [:]
    }

    func groupExpansion(budgetID: String) -> BudgetGroupExpansion {
        settings.categoryGroupExpansionByBudgetID[budgetID] ?? BudgetGroupExpansion()
    }

    func setGroupExpansion(_ expansion: BudgetGroupExpansion, budgetID: String) {
        settings.categoryGroupExpansionByBudgetID[budgetID] = expansion
        settingsStore.save(settings)
    }

    func defaultSpendingFilterID(budgetID: String) -> String? {
        settings.defaultSpendingFilterIDByBudgetID[budgetID]
    }

    func setDefaultSpendingFilterID(_ filterID: String?, budgetID: String) {
        settings.defaultSpendingFilterIDByBudgetID[budgetID] = filterID
        settingsStore.save(settings)
    }

    func rememberedReportFilters(for card: ReportCardKind, budgetID: String) -> RememberedReportFilters? {
        settings.rememberedReportFiltersByBudgetID[budgetID]?[card.rawValue]
    }

    func setRememberedReportFilters(
        _ remembered: RememberedReportFilters?,
        for card: ReportCardKind,
        budgetID: String
    ) {
        var cards = settings.rememberedReportFiltersByBudgetID[budgetID] ?? [:]
        cards[card.rawValue] = remembered
        settings.rememberedReportFiltersByBudgetID[budgetID] = cards.isEmpty ? nil : cards
        settingsStore.save(settings)
    }

    func updateReportCardOrder(_ reportCardOrder: [ReportCardKind]) {
        settings.reportCardOrder = ReportCardOrderPreference.normalized(reportCardOrder)
        settingsStore.save(settings)
    }

    func resetReportCardOrder() {
        settings.reportCardOrder = ReportCardOrderPreference.defaultOrder
        settingsStore.save(settings)
    }

    #if DEBUG
    /// UI tests only, with no budget selected. Puts every preference back to
    /// its default so one test's theme, Sample Values or group expansion
    /// cannot reach a later test on the same simulator. Locked-logging consent
    /// is kept because it mirrors the Keychain items' accessibility.
    /// Launch applies the flag twice. A theme change rebuilds the root view
    /// and can drop the launch route, so only an actual change re-themes.
    func resetPreferencesForUITesting() {
        let defaults = AppSettings(shortcutsLockedLoggingEnabled: settings.shortcutsLockedLoggingEnabled)
        guard settings != defaults else { return }
        if settings.appearance != defaults.appearance {
            ActualistTheme.activate(defaults.appearance)
            themeRevision += 1
        }
        settings = defaults
        settingsStore.save(settings)
    }
    #endif
}

extension AppState: BudgetGroupExpansionStore {}
extension AppState: SpendingDefaultFilterStore {}
extension AppState: ReportFilterMemory {}
