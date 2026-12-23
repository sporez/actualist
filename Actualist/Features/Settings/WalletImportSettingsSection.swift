import SwiftUI

struct WalletLinkAction: View {
    @Environment(\.openURL) private var openURL
    let coordinator: WalletImportCoordinator

    var body: some View {
        if coordinator.isAvailable {
            Button {
                Task { await coordinator.begin() }
            } label: {
                HStack {
                    SettingsActionLabel(title: "Link Apple Wallet", systemImage: "wallet.bifold")
                    if coordinator.phase == .authorizing { ProgressView() }
                }
            }
            .disabled(coordinator.phase != .idle || coordinator.isPrivacyModeEnabled)
            .neutralPresentationTint {
                $0.alert(coordinator.settingsTitle, isPresented: .presented(
                    when: { coordinator.offersSettings },
                    onDismiss: { coordinator.dismissSettingsPrompt() }
                )) {
                    Button("Cancel", role: .cancel) { coordinator.dismissSettingsPrompt() }
                    Button("Open Settings") {
                        coordinator.openingSettings()
                        guard let url = URL(string: UIApplication.openSettingsURLString) else {
                            coordinator.settingsUnavailable()
                            return
                        }
                        openURL(url) { opened in
                            if !opened { Task { @MainActor in coordinator.settingsUnavailable() } }
                        }
                    }
                } message: {
                    Text("In Settings, tap Wallet and choose the accounts to share.")
                }
            }
            if coordinator.isPrivacyModeEnabled {
                Text(BankSyncCopy.privacyLinkNotice)
                    .font(.footnote)
                    .foregroundStyle(ActualistTheme.secondaryText)
            }
        }
        if let message = coordinator.message, !coordinator.isPresented {
            SettingsErrorText(message: message)
        }
    }
}
