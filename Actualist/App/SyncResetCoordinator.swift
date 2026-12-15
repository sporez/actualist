import Foundation
import Observation

/// When the Sync Was Reset alert is due for the selected budget, and the
/// download it offers. `SyncResetHost` shows each state; Settings → Reimport
/// Budget starts the same download.
///
/// The alert becomes due when a sync the app or the user started gets the
/// reset answer (`report`), and when the selected budget's block turns into a
/// reset that nothing reported, which covers the sync after an edit. Later
/// edit syncs leave the block as it is, so they do not raise it again; a copy
/// reopened after its download starts without one, a copy put back after a
/// failed download keeps it. A report while any alert is due or showing
/// changes nothing, and a change of the selected budget drops an alert that
/// belongs to the old one. A block that a sync after an edit finds also turns
/// the connection status from online to blocked, as a refresh would.
@MainActor
@Observable
final class SyncResetCoordinator {
    struct Download: Equatable {
        let id: UUID
        let budgetID: String
        var isCancelling = false
    }

    enum State: Equatable {
        case idle
        /// The alert waits for a free screen, or shows.
        case due(budgetID: String)
        case downloading(Download)
        /// `error` says why the password entered last did not open it.
        case needsPassword(budgetID: String, error: String?)
        case failed(budgetID: String, message: String)

        /// The budget an alert of this state belongs to; nil while idle or downloading.
        var alertBudgetID: String? {
            switch self {
            case .due(let budgetID), .needsPassword(let budgetID, _), .failed(let budgetID, _): budgetID
            case .idle, .downloading: nil
            }
        }
    }

    private struct Observed: Equatable {
        let budgetID: String?
        /// False while the selected budget is not open, as between closing a
        /// copy and opening the one that replaces it.
        let isOpen: Bool
        let block: BudgetSyncBlock?
    }

    private(set) var state: State = .idle
    @ObservationIgnored private var observed: Observed?
    /// The budget whose current reset has raised the alert once already.
    @ObservationIgnored private var announcedBudgetID: String?

    /// A sync the app or user started, or an open, ended with `block`.
    func report(_ block: BudgetSyncBlock?, budgetID: String) {
        guard block == .reset else { return }
        if state == .idle { state = .due(budgetID: budgetID) }
        // Another budget's alert waits until the selection change drops it;
        // the observer then raises this one, so it is not announced yet.
        if state.alertBudgetID == budgetID { announcedBudgetID = budgetID }
    }

    /// Starts following the selected budget and its block. Called once per
    /// foreground session; only the first call arms it.
    func observe(_ appState: AppState) {
        guard observed == nil else { return }
        arm(appState)
    }

    private func arm(_ appState: AppState) {
        let current = withObservationTracking {
            let status = appState.localFirstSyncStatus
            return Observed(
                budgetID: appState.settings.selectedBudgetID, isOpen: status != nil, block: status?.syncBlock
            )
        } onChange: { [weak self, weak appState] in
            Task { @MainActor in
                guard let self, let appState else { return }
                self.arm(appState)
            }
        }
        if let previous = observed { apply(from: previous, to: current, appState: appState) }
        observed = current
    }

    private func apply(from previous: Observed, to current: Observed, appState: AppState) {
        if current.budgetID != previous.budgetID, let budgetID = state.alertBudgetID, budgetID != current.budgetID {
            state = .idle
        }
        // Closing and reopening a copy says nothing new about its block.
        guard current.isOpen else { return }
        if current.block != .reset {
            announcedBudgetID = nil
        } else if let budgetID = current.budgetID, announcedBudgetID != budgetID {
            report(.reset, budgetID: budgetID)
        }
        // A refresh, an open and a download publish their own status.
        if previous.isOpen, previous.budgetID == current.budgetID, previous.block == nil, current.block != nil,
           appState.connectionStatus == .online {
            appState.connectionStatus = .syncBlocked
        }
    }

    /// The state a host shows now, or nil while it must wait. A host shows
    /// only when exactly its own presentations are up: none for the root
    /// shell, the Settings cover for the host inside it.
    func presentableState(hostDepth: Int, presentedDepth: Int?, selectedBudgetID: String?) -> State? {
        guard let budgetID = state.alertBudgetID, budgetID == selectedBudgetID,
              presentedDepth == hostDepth else { return nil }
        return state
    }

    /// Continue, Cancel or OK on the alert that showed `shown`.
    func dismiss(_ shown: State) {
        if state == shown { state = .idle }
    }

    /// Download Again, Unlock and Settings → Reimport Budget, through the
    /// one reimport path. The open copy stays until the new one opens; a
    /// failure or a cancellation leaves it. True when the new copy is open.
    @discardableResult
    func download(budgetID: String, encryptionPassword: String? = nil, appState: AppState) async -> Bool {
        await download(
            budgetID: budgetID, encryptionPassword: encryptionPassword,
            selectedBudgetID: appState.settings.selectedBudgetID
        ) { password in
            await appState.reimportLocalFirstBudget(encryptionPassword: password)
        }
    }

    func download(
        budgetID: String,
        encryptionPassword: String?,
        selectedBudgetID: String?,
        reimport: (String?) async -> BudgetOpenOutcome
    ) async -> Bool {
        if case .downloading = state { return false }
        guard selectedBudgetID == budgetID else { return false }
        let password = encryptionPassword.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        let download = Download(id: UUID(), budgetID: budgetID)
        state = .downloading(download)
        let outcome = await reimport(password)
        guard case .downloading(let current) = state, current.id == download.id else { return false }
        switch outcome {
        case .needsEncryptionPassword:
            let error = password == nil ? nil : LocalFirstError.invalidEncryptionPassword.userFacingMessage
            state = .needsPassword(budgetID: budgetID, error: error)
        case .failed(let message?):
            state = .failed(budgetID: budgetID, message: message)
        case .opened, .failed(nil), .superseded, .busy:
            state = .idle
        }
        return outcome == .opened
    }

    /// The download cover's Cancel. It cancels only `download`, and the cover
    /// stays until the old copy is open again.
    func cancel(_ download: Download, transitions: BudgetSessionTransitionCoordinator) {
        guard case .downloading(var current) = state, current.id == download.id, !current.isCancelling else { return }
        current.isCancelling = true
        state = .downloading(current)
        transitions.cancel(.reimport, of: current.budgetID)
    }

    /// How a download that kept the old copy ends: a password prompt, or the
    /// failure alert's text. A cancellation has no text.
    static func outcome(after error: Error) -> BudgetOpenOutcome {
        switch error as? LocalFirstError {
        case .encryptedBudgetRequiresPassword?, .invalidEncryptionPassword?:
            return .needsEncryptionPassword
        case .reimportRollbackFailed?:
            return .failed(message: error.userFacingMessage)
        default:
            return .failed(message: error.userFacingMessage.map { "\($0) Your copy on this device has not changed." })
        }
    }
}
