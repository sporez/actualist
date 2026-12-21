import Observation

enum BudgetWorkspaceSheet: Identifiable, Equatable {
    case history
    case schedules
    case uncategorized(String)
    case overspent
    case moveMoney
    case note(ActualNoteTarget)
    case templates(BudgetTemplateEditorTarget)
    case hold(BudgetHoldTarget)
    case categoryLifecycle(BudgetCategoryLifecycleSheet)

    var id: String {
        switch self {
        case .history: "history"
        case .schedules: "schedules"
        case .uncategorized(let month): "uncategorized:\(month)"
        case .overspent: "overspent"
        case .moveMoney: "move-money"
        case .note(let target): "note:\(target.id)"
        case .templates(let target): "templates:\(target.id)"
        case .hold(let target): "hold:\(target.id)"
        case .categoryLifecycle(let sheet): "category-lifecycle:\(sheet.id)"
        }
    }
}

/// Owns action and sheet state for the wide budget workspace. The grid stays
/// responsible for rendering cells; this object captures the month/category
/// context before presenting an existing workflow or editor.
@MainActor
@Observable
final class BudgetWorkspaceActions {
    let viewport: BudgetViewportModel

    private(set) var sheet: BudgetWorkspaceSheet?
    private(set) var actionModel: BudgetViewModel?
    private(set) var confirmation: BudgetTemplateConfirmation?
    private(set) var actionMonth: String?
    private(set) var actionCategoryID: String?
    private(set) var actionBudgetID: String?
    var errorMessage: String? {
        actionModel?.errorMessage ?? categoryFlagWorkflow.errorMessage ?? categoryLifecycle.errorMessage
    }
    var isSubmitting: Bool {
        actionModel?.isLoading == true || categoryFlagWorkflow.isSubmitting || categoryLifecycle.isSubmitting
    }

    let categoryLifecycle = BudgetCategoryLifecycleController()

    private let categoryFlagWorkflow = BudgetCategoryFlagWorkflow()
    private var includeCarryoverCategoriesInOverspentAlerts: Bool

    init(viewport: BudgetViewportModel, includeCarryoverCategoriesInOverspentAlerts: Bool = false) {
        self.viewport = viewport
        self.includeCarryoverCategoriesInOverspentAlerts = includeCarryoverCategoriesInOverspentAlerts
    }

    func updateIncludeCarryover(_ enabled: Bool) {
        includeCarryoverCategoriesInOverspentAlerts = enabled
        actionModel?.includeCarryoverCategoriesInOverspentAlerts = enabled
    }

    func activate(budgetID: String?, using appState: AppState, monthCount: Int) async {
        // A view still tearing down may receive a layout or route update.
        guard !Task.isCancelled, let budgetID, budgetID == appState.settings.selectedBudgetID else { return }
        await viewport.activate(
            budgetID: budgetID, monthCount: monthCount,
            changeRevision: appState.dataRevision(of: BudgetViewModel.followedCaches)
        )
        guard !Task.isCancelled, appState.settings.selectedBudgetID == budgetID, viewport.budgetID == budgetID else { return }
        await applyRoute(using: appState)
    }

    func refresh(using appState: AppState) async {
        guard let budgetID = viewport.budgetID else { return }
        await appState.refreshBudgetFromPull(budgetID: budgetID) { [viewport] in
            guard viewport.budgetID == budgetID else { return }
            await viewport.refreshVisibleMonths()
        }
    }

    func openAlert(_ alert: BudgetAlert, month: String) {
        actionMonth = month
        switch alert.kind {
        case .toBudget:
            return
        case .uncategorizedTransactions:
            sheet = .uncategorized(month)
        case .overspending:
            prepareActionModel(for: month)
            sheet = .overspent
        }
    }

    func openHistory() {
        clearActionContext()
        sheet = .history
    }

    func openSchedules() {
        clearActionContext()
        sheet = .schedules
    }

    func openCreateCategory() {
        presentCategoryLifecycle(.createCategory(
            groups: categoryLifecycleGroups,
            isTrackingBudget: viewport.isTrackingBudget
        ))
    }

    func openCreateGroup() {
        presentCategoryLifecycle(.createGroup)
    }

    func openRenameCategory(_ category: BudgetMonthCategory) {
        guard viewport.isTrackingBudget || !category.isIncome else { return }
        presentCategoryLifecycle(.renameCategory(category, isTrackingBudget: viewport.isTrackingBudget))
    }

