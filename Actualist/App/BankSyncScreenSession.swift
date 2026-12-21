import SwiftUI

struct BankSyncScreenSession {
    let model: BankSyncViewModel
    let load: @MainActor () async -> Void

    @MainActor
    static func live(appState: AppState, budgetID: String) -> Self {
        let store = appState.localFirstStore
        let model = BankSyncViewModel(
            bankSync: store.bankSync,
            runs: store.bankSyncPlans,
            simpleFIN: store.simpleFIN,
            enableBanking: store.enableBanking,
            budgetID: budgetID,
            currency: store.budgetCurrency(budgetID: budgetID),
            isDemoMode: appState.isDemoMode,
            isPrivacyModeEnabled: appState.settings.randomizedDisplayValuesEnabled,
            wallet: appState.isDemoMode || AppInstallationIdentity.current != .production ? nil : WalletImportCoordinator(
                repository: appState.walletImportRepository,
                budgetID: budgetID,
                budgetName: appState.settings.selectedBudgetName ?? "your budget",
                suggestions: appState.walletAccountLinks(budgetID: budgetID)
            ),
            backgroundExecution: store.backgroundExecution
        )
        return Self(model: model, load: model.load)
    }
}

enum BankSyncScreenSource: Equatable {
    case live
    #if DEBUG
    case preview
    #endif

    @MainActor
    func walletRepository(appState: AppState, budgetID: String) -> any WalletImportRepositoryProtocol {
        #if DEBUG
        if self == .preview, let fixture = BankSyncPreviewRepository.fixture(appState: appState, budgetID: budgetID) {
            return fixture
        }
        #endif
        return appState.walletImportRepository
    }

    @MainActor
    func makeSession(appState: AppState, budgetID: String) -> BankSyncScreenSession {
        switch self {
        case .live:
            BankSyncScreenSession.live(appState: appState, budgetID: budgetID)
        #if DEBUG
        case .preview:
            BankSyncPreviewRepository.makeSession(appState: appState, budgetID: budgetID)
        #endif
        }
    }
}

extension EnvironmentValues {
    @Entry var bankSyncScreenSource: BankSyncScreenSource = .live
}
