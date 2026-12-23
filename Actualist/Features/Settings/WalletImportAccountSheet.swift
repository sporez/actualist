import SwiftUI

struct WalletImportAccountSheet: View {
    @Environment(AppState.self) private var appState
    @Bindable var coordinator: WalletImportCoordinator
    @State private var creatingFor: WalletAccount?
    @State private var creation = AddAccountViewModel()

    var body: some View {
        Form {
            ReviewSheetListHeader(title: "Link Apple Wallet")
            if coordinator.isPrivacyModeEnabled {
                Text(BankSyncCopy.privacyLinkNotice)
                    .font(.footnote)
            }
            Section {
                ForEach(coordinator.sources) { source in
                    Menu {
                        Button("Skip") { coordinator.select(nil, for: source) }
                        ForEach(coordinator.destinations) { account in
                            let reason = coordinator.unavailableReason(account, for: source)
                            Button {
                                coordinator.select(account.id, for: source)
                            } label: {
                                Text(coordinator.destinationDisplayName(account))
                                if let reason {
                                    Text(reason)
                                } else if coordinator.isSuggestion(account, for: source) {
                                    Text("Previously used")
                                }
                            }
                            .disabled(reason != nil)
                        }
                        Button("Create Account", systemImage: "plus") { creatingFor = source }
                    } label: {
                        LabeledContent(coordinator.sourceDisplayName(source)) {
                            HStack(spacing: 6) {
                                Text(coordinator.destinationName(for: source))
                                    .multilineTextAlignment(.trailing)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption.weight(.semibold))
                            }
                            .foregroundStyle(ActualistTheme.secondaryText)
                        }
                    }
                    .disabled(coordinator.isPrivacyModeEnabled)
                    .accessibilityLabel(Text(coordinator.sourceDisplayName(source)))
                    .accessibilityValue(Text(coordinator.destinationName(for: source)))
                }
            } header: {
                Text("Choose accounts in \(coordinator.budgetDisplayName)")
            } footer: {
                Text("Skip any accounts you don’t want to link. Unlink an existing feed before choosing its destination.")
            }
            .settingsSectionChrome()
            Section {
                Toggle("Include last 14 days", isOn: $coordinator.includeHistory)
            } footer: {
                Text("Otherwise, imports start when you link. Bank Sync matches existing transactions within the dates you share.")
            }
            .settingsSectionChrome()
            Section {
                Text("Bank Sync imports activity into \(coordinator.budgetDisplayName). If this budget syncs, transactions and the starting balance go to your Actual server and are visible to anyone who shares the budget.")
                    .font(.footnote)
                if let message = coordinator.message { SettingsErrorText(message: message) }
            }
            .settingsSectionChrome()
        }
        .themedList()
        .disabled(coordinator.phase == .saving)
        .interactiveDismissDisabled(coordinator.phase == .saving)
        .reviewSheetBottomBar {
            ReviewSheetSecondaryButton(title: "Cancel", role: nil) { coordinator.cancel() }
                .disabled(coordinator.phase == .saving)
            ReviewSheetPrimaryButton {
                Task { await coordinator.save() }
            } label: {
                Text("Link Accounts")
            }
            .disabled(!coordinator.canSave)
        }
        .onChange(of: coordinator.isPrivacyModeEnabled) { _, enabled in
            if enabled { creatingFor = nil }
        }
        .sheet(item: $creatingFor) { source in
            AddAccountSheet(viewModel: creation, sessionIsCurrent: {
                coordinator.canCreateAccount(in: appState.settings.selectedBudgetID)
            }) { id in
                Task { await coordinator.created(id, for: source) }
            }
            .environment(appState)
        }
        .reviewSheetPresentation(appState: appState)
    }
}