    func openRenameGroup(_ group: BudgetMonthCategoryGroup) {
        guard viewport.isTrackingBudget || !group.isIncome else { return }
        presentCategoryLifecycle(.renameGroup(group, isTrackingBudget: viewport.isTrackingBudget))
    }

    func openCategoryReorder() {
        presentCategoryLifecycle(.reorder(
            groups: categoryLifecycleGroups,
            isTrackingBudget: viewport.isTrackingBudget
        ))
    }

    func requestDeleteCategory(_ category: BudgetMonthCategory, using appState: AppState) async {
        beginDeleteContext()
        await categoryLifecycle.startDeleteCategory(
            category,
            groups: categoryLifecycleGroups,
            isTrackingBudget: viewport.isTrackingBudget,
            month: actionMonth,
            budget: budgetScope(using: appState),
            repository: appState.localFirstStore.categoryLifecycle,
            onReview: { sheet = .categoryLifecycle($0) },
            onDeleted: finishDelete
        )
    }

    func requestDeleteGroup(_ group: BudgetMonthCategoryGroup, using appState: AppState) async {
        beginDeleteContext()
        await categoryLifecycle.startDeleteGroup(
            group,
            groups: categoryLifecycleGroups,
            isTrackingBudget: viewport.isTrackingBudget,
            month: actionMonth,
            budget: budgetScope(using: appState),
            repository: appState.localFirstStore.categoryLifecycle,
            onReview: { sheet = .categoryLifecycle($0) },
            onDeleted: finishDelete
        )
    }

    func openMonthNote(_ month: String) {
        guard let target = ActualNoteTarget.budgetMonth(
            month: month,
            title: BudgetMonthNavigationPresentation.title(for: month)
        ) else { return }
        actionMonth = month
        sheet = .note(target)
    }

    func canOpenHold(_ month: String, using appState: AppState) -> Bool {
        !appState.settings.randomizedDisplayValuesEnabled
            && viewport.budgetID == appState.settings.selectedBudgetID
            && !viewport.assignmentWorkflow.isSubmitting
            && viewport.snapshot(for: month)?.isTrackingBudget == false
    }

    func openHold(_ month: String, using appState: AppState) {
        guard canOpenHold(month, using: appState),
              let budgetID = viewport.budgetID,
              let snapshot = viewport.snapshot(for: month) else {
            return
        }
        viewport.cancelAssignmentEditing()
        clearActionContext()
        actionMonth = month
        actionBudgetID = budgetID
        sheet = .hold(BudgetHoldTarget(
            budgetID: budgetID,
            month: month,
            modeIdentity: snapshot.modeIdentity
        ))
    }

    func reconcileHoldPresentation(budgetID: String?, modeIdentity: BudgetModeIdentity?) {
        guard case .hold(let target) = sheet else { return }
        guard target.budgetID == budgetID,
              target.modeIdentity == modeIdentity else {
            dismissSheet()
            return
        }
    }

    func openCategoryNote(_ category: BudgetMonthCategory, month: String) {
        guard let target = ActualNoteTarget.category(
            id: category.id,
            title: category.name.actualistCategoryNameParts.name
        ) else { return }
        actionMonth = month
        actionCategoryID = category.id
        sheet = .note(target)
    }

    func openCategoryNote(_ category: BudgetMonthCategory) {
        guard let month = viewport.selectedCategoryMonth ?? viewport.anchorMonth else { return }
        openCategoryNote(category, month: month)
    }

    func openGroupNote(_ group: BudgetMonthCategoryGroup, month: String) {
        guard let target = ActualNoteTarget.categoryGroup(id: group.id, title: group.name) else { return }
        actionMonth = month
        sheet = .note(target)
    }

    func openGroupNote(_ group: BudgetMonthCategoryGroup) {
        guard let month = viewport.anchorMonth else { return }
        openGroupNote(group, month: month)
    }

    func openTemplates(_ category: BudgetMonthCategory, month: String) {
        viewport.cancelAssignmentEditing()
        actionMonth = month
        actionCategoryID = category.id
        sheet = .templates(
            BudgetTemplateEditorTarget(
                categoryID: category.id,
                categoryName: category.name.actualistCategoryNameParts.name,
                month: month
            )
        )
    }

