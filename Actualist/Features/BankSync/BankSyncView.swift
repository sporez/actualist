import SwiftUI

/// Settings → Budget & Data → Bank Sync (plan Phase 4, Settings-only MVP).
/// Layout and bindings only: state, copy, and write coordination live in
/// `BankSyncViewModel` and the store.
struct BankSyncView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.bankSyncScreenSource) private var screenSource
    @State private var viewModel: BankSyncViewModel?

    private struct Session: Hashable {
        let generation: Int
        let server: String?
        let budgetID: String?
    }

    var body: some View {
        let sessionID = Session(
            generation: appState.localFirstStore.budgetSessionGeneration,
            server: appState.localFirstStore.openedServerURLString,
            budgetID: appState.settings.selectedBudgetID
        )
        Group {
            if let viewModel {
                BankSyncScreen(viewModel: viewModel)
                    .id(sessionID)
            } else {
                ProgressView()
            }
        }
        .themedList()
        .navigationTitle("Bank Sync")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: sessionID) {
            viewModel = nil
            guard let budgetID = appState.settings.selectedBudgetID else {
                return
            }
            let session = screenSource.makeSession(appState: appState, budgetID: budgetID)
            viewModel = session.model
            await session.load()
        }
    }
}

private struct BankSyncScreen: View {
    @Environment(AppState.self) private var appState
    @Environment(\.scenePhase) private var scenePhase
    @Bindable var viewModel: BankSyncViewModel
    private var isDemoMode: Bool { viewModel.isDemoMode }

