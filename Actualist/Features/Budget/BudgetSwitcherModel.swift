import Foundation
import Observation

/// Switching budgets from the Budget screen's Switch Budget menu and from
/// Settings → Change Budget: which budgets the menu offers, the encrypted
/// budget's password prompt, the open in flight under `BudgetOpenWatchdog`,
/// and the menu's own failure. One open runs at a time, and a failed or
/// cancelled one leaves the open budget as it was.
///
/// Each host presents only its own prompt. The root shell's `SyncResetHost`
/// shows the menu's prompt, its download cover and its failure; the Settings
/// budget sheet shows its own prompt and keeps its errors in
/// `AppState.lastErrorMessage`.
@MainActor
@Observable
final class BudgetSwitcherModel {
    typealias Selection = @MainActor (
        _ appState: AppState,
        _ budget: ActualBudget,
        _ encryptionPassword: String?
    ) async -> BudgetOpenOutcome

    enum Host: Equatable {
        case budgetMenu, settings
    }

    struct Row: Identifiable, Equatable {
        let budget: ActualBudget
        let title: String
        let isCurrent: Bool
        let isEnabled: Bool
        var id: String { budget.localFirstFileID ?? budget.syncID }
    }

    struct Prompt: Identifiable, Equatable, Sendable {
        let budget: ActualBudget
        let host: Host
        /// Why the password entered last did not open it.
        var error: String?
        var id: String { budget.syncID }
    }

    struct Attempt: Equatable {
        let id = UUID()
        let budget: ActualBudget
        let host: Host
        /// The ID the session transition runs under: the local copy's.
        let transitionBudgetID: String
        /// The prompt it unlocks, kept on screen while a local copy opens.
        let prompt: Prompt?
        /// A budget not on this device downloads behind the cover, with Cancel.
        let downloads: Bool
        var isCancelling = false
    }

    enum Phase: Equatable {
        case idle
        case prompting(Prompt)
        case opening(Attempt)
        /// The menu's failure. The budget open before it is still open.
        case failed(message: String)
    }

    private(set) var phase: Phase = .idle
    var encryptionPassword = ""
    @ObservationIgnored private let select: Selection
    @ObservationIgnored private let openIdleTimeout: Duration
    @ObservationIgnored private let isDownloaded: @MainActor (AppState, String) -> Bool

    init(
        select: @escaping Selection = { appState, budget, encryptionPassword in
            await appState.selectBudgetForCurrentBackend(budget, encryptionPassword: encryptionPassword)
        },
        openIdleTimeout: Duration = .seconds(60),
        isDownloaded: @escaping @MainActor (AppState, String) -> Bool = { appState, fileID in
            appState.localFirstStore.fileManager.importedDatabaseExists(fileID: fileID)
        }
    ) {
        self.select = select
        self.openIdleTimeout = openIdleTimeout
        self.isDownloaded = isDownloaded
    }

    /// The prompt `host` shows. A download hides it behind the cover until it
    /// asks again.
    func prompt(for host: Host) -> Prompt? {
        switch phase {
        case .prompting(let prompt) where prompt.host == host: prompt
        case .opening(let attempt) where !attempt.downloads && attempt.prompt?.host == host: attempt.prompt
        default: nil
        }
    }

    var isUnlocking: Bool {
        if case .opening(let attempt) = phase { attempt.prompt != nil } else { false }
    }

    /// The menu's download, which the root shell covers.
    var download: Attempt? {
        if case .opening(let attempt) = phase, attempt.downloads { attempt } else { nil }
    }

    var failureMessage: String? {
        if case .failed(let message) = phase { message } else { nil }
    }

    /// Something of the switcher's is on screen or running.
    var isActive: Bool { phase != .idle }

    /// The budgets the menu offers, or none while it is hidden.
    func rows(using appState: AppState) -> [Row] {
        Self.rows(
            budgets: appState.budgets,
            selectedFileID: appState.settings.selectedLocalFirstFileID,
            isDemo: appState.isDemoMode,
            privacy: appState.settings.randomizedDisplayValuesEnabled,
            isOffline: appState.connectionStatus == .offline,
            isBusy: isOpening || appState.budgetSessionTransitions.isTransitionInFlight,
            isDownloaded: { [isDownloaded] in isDownloaded(appState, $0) }
        )
    }

