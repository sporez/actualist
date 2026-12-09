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
            isDemoMode: appState.isDemoMode
        )
        return Self(model: model, load: model.load)
    }
}

extension EnvironmentValues {
    @Entry var makeBankSyncScreenSession: @MainActor (AppState, String) -> BankSyncScreenSession =
        BankSyncScreenSession.live
}
