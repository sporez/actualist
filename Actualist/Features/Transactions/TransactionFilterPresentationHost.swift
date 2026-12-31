import Observation
import SwiftUI

@MainActor
@Observable
final class TransactionFilterPresentation {
    let workflow = TransactionFilterWorkflow()
    let savedFilters = SavedTransactionFiltersPresentation()
    private(set) var isPresented = false

    func present(
        viewModel: AccountTransactionsViewModel,
        budgetID: String?,
        currency: BudgetCurrency,
        repository: any TransactionRepositoryProtocol
    ) {
        workflow.configure(
            viewModel.filterSelection.draft,
            currency: currency,
            onApply: { draft in
                viewModel.changeFilters(budgetID: budgetID, repository: repository) { $0.apply(draft) }
            }
        )
        isPresented = true
    }

    func dismiss() {
        workflow.cancelLoading()
        isPresented = false
    }
}

struct TransactionFilterPresentationHost: ViewModifier {
    @Environment(AppState.self) private var appState
    @Bindable var presentation: TransactionFilterPresentation
    let viewModel: AccountTransactionsViewModel
    /// Whether this screen asks before a replacement. The root view does for Spending.
    let asksHere: Bool

    func body(content: Content) -> some View {
        content
            .modifier(SavedTransactionFiltersPresentationHost(presentation: presentation.savedFilters))
            .sheet(isPresented: sheetBinding) {
                if let budgetID = appState.settings.selectedBudgetID {
                    TransactionFilterSheet(
                        workflow: presentation.workflow,
                        budgetID: budgetID,
                        repository: appState.transactionRepository,
                        availableAccounts: appState.accountRepository
                            .accountDisplays(budgetID: budgetID)
                            .map(\.account)
                    )
                    .appSwitcherPrivacyProtected(using: appState)
                } else {
                    ChooseBudgetUnavailableView()
                }
            }
            .onBudgetSessionChange { presentation.dismiss() }
            .modifier(OptionalReplacementAlert(replacement: asksHere ? viewModel.filterReplacement : nil))
            // Spending's list is cleaned up by the root view, on whatever screen the deletion arrives.
            .onChange(of: asksHere ? appState.dataRevision(of: [.savedFilters]) : nil) {
                DeletedSavedFilter.forget(in: TransactionFilterContext(appState), list: viewModel)
            }
    }

    private var sheetBinding: Binding<Bool> {
        .presented(
            when: { presentation.isPresented },
            onDismiss: { presentation.dismiss() }
        )
    }
}

private struct OptionalReplacementAlert: ViewModifier {
    let replacement: TransactionFilterReplacement?

    func body(content: Content) -> some View {
        if let replacement {
            content.modifier(TransactionFilterReplacementAlert(replacement: replacement, host: .list))
        } else {
            content
        }
    }
}
