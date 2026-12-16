import SwiftUI

struct WalletImportSettingsSection: View {
    let coordinator: WalletImportCoordinator

    var body: some View {
        Section {
            if coordinator.isAvailable {
                Button {
                    Task { await coordinator.begin() }
                } label: {
                    SettingsActionLabel(title: "Link Apple Wallet", systemImage: "wallet.bifold")
                }
            }
            if coordinator.phase == .authorizing { ProgressView() }
            if let message = coordinator.message, !coordinator.isPresented {
                SettingsErrorText(message: message)
            }
            ForEach(coordinator.rows) { row in
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(row.link.source.name)
                        Text("To \(row.name)")
                        Text(row.status)
                            .font(.caption)
                            .foregroundStyle(ActualistTheme.secondaryText)
                    }
                    Spacer()
                    Button("Unlink", role: .destructive) {
                        Task { await coordinator.unlink(row.link) }
                    }
                    .buttonStyle(.borderless)
                }
            }
        } header: {
            Text("Apple Wallet")
        } footer: {
            Text("Link eligible accounts such as Apple Cash or Apple Card on this device. Unlinking stops imports and keeps transactions already in your budget.")
        }
        .settingsSectionChrome()
        .disabled(coordinator.phase != .idle)
    }
}
