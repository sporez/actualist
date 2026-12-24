import SwiftUI

struct AccountTransactionActionsMenu: View {
    @Environment(AppState.self) private var appState
    @Environment(\.bankSyncScreenSource) private var bankSyncSource
    @Environment(\.scenePhase) private var scenePhase
    @State private var bankSync = AccountBankSyncCoordinator()
    let accountID: String
    let lifecycleCoordinator: AccountLifecycleCoordinator
    let viewModel: AccountTransactionsViewModel
    let budgetID: String?
    let repository: any TransactionRepositoryProtocol
    /// Nil when the budget has no synced preferences; the item is hidden.
    let runningBalanceSetting: Bool?
    let onReconcile: () -> Void
    let onBankSync: @MainActor () -> Void
    let onMoreFilters: () -> Void
    let onSavedFilters: () -> Void
    let onSelectTransactions: () -> Void
    let onExportCSV: () -> Void
    let onImportCSV: () -> Void

    var body: some View {
        let identity = AccountBankSyncCoordinator.Identity(
            budgetID: budgetID, accountID: accountID, generation: appState.localFirstStore.budgetSessionGeneration,
            server: appState.localFirstStore.openedServerURLString,
            linkRevision: appState.localFirstStore.walletImport.linkRevision
        )
        Menu {
            AccountLifecycleMenu(accountID: accountID, coordinator: lifecycleCoordinator)
            Button(action: onReconcile) {
                Label("Reconcile", systemImage: "checkmark.seal")
            }
            if bankSync.isLinked(identity) {
                Button {
                    Task {
                        await bankSync.sync(
                            identity, isPrivacyModeEnabled: appState.settings.randomizedDisplayValuesEnabled,
                            onCompleted: onBankSync
                        )
                    }
                } label: {
                    Label(bankSync.title, systemImage: "arrow.triangle.2.circlepath")
                }
                .disabled(bankSync.isSyncing)
                .accessibilityIdentifier("account-bank-sync-now")
            }
            if let runningBalanceSetting {
                Button {
                    Task {
                        await viewModel.setRunningBalance(
                            !runningBalanceSetting, budgetID: budgetID, repository: repository
                        )
                    }
                } label: {
                    Label(
                        runningBalanceSetting ? "Hide Running Balance" : "Show Running Balance",
                        systemImage: "plusminus"
                    )
                }
                .disabled(viewModel.isUpdatingRunningBalance)
                .accessibilityIdentifier("account-running-balance-toggle")
            }
            Menu {
                Button(action: onImportCSV) {
                    Label("Import Transactions…", systemImage: "square.and.arrow.down")
                }
                .accessibilityIdentifier("account-import-csv")
                Button(action: onExportCSV) {
                    Label("Export CSV…", systemImage: "tablecells")
                }
                .accessibilityIdentifier("account-export-csv")
            } label: {
                Label("Import / Export", systemImage: "square.and.arrow.up.on.square")
            }
            .accessibilityIdentifier("account-import-export-menu")

            TransactionFeedFilterMenu(
                viewModel: viewModel,
                budgetID: budgetID,
                repository: repository,
                onMoreFilters: onMoreFilters,
                onSavedFilters: onSavedFilters,
                showsTitle: true
            )
            Button("Select Transactions", systemImage: "checkmark.circle", action: onSelectTransactions)
                .accessibilityIdentifier("transaction-selection-enter")
        } label: {
            Image(systemName: "ellipsis")
        }
        .accessibilityLabel("Account Actions")
        .task(id: identity) {
            await bankSync.prepare(identity) {
                bankSyncSource.makeSession(appState: appState, budgetID: $0).model
            }
        }
        .onChange(of: appState.settings.randomizedDisplayValuesEnabled) { bankSync.dismiss() }
        .onDisappear { bankSync.dismiss() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { bankSync.dismiss() }
        }
        .alert("Bank Sync", isPresented: .presented(
            when: { bankSync.message != nil }, onDismiss: { bankSync.dismiss() }
        )) {
            Button("OK", role: .cancel) { bankSync.dismiss() }
        } message: {
            Text(bankSync.message ?? "")
        }
    }
}
