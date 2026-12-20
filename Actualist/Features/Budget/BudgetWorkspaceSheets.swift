import SwiftUI

struct BudgetWorkspaceSheets: ViewModifier {
    @Environment(AppState.self) private var appState
    @Environment(ReviewPromptCoordinator.self) private var reviewPrompt: ReviewPromptCoordinator?
    @Bindable var actions: BudgetWorkspaceActions
    let viewport: BudgetViewportModel

    func body(content: Content) -> some View {
        content
            .sheet(item: .presentedItem({ actions.sheet }, onDismiss: { actions.dismissSheet() }), onDismiss: {
                Task { await viewport.refreshVisibleMonths() }
            }) { sheet in
                sheetContent(sheet)
                    .appSwitcherPrivacyProtected(using: appState)
            }
            .modifier(BudgetTemplateConfirmationModifier(
                confirmation: Binding(get: { actions.confirmation }, set: { actions.setConfirmation($0) }),
                categoryID: actions.actionCategoryID,
                month: actions.actionMonth,
                modeIdentity: viewport.modeIdentity,
                apply: { confirmation, reviewRevision, excluded in
                    Task {
                        if await actions.applyConfirmation(
                            confirmation, reviewRevision: reviewRevision, excluding: excluded, using: appState
                        ) {
                            reviewPrompt?.recordSuccessfulAction()
                        }
                    }
                }
            ))
            .sensoryFeedback(.success, trigger: actions.categoryLifecycle.successFeedback)
            .onChange(of: appState.settings.selectedBudgetID) { _, budgetID in
                actions.reconcileHoldPresentation(budgetID: budgetID, modeIdentity: nil)
            }
            .onChange(of: viewport.budgetID) { _, budgetID in
                actions.reconcileHoldPresentation(budgetID: budgetID, modeIdentity: viewport.modeIdentity)
            }
            .onChange(of: viewport.modeIdentity) { _, modeIdentity in
                actions.reconcileHoldPresentation(budgetID: viewport.budgetID, modeIdentity: modeIdentity)
            }
    }

    @ViewBuilder
    private func sheetContent(_ sheet: BudgetWorkspaceSheet) -> some View {
        switch sheet {
        case .history:
            HistoryView()
        case .schedules:
            SchedulesSheet()
        case .uncategorized(let month):
            UncategorizedTransactionsView(
                sessionGeneration: appState.localFirstStore.budgetSessionGeneration,
                month: month,
                cachedSnapshot: nil,
                onChanged: { Task { await viewport.refreshVisibleMonths() } },
                onResolvedAll: { actions.dismissSheet() }
            )
        case .overspent:
            if let model = actions.actionModel {
                BudgetOverspentCategoriesView(viewModel: model, isPrivacyModeEnabled: appState.settings.randomizedDisplayValuesEnabled)
            }
        case .moveMoney:
            if let model = actions.actionModel {
                BudgetMoveMoneyView(viewModel: model, onSaved: {
                    Task { await viewport.refreshVisibleMonths() }
                })
            }
        case .note(let target):
            if let budgetID = viewport.budgetID {
                EntityNotesView(
                    target: target,
                    budgetID: budgetID,
                    isPrivacyModeEnabled: appState.settings.randomizedDisplayValuesEnabled,
                    repository: appState.localFirstStore.entityNotes,
                    onSaved: { Task { await viewport.refreshVisibleMonths() } }
                )
            }
        case .templates(let target):
            BudgetTemplateEditorView(target: target) {
                Task { await viewport.refreshVisibleMonths() }
            }
        case .hold(let target):
            BudgetHoldSheet(target: target)
        case .categoryLifecycle(let lifecycleSheet):
            BudgetCategoryLifecycleContent(
                controller: actions.categoryLifecycle,
                sheet: lifecycleSheet,
                selectedMonth: actions.actionMonth,
                budgetID: actions.actionBudgetID,
                repository: appState.localFirstStore.categoryLifecycle,
                onSaved: {}
            )
        }
    }
}
