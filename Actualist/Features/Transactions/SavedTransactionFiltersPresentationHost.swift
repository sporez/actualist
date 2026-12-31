import Observation
import SwiftUI

@MainActor
@Observable
final class SavedTransactionFiltersPresentation {
    private(set) var coordinator: SavedTransactionFiltersCoordinator?
    private(set) var isPresented = false

    func present(viewModel: AccountTransactionsViewModel, appState: AppState) {
        guard let budgetID = appState.settings.selectedBudgetID else { return }
        let store = appState.localFirstStore
        let sessionGeneration = store.budgetSessionGeneration
        let mutationContext = SavedTransactionFilterMutationContext(
            budgetID: budgetID,
            generation: sessionGeneration
        )
        let transactionRepository = appState.transactionRepository
        let isCurrentSession = {
            appState.settings.selectedBudgetID == budgetID
                && store.budgetSessionGeneration == sessionGeneration
        }
        let onActiveFilterSaved: (SavedTransactionFilter) -> Void = { filter in
            Task {
                guard isCurrentSession(), let conditions = filter.queryConditions, let join = filter.queryJoin else { return }
                await viewModel.applyStructuredConditions(
                    conditions,
                    join: join,
                    savedFilterID: filter.id,
                    budgetID: budgetID,
                    repository: transactionRepository
                )
            }
        }
        let coordinator = SavedTransactionFiltersCoordinator(
            mutationContext: mutationContext,
            repository: store.savedFilters,
            conditions: viewModel.activeFeedQuery.conditions,
            join: viewModel.activeFeedQuery.conditionsJoin,
            status: viewModel.statusFilter,
            activeFilterID: viewModel.activeSavedFilterID,
            defaultFilterStore: viewModel.scope == .spending ? appState : nil,
            currency: store.budgetCurrency(budgetID: budgetID),
            currentRevisions: {
                guard isCurrentSession() else { return nil }
                return (appState.dataRevision(of: [.savedFilters]) ?? 0, store.cacheCoherence.revisions.latest)
            },
            loadNames: { [repository = appState.ruleRepository] in
                try? await repository.ruleEditorOptions(budgetID: budgetID)
            },
            onActiveFilterSaved: onActiveFilterSaved
        ) { [weak self] filter in
            guard isCurrentSession() else { return }
            self?.dismiss()
            Task {
                guard isCurrentSession() else { return }
                await viewModel.selectSavedFilter(filter, budgetID: budgetID, repository: transactionRepository)
            }
        }
        self.coordinator = coordinator
        isPresented = true
    }

    func dismiss() {
        coordinator?.cancel()
        coordinator = nil
        isPresented = false
    }
}

struct SavedTransactionFiltersPresentationHost: ViewModifier {
    @Environment(AppState.self) private var appState
    @Bindable var presentation: SavedTransactionFiltersPresentation

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: sheetBinding) {
                if let coordinator = presentation.coordinator {
                    SavedTransactionFiltersView(coordinator: coordinator)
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