    func requestMonthTemplate(_ mode: BudgetTemplateApplicationMode, month: String) {
        viewport.cancelAssignmentEditing()
        actionMonth = month
        actionCategoryID = nil
        prepareActionModel(for: month)
        actionModel?.cancelAssignmentEditing()
        confirmation = mode == .overwrite ? .monthOverwrite : .monthFillEmpty
    }

    func requestCategoryTemplate(_ cell: BudgetViewportModel.SelectedCell) {
        viewport.cancelAssignmentEditing()
        actionMonth = cell.month
        actionCategoryID = cell.categoryID
        prepareActionModel(for: cell.month)
        guard let category = actionModel?.budgetMonth?.categoryGroups
            .flatMap(\.categories).first(where: { $0.id == cell.categoryID }) else {
            actionModel = nil
            return
        }
        actionModel?.beginAssignmentEditing(for: category)
        confirmation = .category
    }

    func beginMoveMoney(_ cell: BudgetViewportModel.SelectedCell) {
        guard !viewport.isTrackingBudget else { return }
        viewport.cancelAssignmentEditing()
        actionMonth = cell.month
        actionCategoryID = cell.categoryID
        prepareActionModel(for: cell.month)
        actionModel?.beginMoveMoney(for: cell.categoryID)
        sheet = .moveMoney
    }

    func setConfirmation(_ confirmation: BudgetTemplateConfirmation?) {
        self.confirmation = confirmation
    }

    @discardableResult
    func applyConfirmation(
        _ confirmation: BudgetTemplateConfirmation,
        reviewRevision: BudgetTemplateReviewRevision,
        excluding excluded: Set<String> = [],
        using appState: AppState
    ) async -> Bool {
        guard let actionModel, let actionBudgetID, let actionMonth else {
            self.confirmation = nil
            return false
        }

        self.confirmation = nil
        guard viewport.budgetID == actionBudgetID,
              appState.settings.selectedBudgetID == actionBudgetID,
              actionMonth == reviewRevision.month else { return false }
        let succeeded = await BudgetTemplateWorkflow.applyReviewed(
            confirmation,
            revision: reviewRevision,
            excluding: excluded,
            model: actionModel,
            budgetID: actionBudgetID,
            opening: budgetScope(using: appState).opening,
            repository: viewport.repository
        )
        if succeeded { ActualistHaptics.success() }
        if succeeded, viewport.budgetID == actionBudgetID, viewport.snapshot(for: actionMonth) != nil {
            await viewport.refreshVisibleMonths()
        }
        return succeeded
    }

    func setCategoryHidden(
        _ isHidden: Bool,
        category: BudgetMonthCategory,
        group: BudgetMonthCategoryGroup,
        month: String,
        using appState: AppState
    ) async {
        await categoryFlagWorkflow.commitCategoryHidden(
            isHidden,
            categoryID: category.id,
            groupHidden: BudgetCategoryVisibility.isHidden(group.hidden),
            month: month,
            budget: budgetScope(using: appState),
            repository: appState.budgetRepository,
            refresh: refreshVisibleMonths
        )
    }

    func toggleCategoryCarryover(_ category: BudgetMonthCategory, month: String, using appState: AppState) async {
        await categoryFlagWorkflow.commitCategoryCarryover(
            !category.carryover,
            category: category,
            expectedMode: viewport.snapshot(for: month)?.modeIdentity,
            month: month,
            budget: budgetScope(using: appState),
            repository: appState.budgetRepository,
            refresh: refreshVisibleMonths
        )
    }

    func setGroupHidden(
        _ isHidden: Bool,
        group: BudgetMonthCategoryGroup,
        month: String,
        using appState: AppState
    ) async {
        await categoryFlagWorkflow.commitGroupHidden(
            isHidden,
            group: group,
            month: month,
            budget: budgetScope(using: appState),
            repository: appState.budgetRepository,
            refresh: refreshVisibleMonths
        )
    }

    func toggleCategoryHidden(
        _ category: BudgetMonthCategory,
        in group: BudgetMonthCategoryGroup,
        using appState: AppState
    ) async {
        guard let month = viewport.anchorMonth else { return }
        await toggleCategoryHidden(category, in: group, month: month, using: appState)
    }

