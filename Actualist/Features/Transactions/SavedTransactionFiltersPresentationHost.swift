import Observation
import SwiftUI

@MainActor
@Observable
final class SavedTransactionFiltersPresentation {
    private(set) var coordinator: SavedTransactionFiltersCoordinator?
    /// Asks before a filter picked here replaces unsaved conditions.
    private(set) var replacement: TransactionFilterReplacement?
    private(set) var isPresented = false

    func present(viewModel: AccountTransactionsViewModel, appState: AppState) {
        guard let context = TransactionFilterContext(appState) else { return }
        let store = appState.localFirstStore
        let budgetID = context.budgetID
        let replacement = viewModel.filterReplacement
        let replace: (SavedTransactionFilter, Bool) -> Void = { [weak self] filter, setsDefault in
            replacement.replace(
                with: .saved(filter), setsDefault: setsDefault, from: .savedFilters, in: context,
                onReplaced: { self?.dismiss() }
            )
        }
        coordinator = SavedTransactionFiltersCoordinator(
            mutationContext: SavedTransactionFilterMutationContext(budgetID: budgetID, generation: context.generation),
            repository: store.savedFilters,
            filters: { viewModel.filterSelection },
            defaultFilterStore: viewModel.scope == .spending ? appState : nil,
            currency: store.budgetCurrency(budgetID: budgetID),
            currentRevisions: {
                guard context.isCurrent() else { return nil }
                return (appState.dataRevision(of: [.savedFilters]) ?? 0, store.cacheCoherence.revisions.latest)
            },
            loadNames: { [repository = appState.ruleRepository] in
                try? await repository.ruleEditorOptions(budgetID: budgetID)
            },
            onSaved: { filter in
                viewModel.changeFilters(budgetID: budgetID, repository: context.repository) {
                    $0.replace(with: .saved(filter))
                }
            },
            onDeleted: { DeletedSavedFilter.forget(in: context, list: viewModel) },
            onSetDefault: { replace($0, true) },
            onApply: { replace($0, false) }
        )
        self.replacement = replacement
        isPresented = true
    }

    func dismiss() {
        coordinator?.cancel()
        coordinator = nil
        replacement?.withdraw(from: .savedFilters)
        replacement = nil
        isPresented = false
    }
}

struct SavedTransactionFiltersPresentationHost: ViewModifier {
    @Environment(AppState.self) private var appState
    @Bindable var presentation: SavedTransactionFiltersPresentation

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: sheetBinding) {
                if let coordinator = presentation.coordinator, let replacement = presentation.replacement {
                    SavedTransactionFiltersView(coordinator: coordinator)
                        .modifier(TransactionFilterReplacementAlert(replacement: replacement, host: .savedFilters))
                        .appSwitcherPrivacyProtected(using: appState)
                } else {
                    ContentUnavailableView("Saved Filters Unavailable", systemImage: "bookmark")
                        .presentationBackground(ActualistTheme.background)
                }
            }
            .onBudgetSessionChange { presentation.dismiss() }
    }

    private var sheetBinding: Binding<Bool> {
        .presented(
            when: { presentation.isPresented },
            onDismiss: { presentation.dismiss() }
        )
    }
}