    /// Hidden in demo mode and with fewer than two budgets that have a file
    /// ID. The open budget is checked by file ID, which a sync reset keeps.
    /// Offline, only budgets on this device can open. Sample Values shows
    /// sample names. `isDownloaded` is read only while offline.
    static func rows(
        budgets: [ActualBudget],
        selectedFileID: String?,
        isDemo: Bool,
        privacy: Bool,
        isOffline: Bool,
        isBusy: Bool,
        isDownloaded: (String) -> Bool
    ) -> [Row] {
        guard !isDemo else { return [] }
        var seenFileIDs: Set<String> = []
        let eligible = budgets.filter { budget in
            budget.localFirstFileID.map { seenFileIDs.insert($0).inserted } ?? false
        }
        guard eligible.count >= 2 else { return [] }
        let names = PrivacyDisplay.BudgetNames(budgets: budgets, enabled: privacy)
        return eligible.map { budget in
            let fileID = budget.localFirstFileID
            return Row(
                budget: budget,
                title: names[budget],
                isCurrent: fileID == selectedFileID,
                isEnabled: !isBusy && (!isOffline || fileID.map(isDownloaded) == true)
            )
        }
    }

    /// Selecting the open file refreshes it through the same path as Settings.
    func switchBudget(to budget: ActualBudget, using appState: AppState) async {
        _ = await open(budget, host: .budgetMenu, prompt: nil, using: appState)
    }

    /// Settings → Change Budget. True only when the budget opened: a failed
    /// open of the selected budget leaves the selection as it was.
    func select(_ budget: ActualBudget, using appState: AppState) async -> Bool {
        await open(budget, host: .settings, prompt: nil, using: appState) == .opened
    }

    /// The prompt's Unlock. True when the budget opened; otherwise the prompt
    /// asks again with the reason.
    func unlock(using appState: AppState) async -> Bool {
        guard case .prompting(let prompt) = phase else { return false }
        return await open(prompt.budget, host: prompt.host, prompt: prompt, using: appState) == .opened
    }

    func dismissPrompt() {
        guard case .prompting = phase else { return }
        phase = .idle
        encryptionPassword = ""
    }

    func dismissFailure() {
        if case .failed = phase { phase = .idle }
    }

    /// The download cover's Cancel. The cover stays until the open budget is
    /// back, and the transition stays in flight until then.
    func cancelDownload(using appState: AppState) {
        guard case .opening(var attempt) = phase, attempt.downloads, !attempt.isCancelling else { return }
        attempt.isCancelling = true
        phase = .opening(attempt)
        appState.budgetSessionTransitions.cancel(.select, of: attempt.transitionBudgetID)
    }

    private var isOpening: Bool {
        if case .opening = phase { true } else { false }
    }

    private func open(_ budget: ActualBudget, host: Host, prompt: Prompt?, using appState: AppState) async -> BudgetOpenOutcome {
        guard !isOpening else { return .busy }
        let downloaded = budget.localFirstFileID.map { isDownloaded(appState, $0) } == true
        let transitionBudgetID = downloaded
            ? AppSessionRecovery.localBudget(for: budget, store: appState.localFirstStore).syncID
            : budget.syncID
        let attempt = Attempt(
            budget: budget, host: host, transitionBudgetID: transitionBudgetID, prompt: prompt,
            downloads: host == .budgetMenu && !downloaded
        )
        let password = prompt == nil ? nil : encryptionPassword
        phase = .opening(attempt)
        let transitions = appState.budgetSessionTransitions
        let result = await BudgetOpenWatchdog.run(
            idleTimeout: openIdleTimeout, cancel: { transitions.cancel(.select, of: transitionBudgetID) }
        ) { [select] in
            await select(appState, budget, password)
        }
        guard case .opening(let current) = phase, current.id == attempt.id else { return result.outcome }
        finish(attempt, result, using: appState)
        return result.outcome
    }

    private func finish(_ attempt: Attempt, _ result: BudgetOpenWatchdog.Result, using appState: AppState) {
        let failure: String?
        switch result.outcome {
        case .opened:
            phase = .idle
            encryptionPassword = ""
            return
        case .needsEncryptionPassword:
            if attempt.prompt == nil { encryptionPassword = "" }
            let error = attempt.prompt == nil ? nil : LocalFirstError.invalidEncryptionPassword.userFacingMessage
            phase = .prompting(Prompt(budget: attempt.budget, host: attempt.host, error: error))
            return
        case .busy, .superseded:
            phase = attempt.prompt.map(Phase.prompting) ?? .idle
            return
        case .failed(let message):
            failure = result.didStall ? BudgetOpenWatchdog.stallMessage : message
        }
        // A cancellation has no text and ends the attempt, prompt and all.
        guard let failure else {
            phase = .idle
            encryptionPassword = ""
            return
        }
        if var prompt = attempt.prompt {
            prompt.error = failure
            phase = .prompting(prompt)
        } else if attempt.host == .budgetMenu {
            phase = .failed(message: failure)
        } else {
            // Settings shows its errors from AppState; the open published all but a stall.
            if result.didStall { appState.lastErrorMessage = failure }
            phase = .idle
        }
    }
}