    func toggleGroupHidden(_ group: BudgetMonthCategoryGroup, using appState: AppState) async {
        guard let month = viewport.anchorMonth else { return }
        await toggleGroupHidden(group, month: month, using: appState)
    }

    func toggleCategoryHidden(
        _ category: BudgetMonthCategory,
        in group: BudgetMonthCategoryGroup,
        month: String,
        using appState: AppState
    ) async {
        await setCategoryHidden(
            !BudgetCategoryVisibility.isHidden(category.hidden),
            category: category,
            group: group,
            month: month,
            using: appState
        )
    }

    func toggleGroupHidden(
        _ group: BudgetMonthCategoryGroup,
        month: String,
        using appState: AppState
    ) async {
        await setGroupHidden(
            !BudgetCategoryVisibility.isHidden(group.hidden),
            group: group,
            month: month,
            using: appState
        )
    }

    func dismissSheet() {
        viewport.cancelAssignmentEditing()
        categoryLifecycle.cancel()
        clearActionContext()
    }

    /// Applies only budget routes. Settings remains owned by the root shell,
    /// so an unrelated settings route is deliberately left pending for it.
    func applyRoute(using appState: AppState) async {
        guard let route = appState.routeCoordinator.pendingRoute else { return }
        switch route {
        case .history:
            openHistory()
            _ = appState.routeCoordinator.consume(if: { $0 == route })
        case .uncategorized(let routedMonth):
            // The launch argument routes with no month; the compact layout shows the viewed one.
            guard let month = routedMonth.isEmpty ? viewport.visibleMonths.first : routedMonth else { return }
            actionMonth = month
            sheet = .uncategorized(month)
            _ = appState.routeCoordinator.consume(if: { $0 == route })
        case .category(let categoryID, let month):
            guard let budgetID = appState.settings.selectedBudgetID else { return }
            await viewport.load(budgetID: budgetID, anchorMonth: month)
            guard appState.routeCoordinator.pendingRoute == route,
                  viewport.budgetID == budgetID,
                  viewport.snapshot(for: month)?.month.categoryGroups
                    .flatMap(\.categories).contains(where: { $0.id == categoryID }) == true else {
                return
            }
            viewport.selectCategory(categoryID: categoryID, month: month)
            actionMonth = month
            actionCategoryID = categoryID
            _ = appState.routeCoordinator.consume(if: { $0 == route })
        default:
            return
        }
    }

    private func prepareActionModel(for month: String) {
        guard let snapshot = viewport.snapshot(for: month) else {
            actionModel = nil
            return
        }
        actionModel = BudgetViewModel(
            initialMonth: snapshot,
            initialBudgetID: viewport.budgetID
        )
        actionBudgetID = viewport.budgetID
        actionModel?.includeCarryoverCategoriesInOverspentAlerts = includeCarryoverCategoriesInOverspentAlerts
    }

    private var categoryLifecycleGroups: [BudgetMonthCategoryGroup] {
        guard let month = viewport.anchorMonth else { return [] }
        return viewport.snapshot(for: month)?.month.categoryGroups ?? []
    }

    private func presentCategoryLifecycle(_ lifecycleSheet: BudgetCategoryLifecycleSheet) {
        clearActionContext()
        categoryLifecycle.prepare(lifecycleSheet)
        actionMonth = viewport.anchorMonth
        actionBudgetID = viewport.budgetID
        sheet = .categoryLifecycle(lifecycleSheet)
    }

    private func budgetScope(using appState: AppState) -> BudgetActionBudgetScope {
        BudgetActionBudgetScope(
            visible: { [viewport] in viewport.budgetID },
            selected: { appState.settings.selectedBudgetID },
            opening: BudgetActionOpening { [store = appState.localFirstStore] in store.budgetSessionGeneration }
        )
    }

    private func refreshVisibleMonths() async {
        await viewport.refreshVisibleMonths()
    }

    /// A delete remembers the month and budget it started on.
    private func beginDeleteContext() {
        clearActionContext()
        actionMonth = viewport.anchorMonth
        actionBudgetID = viewport.budgetID
    }

    private func finishDelete() async {
        clearActionContext()
        await viewport.refreshVisibleMonths()
    }

    private func clearActionContext() {
        sheet = nil
        actionModel = nil
        confirmation = nil
        actionMonth = nil
        actionCategoryID = nil
        actionBudgetID = nil
    }
}
