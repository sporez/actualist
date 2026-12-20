import SwiftUI

struct CategoryMonthDetailsView: View {
    let details: CategoryMonthDetails

    var body: some View {
        NavigationStack {
            CategoryMonthDetailsContent(details: details)
        }
        .reviewSheetDetents([.large])
        .appSwitcherPrivacyAwareDragIndicator()
    }
}

struct CategoryMonthDetailsContent: View {
    @Environment(AppState.self) private var appState
    @State private var viewModel: CategoryMonthDetailsViewModel
    @State private var templateEditorTarget: BudgetTemplateEditorTarget?
    let presentation: AccountTransactionsPresentation

    init(
        details: CategoryMonthDetails,
        presentation: AccountTransactionsPresentation = .navigation
    ) {
        _viewModel = State(initialValue: CategoryMonthDetailsViewModel(details: details))
        self.presentation = presentation
    }

    var body: some View {
        AccountTransactionsView(
            scope: .category(viewModel.details),
            categoryModel: viewModel,
            onChanged: {
                Task { await viewModel.refresh(using: appState) }
            },
            categoryCarryoverIsEnabled: viewModel.details.semantics.showsBalance ? viewModel.isCarryoverEnabled : nil,
            categoryNotePresentation: appState.settings.randomizedDisplayValuesEnabled
                ? nil
                : viewModel.categoryNotePresentation,
            categoryCarryoverIsUpdating: viewModel.isUpdatingCarryover,
            canEditCategoryCarryover: true,
            categoryCarryoverErrorMessage: viewModel.carryoverErrorMessage,
            onCategoryCarryoverChanged: { enabled in
                Task { await viewModel.setCarryover(enabled, using: appState) }
            },
            templateDoor: viewModel.templateDoor,
            onOpenTemplates: {
                templateEditorTarget = BudgetTemplateEditorTarget(
                    categoryID: viewModel.details.category.id,
                    categoryName: viewModel.details.category.name.actualistCategoryNameParts.name,
                    month: viewModel.details.month
                )
            },
            presentation: presentation
        )
        .task { await viewModel.refresh(using: appState) }
        .onChange(of: appState.dataRevision(of: CategoryMonthDetailsViewModel.followedCaches)) { _, revision in
            Task { await viewModel.followChange(revision, using: appState) }
        }
        .onChange(of: appState.settings.randomizedDisplayValuesEnabled) {
            Task {
                await viewModel.refreshNote(using: appState)
                await viewModel.refreshTemplateDoor(using: appState)
            }
        }
        .sheet(item: $templateEditorTarget) { target in
            BudgetTemplateEditorView(target: target) {
                Task { await viewModel.refresh(using: appState) }
            }
            .appSwitcherPrivacyProtected(using: appState)
        }
    }
}
