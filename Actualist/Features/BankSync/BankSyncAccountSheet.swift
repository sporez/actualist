import SwiftUI

/// Shared details for Wallet and bank feeds. Enable Banking links
/// are managed in the Actual web app.
/// Presenting-only; intents live in `BankSyncViewModel`.
struct BankSyncAccountSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    let viewModel: BankSyncViewModel
    let presentedLine: BankSyncAccountLine
    private var line: BankSyncAccountLine { viewModel.selectedLine ?? presentedLine }

    @State private var selectedRemoteID: String?

    var body: some View {
        List {
            ReviewSheetListHeader(title: line.name)
            if line.isLinked {
                linkedSection
            } else {
                linkSection
            }
        }
        .themedList()
        .reviewSheetBottomBar {
            ReviewSheetSecondaryButton(title: "Close", role: nil) { dismiss() }
        }
        .task(id: viewModel.canLinkAccounts) {
            if line.walletRow == nil { await viewModel.ensureRemoteAccounts() }
        }
        .onDisappear {
            viewModel.dismissAccountSheet()
        }
        // On iPad, medium can be 364 pt; Wallet's extra row would sit under Close.
        .reviewSheetPresentation(
            detents: [
                line.walletRow != nil && UIDevice.current.userInterfaceIdiom == .pad ? .height(460) : .medium,
                .large
            ],
            appState: appState
        )
    }

    private var linkedSection: some View {
        Section {
            LabeledContent(line.walletRow == nil ? "Bank account" : "Apple Wallet") {
                Text(viewModel.linkedAccountDisplayName(for: line))
                    .foregroundStyle(ActualistTheme.secondaryText)
                    .lineLimit(2)
            }
            LabeledContent("Last synced") {
                Text(line.lastSyncAge)
                    .foregroundStyle(ActualistTheme.secondaryText)
            }
            if let row = line.walletRow {
                Text(row.status)
                    .font(.subheadline)
                    .foregroundStyle(row.needsAttention ? ActualistTheme.danger : ActualistTheme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if line.canUnlink {
                Button(role: .destructive) {
                    Task {
                        await viewModel.unlinkSelected()
                        dismiss()
                    }
                } label: {
                    SettingsActionLabel(
                        title: line.walletRow == nil ? "Unlink Bank Account" : "Unlink Apple Wallet",
                        systemImage: "minus.circle"
                    )
                }
                .disabled(viewModel.isPrivacyModeEnabled)
            }
        } footer: {
            Text(viewModel.isPrivacyModeEnabled && line.canUnlink ? BankSyncCopy.privacyLinkNotice : line.linkedFooterText)
                .font(.caption)
                .foregroundStyle(ActualistTheme.secondaryText)
        }
        .settingsSectionChrome()
    }

    private var linkSection: some View {
        Section {
            if viewModel.isPrivacyModeEnabled {
                Text(BankSyncCopy.privacyLinkNotice)
                    .foregroundStyle(ActualistTheme.secondaryText)
            } else if !viewModel.canLinkAccounts {
                Text(BankSyncCopy.linkUnavailableText(enableBanking: viewModel.enableBankingSupport))
                    .foregroundStyle(ActualistTheme.secondaryText)
            } else {
                switch viewModel.remoteAccountsStatus {
                case .idle, .loading:
                    Text("Loading bank accounts…")
                        .foregroundStyle(ActualistTheme.secondaryText)
                case .failed(let message):
                    Text(viewModel.isPrivacyModeEnabled ? UserFacingErrorText.genericFailure : message)
                        .foregroundStyle(ActualistTheme.danger)
                case .ready:
                    if viewModel.linkableRemoteAccounts.isEmpty {
                        Text("No bank accounts found.")
                            .foregroundStyle(ActualistTheme.secondaryText)
                    }
                }
            }
            ForEach(viewModel.linkableRemoteAccounts, id: \.accountID) { remote in
                Button {
                    selectedRemoteID = remote.accountID
                    Task {
                        await viewModel.link(selectedRemote: remote)
                        dismiss()
                    }
                } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(viewModel.remoteAccountDisplayName(remote))
                                .foregroundStyle(ActualistTheme.primaryText)
                            if let institution = viewModel.institutionDisplayName(remote) {
                                Text(institution)
                                    .font(.caption)
                                    .foregroundStyle(ActualistTheme.secondaryText)
                            }
                        }
                        Spacer()
                        if selectedRemoteID == remote.accountID {
                            ProgressView()
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!viewModel.canLinkAccounts)
            }
        } header: {
            Text("Link a Bank Account")
        } footer: {
            if !viewModel.isPrivacyModeEnabled {
                Text("Linking does not download transactions. Tap Sync All afterward to get them.")
                    .font(.caption)
                    .foregroundStyle(ActualistTheme.secondaryText)
            }
        }
        .settingsSectionChrome()
    }
}
