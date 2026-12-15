import SwiftUI

/// Shows `SyncResetCoordinator`'s alerts once the screen is free, and the
/// download cover. Presentation only. The root shell hosts it at depth 0 and
/// the Settings cover at depth 1, so a sheet, popover or dialog above either
/// makes the alert wait; it never closes one. SwiftUI does not retry a
/// presentation it dropped, so the host checks what UIKit presents itself.
///
/// At depth 0 it also shows the Switch Budget menu's password prompt,
/// download cover and failure (`BudgetSwitcherModel`), which start only from
/// the Budget screen with nothing presented over it.
struct SyncResetHost: ViewModifier {
    static let recheckInterval: Duration = .seconds(1)

    @Environment(AppState.self) private var appState
    @Environment(BudgetSwitcherModel.self) private var switcher: BudgetSwitcherModel?
    let depth: Int
    let isEnabled: Bool
    @State private var shown: SyncResetCoordinator.State?
    /// Counts alerts SwiftUI closed; one closed without a button waits again.
    @State private var closedAlerts = 0
    @State private var password = ""

    private struct WaitKey: Equatable {
        let state: SyncResetCoordinator.State
        let isEnabled: Bool
        let closedAlerts: Int
    }

    func body(content: Content) -> some View {
        let coordinator = appState.syncReset
        content
            .overlay {
                if case .downloading(let download) = coordinator.state {
                    BudgetDownloadOverlay(isCancelling: download.isCancelling) {
                        coordinator.cancel(download, transitions: appState.budgetSessionTransitions)
                    }
                } else if let switcher = menuSwitcher, let download = switcher.download {
                    BudgetDownloadOverlay(isCancelling: download.isCancelling) {
                        switcher.cancelDownload(using: appState)
                    }
                }
            }
            .sheet(item: .presentedItem({ menuSwitcher?.prompt(for: .budgetMenu) }, onDismiss: {
                menuSwitcher?.dismissPrompt()
            })) { _ in
                if let switcher = menuSwitcher {
                    @Bindable var switcher = switcher
                    EncryptedBudgetUnlockSheet(
                        encryptionPassword: $switcher.encryptionPassword,
                        isUnlocking: switcher.isUnlocking,
                        errorMessage: switcher.prompt(for: .budgetMenu)?.error,
                        onCancel: switcher.dismissPrompt,
                        onUnlock: { Task { await switcher.unlock(using: appState) } }
                    )
                    .appSwitcherPrivacyProtected(using: appState)
                }
            }
            .alert("Budget Not Opened", isPresented: .presented(
                when: { menuSwitcher?.failureMessage != nil }, onDismiss: { menuSwitcher?.dismissFailure() }
            )) {
                Button("OK", role: .cancel) { menuSwitcher?.dismissFailure() }
            } message: {
                Text(menuSwitcher?.failureMessage ?? "")
            }
            .task(id: WaitKey(state: coordinator.state, isEnabled: isEnabled, closedAlerts: closedAlerts)) {
                await showWhenFree()
            }
            .alert("Sync Was Reset", isPresented: isShowing { if case .due = $0 { true } else { false } },
                   presenting: shown) { state in
                Button("Download Again") { download(state) }
                Button("Continue", role: .cancel) { coordinator.dismiss(state) }
            } message: { _ in
                Text("Sync was reset for this budget on the server. Nothing will sync on this device until you download the budget again. Changes you made here that have not synced will be lost when you download it.")
            }
            .alert("Encryption Password", isPresented: isShowing { if case .needsPassword = $0 { true } else { false } },
                   presenting: shown) { state in
                SecureField("Encryption password", text: $password)
                Button("Unlock") {
                    let entered = password
                    password = ""
                    download(state, encryptionPassword: entered)
                }
                Button("Cancel", role: .cancel) {
                    password = ""
                    coordinator.dismiss(state)
                }
            } message: { state in
                if case .needsPassword(_, let error?) = state {
                    Text(error)
                } else {
                    Text("This budget's encryption changed on the server. Enter its current encryption password to download it.")
                }
            }
            .alert("Budget Not Downloaded", isPresented: isShowing { if case .failed = $0 { true } else { false } },
                   presenting: shown) { state in
                Button("OK", role: .cancel) { coordinator.dismiss(state) }
            } message: { state in
                if case .failed(_, let message) = state { Text(message) }
            }
    }

    /// The switcher whose menu presentations this host shows: the root shell's.
    private var menuSwitcher: BudgetSwitcherModel? {
        depth == 0 && isEnabled ? switcher : nil
    }

    /// Shows the coordinator's alert once exactly this host's presentations
    /// are up, checking again every `recheckInterval` while it is covered.
    private func showWhenFree() async {
        shown = nil
        guard isEnabled, appState.syncReset.state.alertBudgetID != nil else { return }
        while !Task.isCancelled {
            if let state = appState.syncReset.presentableState(
                hostDepth: depth,
                presentedDepth: PresentedScreens.current().depth,
                selectedBudgetID: appState.settings.selectedBudgetID
            ) {
                shown = state
                return
            }
            // Invariant: a cancelled sleep returns early and the loop condition
            // ends the wait; the next state change starts a new one.
            try? await Task.sleep(for: Self.recheckInterval)
        }
    }

    /// Hides the alert when SwiftUI closes it. A button has already told the
    /// coordinator what happens next; an alert closed without one (another
    /// presentation took the screen) waits for a free screen again.
    private func isShowing(
        _ matches: @escaping @MainActor @Sendable (SyncResetCoordinator.State) -> Bool
    ) -> Binding<Bool> {
        let shown = $shown
        let closedAlerts = $closedAlerts
        return .presented(when: { shown.wrappedValue.map(matches) == true }, onDismiss: {
            shown.wrappedValue = nil
            closedAlerts.wrappedValue += 1
        })
    }

    private func download(_ state: SyncResetCoordinator.State, encryptionPassword: String? = nil) {
        guard let budgetID = state.alertBudgetID else { return }
        Task {
            if await appState.syncReset.download(
                budgetID: budgetID, encryptionPassword: encryptionPassword, appState: appState
            ) { ActualistHaptics.success() }
        }
    }
}

extension View {
    func syncResetHost(depth: Int, isEnabled: Bool = true) -> some View {
        modifier(SyncResetHost(depth: depth, isEnabled: isEnabled))
    }
}