    var body: some View {
        List {
            serverSection
            let changes = viewModel.resultLines
            if !changes.isEmpty {
                Section("Changes") {
                    ForEach(changes) { line in
                        BankSyncResultRow(line: line)
                    }
                }
                .settingsSectionChrome()
            }
            if !isDemoMode, viewModel.showsSimpleFINTokenSection {
                deviceTokenSection
                    .disabled(viewModel.isSyncing)
            }
            backgroundSyncSection
            accountsSection
        }
        .onChange(of: appState.settings.randomizedDisplayValuesEnabled, initial: true) { _, isEnabled in
            viewModel.updatePrivacyMode(isEnabled)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await viewModel.wallet?.returnedFromSettings() }
            }
        }
        .sheet(item: Binding(
            get: { viewModel.selectedLine },
            set: { line in
                if line == nil {
                    viewModel.dismissAccountSheet()
                }
            }
        )) { line in
            BankSyncAccountSheet(viewModel: viewModel, presentedLine: line)
                .environment(appState)
        }
        .sheet(isPresented: .presented(
            when: { viewModel.wallet?.isPresented == true },
            onDismiss: { viewModel.wallet?.cancel() }
        )) {
            if let wallet = viewModel.wallet {
                WalletImportAccountSheet(coordinator: wallet)
                    .environment(appState)
            }
        }
    }

    private var serverSection: some View {
        Section {
            LabeledContent(viewModel.connections.title) {
                Text(viewModel.connections.text)
                    .foregroundStyle(ActualistTheme.secondaryText)
            }

            if let summary = viewModel.lastRunSummary, let caption = viewModel.lastRunCaption {
                VStack(alignment: .leading, spacing: 4) {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("Last sync")
                            Spacer(minLength: 8)
                            Text(caption).font(.caption).foregroundStyle(ActualistTheme.secondaryText)
                        }
                        VStack(alignment: .leading) {
                            Text("Last sync")
                            Text(caption).font(.caption).foregroundStyle(ActualistTheme.secondaryText)
                        }
                    }
                    if let headline = summary.headline {
                        Text(headline)
                            .font(.subheadline)
                            .foregroundStyle(ActualistTheme.primaryText)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        if let detail = summary.detail, let attention = summary.attention {
                            let warning = Text(attention).foregroundStyle(ActualistTheme.danger)
                            ViewThatFits(in: .horizontal) {
                                Text("\(detail) · \(warning)")
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(detail)
                                    warning
                                }
                            }
                        } else if let detail = summary.detail {
                            Text(detail)
                        } else if let attention = summary.attention {
                            Text(attention).foregroundStyle(ActualistTheme.danger)
                        }
                        if let notice = summary.notice { Text(notice) }
                    }
                    .font(.footnote)
                    .foregroundStyle(ActualistTheme.secondaryText)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            }

            if let message = viewModel.failureMessage {
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(ActualistTheme.danger)
            }

            Button {
                Task { await viewModel.syncAll() }
            } label: {
                HStack {
                    SettingsActionLabel(
                        title: viewModel.syncButtonTitle,
                        systemImage: "arrow.triangle.2.circlepath"
                    )
                    if viewModel.isSyncing { ProgressView() }
                }
            }
            .disabled(!viewModel.canSyncAll)
        } header: {
            Text("Bank Connection")
        } footer: {
            if let footer = viewModel.connections.footer {
                Text(footer)
                    .font(.caption)
                    .foregroundStyle(ActualistTheme.secondaryText)
            }
        }
        .settingsSectionChrome()
    }

    private var backgroundSyncSection: some View {
        Section {
            Toggle("Background Bank Sync", isOn: backgroundSyncSelection)
                .disabled(isDemoMode || (!viewModel.canEnableBackgroundSync && !backgroundSyncSelection.wrappedValue))
        } header: {
            Text("Background Sync")
        } footer: {
            Text(BankSyncCopy.backgroundSyncFooter(
                support: viewModel.serverSupport,
                enableBanking: viewModel.enableBankingSupport,
                hasDeviceKey: viewModel.hasDeviceKey,
                phase: viewModel.phase,
                hasWallet: viewModel.hasWallet,
                isDemoMode: isDemoMode
            ))
            .font(.caption)
            .foregroundStyle(ActualistTheme.secondaryText)
        }
        .settingsSectionChrome()
    }

    private var backgroundSyncSelection: Binding<Bool> {
        Binding {
            appState.settings.simplefinBackgroundSyncEnabled
        } set: { isEnabled in
            Task {
                await appState.updateBackgroundBankSyncEnabled(isEnabled)
            }
        }
    }

    private var deviceTokenSection: some View {
        Section {
            if viewModel.hasDeviceKey {
                Button(role: .destructive) {
                    Task { await viewModel.forgetDeviceKey() }
                } label: {
                    SettingsActionLabel(
                        title: "Disconnect",
                        systemImage: "minus.circle"
                    )
                }
            } else {
                TextField("Paste setup token", text: $viewModel.draftSetupToken, axis: .vertical)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button {
                    Task { await viewModel.claimDeviceToken() }
                } label: {
                    SettingsActionLabel(
                        title: viewModel.isClaiming ? "Connecting…" : "Connect",
                        systemImage: "link"
                    )
                }
                .disabled(!viewModel.canClaimDeviceToken)
            }
        } header: {
            Text("SimpleFIN Token")
        } footer: {
            Text("Paste your one-time SimpleFIN setup token. Your connection details stay on this device.")
                .font(.caption)
                .foregroundStyle(ActualistTheme.secondaryText)
        }
        .settingsSectionChrome()
    }

    private var accountsSection: some View {
        let accounts = viewModel.displayedAccounts
        return Section {
            if let wallet = viewModel.wallet {
                WalletLinkAction(coordinator: wallet)
                    .disabled(viewModel.isSyncing)
            }
            if accounts.isEmpty {
                Text(viewModel.phase == .loading ? "Loading accounts…" : "No accounts in this budget.")
                    .foregroundStyle(ActualistTheme.secondaryText)
            }
            ForEach(accounts) { line in
                Button {
                    viewModel.selectAccount(line.id)
                } label: {
                    BankSyncAccountRow(line: line)
                }
                .buttonStyle(.plain)
                .disabled(viewModel.isSyncing)
            }
        } header: {
            Text("Accounts")
        } footer: {
            Text(BankSyncCopy.accountsFooter(
                support: viewModel.serverSupport,
                hasDeviceKey: viewModel.hasDeviceKey,
                enableBanking: viewModel.enableBankingSupport
            ))
            .font(.caption)
            .foregroundStyle(ActualistTheme.secondaryText)
        }
        .settingsSectionChrome()
    }
}

private struct BankSyncAccountRow: View {
    let line: BankSyncAccountLine

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(dotColor)
                .frame(width: 8, height: 8)
            if let status = line.statusText {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        accountLabel
                        Spacer(minLength: 0)
                        statusLabel(status)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        accountLabel
                        statusLabel(status)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                accountLabel
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(ActualistTheme.secondaryText)
        }
        .contentShape(Rectangle())
    }

    private var accountLabel: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(line.name)
                .foregroundStyle(ActualistTheme.primaryText)
            Text(line.subtitle)
                .font(.caption)
                .foregroundStyle(ActualistTheme.secondaryText)
            if let hint = line.statusHintText {
                Text(hint)
                    .font(.caption)
                    .foregroundStyle(ActualistTheme.secondaryText)
            }
        }
    }

    private func statusLabel(_ status: String) -> some View {
        Text(status)
            .font(.caption.weight(.semibold))
            .foregroundStyle(dotColor)
    }

    private var dotColor: Color {
        switch line.statusColorKind {
        case .healthy: return ActualistTheme.positive
        case .pending: return ActualistTheme.warning
        case .failed: return ActualistTheme.danger
        case .none: return ActualistTheme.secondaryText
        }
    }
}
