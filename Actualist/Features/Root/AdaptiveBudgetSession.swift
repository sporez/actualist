import Observation

/// Owns one window's models and serializes presentation handoffs so a late
/// compact load cannot replace a newer budget or month selection.
@MainActor
@Observable
final class AdaptiveBudgetSession {
    struct Context: Equatable {
        let mode: AdaptiveRootPresentationMode
        let budgetID: String?
        let generation: Int
    }

    private struct Transition {
        let context: Context
        let keptMonth: String?
    }

    private(set) var compactModel: BudgetViewModel
    let viewport: BudgetViewportModel
    private(set) var presentedContext: Context?
    private var requestedTransition: Transition?
    private var lastPresentedContext: Context?
    private var transitionTask: Task<Void, Never>?
    private let expansionStore: (any BudgetGroupExpansionStore)?

    init(repository: any BudgetRepositoryProtocol, expansionStore: (any BudgetGroupExpansionStore)? = nil) {
        let assignment = BudgetAssignmentWorkflow()
        self.expansionStore = expansionStore
        compactModel = BudgetViewModel(assignmentWorkflow: assignment, expansionStore: expansionStore)
        viewport = BudgetViewportModel(repository: repository, assignmentWorkflow: assignment, expansionStore: expansionStore)
    }

    @discardableResult
    func update(mode: AdaptiveRootPresentationMode, budgetID: String?, appState: AppState) -> Task<Void, Never> {
        let context = Context(mode: mode, budgetID: budgetID, generation: appState.localFirstStore.budgetSessionGeneration)
        if requestedTransition?.context == context, isPrepared(for: context), let transitionTask { return transitionTask }
        // A cancelled switch can reopen the original ID with a new generation.
        let openingChanged = presentedContext?.budgetID != budgetID || presentedContext?.generation != context.generation
        // Capture the outgoing month before a switch changes either model.
        // A resize during the switch inherits that month from the pending request.
        let keptMonth = if let presentedContext {
            presentedContext.budgetID != nil && openingChanged ? viewedMonth : nil
        } else {
            requestedTransition?.keptMonth
        }
        requestedTransition = Transition(context: context, keptMonth: keptMonth)
        // Keep the current host until a same-budget resize is ready to present.
        // A budget switch must immediately stop presenting the previous budget.
        if openingChanged {
            presentedContext = nil
        }
        let previous = transitionTask
        previous?.cancel()
        let task = Task { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled, self.requestedTransition?.context == context else { return }
            await LaunchSignpost.measure(LaunchStage.sessionPrepare) {
                await self.prepare(context, keeping: keptMonth, appState: appState)
            }
            guard !Task.isCancelled, self.requestedTransition?.context == context else { return }
            self.viewport.assignmentHost = context.mode
            self.presentedContext = context
            self.lastPresentedContext = context
        }
        transitionTask = task
        return task
    }

    /// Identical requests share a preparation once its models have snapshots.
    /// Until then, another request can retry if launch raced the database open.
    private func isPrepared(for context: Context) -> Bool {
        guard let budgetID = context.budgetID else { return true }
        guard compactModel.loadedBudgetID == budgetID, compactModel.budgetMonth != nil else { return false }
        return context.mode == .compact || (viewport.budgetID == budgetID && !viewport.visibleSnapshots.isEmpty)
    }

    private func prepare(_ context: Context, keeping keptMonth: String?, appState: AppState) async {
        guard let budgetID = context.budgetID else { return }
        var restoredMonth: LoadedBudgetMonth?
        let newOpening = lastPresentedContext?.generation != context.generation
        if newOpening { viewport.resetForOpening() }
        if newOpening || compactModel.loadedBudgetID != budgetID {
            viewport.assignmentWorkflow.invalidate()
            // Consume the month the cached-budget restore already read instead of
            // recalculating it for the first frame. Only the selected budget's own
            // snapshot may seed a first frame, so a cached month keyed to any other
            // budget is ignored.
            if appState.settings.selectedBudgetID == budgetID {
                restoredMonth = appState.localFirstStore.cachedBudgetMonth(budgetID: budgetID)
                    .flatMap { keptMonth == nil || $0.selectedMonth == keptMonth ? $0 : nil }
            }
            compactModel = BudgetViewModel(
                initialMonth: restoredMonth,
                initialBudgetID: restoredMonth == nil ? nil : budgetID,
                assignmentWorkflow: viewport.assignmentWorkflow,
                expansionStore: expansionStore
            )
            compactModel.includeCarryoverCategoriesInOverspentAlerts =
                appState.settings.includeCarryoverCategoriesInOverspentAlerts
            if restoredMonth == nil {
                await loadCompactModel(budgetID: budgetID, keeping: keptMonth)
            }
        }
        compactModel.includeCarryoverCategoriesInOverspentAlerts =
            appState.settings.includeCarryoverCategoriesInOverspentAlerts
        viewport.setShowHidden(appState.settings.showHiddenCategories)
        guard !Task.isCancelled else { return }
        switch context.mode {
        case .compact:
            if lastPresentedContext?.budgetID == budgetID, viewport.budgetID == budgetID {
                await viewport.prepareCompactState(compactModel)
            }
        case .sidebar:
            if lastPresentedContext?.budgetID != budgetID || viewport.budgetID != budgetID
                || lastPresentedContext?.mode == .compact || viewport.visibleSnapshots.isEmpty {
                await viewport.adoptCompactState(compactModel, budgetID: budgetID, seed: restoredMonth)
            }
        }
    }

    /// The month on screen: the wide layout's first month, or the compact one's.
    private var viewedMonth: String? {
        lastPresentedContext?.mode == .sidebar ? viewport.anchorMonth : compactModel.selectedMonth
    }

    /// `currentBudgetMonth` answers a month the budget lacks with its last
    /// month. A kept month it lacks falls back to the current month instead.
    private func loadCompactModel(budgetID: String, keeping keptMonth: String?) async {
        await compactModel.load(budgetID: budgetID, repository: viewport.repository, preferredMonth: keptMonth)
        let currentMonth = compactModel.preferredMonth
        guard let keptMonth, keptMonth != currentMonth, compactModel.loadedBudgetID == budgetID,
              compactModel.selectedMonth != keptMonth, !Task.isCancelled else { return }
        await compactModel.load(budgetID: budgetID, repository: viewport.repository, preferredMonth: currentMonth)
    }
}
