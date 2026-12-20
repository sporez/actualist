import SwiftUI

struct BudgetView: View {
    @Environment(AppState.self) private var appState
    @Environment(ReviewPromptCoordinator.self) private var reviewPrompt: ReviewPromptCoordinator?
    @Environment(\.actualistDensity) private var density
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var viewModel: BudgetViewModel
    @Environment(RootTransactionEditorPresenter.self) private var transactionPresenter
    @Environment(BudgetSwitcherModel.self) private var budgetSwitcher
    @State private var isHistoryPresented = false
    @State private var isSchedulesPresented = false
    @State private var isMonthPickerPresented = false
    @State private var isUncategorizedTransactionsPresented = false
    @State private var uncategorizedRouteMonth: String?
    @State private var categoryDetailsPresentation: CategoryMonthDetails?
    @State private var isOverspentCategoriesPresented = false
    @State private var assignmentPresentation = BudgetAssignmentScrollPresentation()
    @State private var pendingTemplateConfirmation: BudgetTemplateConfirmation?
    @State private var templateEditorTarget: BudgetTemplateEditorTarget?
    @State private var noteTarget: ActualNoteTarget?
    @State private var holdTarget: BudgetHoldTarget?
    @State private var categoryFlagWorkflow = BudgetCategoryFlagWorkflow()
    @State private var categoryLifecycleSheet: BudgetCategoryLifecycleSheet?
    @State private var categoryLifecycle = BudgetCategoryLifecycleController()
    let loadsOnAppear: Bool

    init(viewModel: BudgetViewModel, loadsOnAppear: Bool = true) {
        _viewModel = State(initialValue: viewModel)
        self.loadsOnAppear = loadsOnAppear
    }

    init(initialMonth: LoadedBudgetMonth? = nil, initialBudgetID: String? = nil) {
        _viewModel = State(
            initialValue: BudgetViewModel(
                initialMonth: initialMonth,
                initialBudgetID: initialBudgetID
            )
        )
        self.loadsOnAppear = true
    }

    var body: some View {
        NavigationStack {
            BudgetAssignmentViewport(
                presentation: assignmentPresentation,
                viewModel: viewModel,
                isPresented: viewModel.isAssignmentKeypadPresented,
                monthSwipeBlocked: monthSwipePresentationBlocked,
                beginEditing: { id in
                    guard let category = realCategory(id: id) else {
                        assignmentPresentation.cancelPendingPresentation()
                        return
                    }
                    viewModel.beginAssignmentEditing(for: category)
                }
            ) {
                VStack(spacing: BudgetLayout.sectionSpacing) {
                    if viewModel.budgetMonth != nil {
                        operationErrorBanner
                        compactContent(viewModel)
                    } else if viewModel.isLoading {
                        loadingState
                    } else {
                        emptyState
                    }
                }
            } keypad: {
                assignmentKeypad
            } floating: { isExpanded in
                floatingTransactionButton(isExpanded: isExpanded)
            }
                .navigationTitle(viewModel.navigationTitle)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            appState.routeCoordinator.presentSettings(path: [])
                        } label: {
                            Image(systemName: "gearshape")
                        }
                        .actualistToolbarGlassButton()
                        .accessibilityLabel("Settings")
                    }

                    ToolbarItem(placement: .principal) {
                        Button {
                            isMonthPickerPresented.toggle()
                        } label: {
                            VStack(spacing: 0) {
                                HStack(spacing: 7) {
                                    ConnectionStatusDot(status: appState.connectionStatus, isDemo: appState.isDemoMode)
                                    Text(viewModel.navigationTitle)
                                        .font(.headline.weight(.bold))
                                    if viewModel.budgetMonth?.hasUserNote == true {
                                        Image(systemName: "note.text")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(ActualistTheme.secondaryText)
                                            .accessibilityHidden(true)
                                    }
                                    Image(systemName: "chevron.down")
                                        .font(.subheadline.weight(.bold))
                                        .rotationEffect(.degrees(isMonthPickerPresented ? 180 : 0))
                                }
                                SampleValuesTitleCaption()
                            }
                            .foregroundStyle(ActualistTheme.primaryText)
                        }
                        .popover(isPresented: $isMonthPickerPresented, arrowEdge: .top) {
                            BudgetMonthPicker(
                                availableMonths: viewModel.availableMonths,
                                selectedMonth: viewModel.selectedMonth,
                                allowsUnlistedMonths: true
                            ) { month in
                                isMonthPickerPresented = false
                                Task { await viewModel.selectMonth(month, using: appState) }
                            }
                            .presentationCompactAdaptation(.popover)
                            .appSwitcherPrivacyProtected(using: appState)
                        }
                    }

                    ToolbarItem(placement: .topBarTrailing) {
                        Menu {
                            BudgetSwitcherMenu()

                            Menu {
                                if !appState.settings.randomizedDisplayValuesEnabled {
                                    Button {
                                        presentCategoryLifecycle(.createCategory(
                                            groups: categoryLifecycleGroups,
                                            isTrackingBudget: viewModel.isTrackingBudget
                                        ))
                                    } label: {
                                        Label("New Category…", systemImage: "plus")
                                    }
                                    .disabled(managedCategoryGroups.isEmpty)
                                    .accessibilityIdentifier("budget-new-category")

                                    Button {
                                        presentCategoryLifecycle(.createGroup)
                                    } label: {
                                        Label("New Group…", systemImage: "folder.badge.plus")
                                    }
                                    .accessibilityIdentifier("budget-new-group")

                                    Divider()
                                }

                                Toggle(
                                    "Show Hidden Categories",
                                    systemImage: "eye",
                                    isOn: showHiddenCategoriesBinding
                                )
                            } label: {
                                Label("Categories & Groups", systemImage: "folder")
                            }

                            Divider()

                            Button {
                                isHistoryPresented = true
                            } label: {
                                Label("History", systemImage: "clock.arrow.circlepath")
                            }

                            Button("Schedules", systemImage: "calendar.badge.clock") {
                                isSchedulesPresented = true
                            }
                            .accessibilityIdentifier("budget-schedules-open")

                            Divider()

                            Button {
                                presentMonthNote()
                            } label: {
                                Label("Notes", systemImage: "note.text")
                            }
                            .disabled(viewModel.selectedMonth == nil)

                            if viewModel.hasMonthTemplateActions {
                                Divider()

                                Menu {
                                    Button {
                                        pendingTemplateConfirmation = .monthFillEmpty
                                    } label: {
                                        Label("Apply Template", systemImage: "sparkles")
                                    }
                                    .disabled(viewModel.isApplyingMonthTemplate)

                                    Button {
                                        pendingTemplateConfirmation = .monthOverwrite
                                    } label: {
                                        Label("Apply Template Overwrite", systemImage: "sparkles.square.filled.on.square")
                                    }
                                    .disabled(viewModel.isApplyingMonthTemplate)
                                } label: {
                                    Label("Templates", systemImage: "doc.text")
                                }
                            }

                            if showsHoldMenuFallback {
                                Divider()

                                Button {
                                    presentHold()
                                } label: {
                                    Label("Hold / Release…", systemImage: "lock")
                                }
                                .accessibilityIdentifier("budget-hold-open")
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                        }
                        .font(.body.weight(.semibold))
                        .controlSize(.small)
                        .accessibilityLabel("Budget Actions")
                    }
                }
                .task {
                    if loadsOnAppear { await viewModel.load(using: appState) }
                }
                .refreshable { await viewModel.refresh(using: appState) }
                .onChange(of: viewModel.assignmentWorkflow.completionRevision) {
                    reviewPrompt?.recordSuccessfulAction()
                    Task { await viewModel.refreshSelectedMonth(using: appState) }
                }
                .onChange(of: appState.dataRevision(of: BudgetViewModel.followedCaches)) {
                    Task { await viewModel.refreshSelectedMonth(using: appState) }
                }
                .onChange(of: appState.selectedTab) { _, tab in
                    // Other tabs can invalidate this month while Budget is hidden.
                    if tab == .budget {
                        Task { await viewModel.refreshSelectedMonth(using: appState) }
                    }
                }
                .onChange(of: appState.settings.includeCarryoverCategoriesInOverspentAlerts) { _, isEnabled in
                    viewModel.includeCarryoverCategoriesInOverspentAlerts = isEnabled
                }
                .onAppear { applyShortcutRoute() }
                .onChange(of: appState.routeCoordinator.pendingRoute) {
                    applyShortcutRoute()
                }
                .onChange(of: viewModel.isLoading) {
                    if !viewModel.isLoading {
                        applyShortcutRoute()
                    }
                }
                .onChange(of: viewModel.selectedMonth) {
                    categoryFlagWorkflow.cancel()
                    dismissCategoryLifecycle()
                    noteTarget = nil
                    holdTarget = nil
                    applyShortcutRoute()
                }
                .onChange(of: appState.settings.selectedBudgetID) {
                    dismissCategoryLifecycle()
                    noteTarget = nil
                    holdTarget = nil
                }
                .onChange(of: viewModel.modeIdentity) {
                    holdTarget = nil
                }
                .sensoryFeedback(.success, trigger: categoryLifecycle.successFeedback)
                .sheet(isPresented: $isHistoryPresented) {
                    HistoryView()
                        .appSwitcherPrivacyProtected(using: appState)
                }
                .sheet(isPresented: $isSchedulesPresented) {
                    SchedulesSheet()
                        .appSwitcherPrivacyProtected(using: appState)
                }
                .sheet(isPresented: $isUncategorizedTransactionsPresented) {
                    UncategorizedTransactionsView(
                        sessionGeneration: appState.localFirstStore.budgetSessionGeneration,
                        month: uncategorizedRouteMonth ?? viewModel.selectedMonth ?? viewModel.preferredMonth,
                        cachedSnapshot: cachedUncategorizedTransactions,
                        onChanged: {
                            Task { await viewModel.refreshSelectedMonth(using: appState) }
                        },
                        onResolvedAll: {
                            isUncategorizedTransactionsPresented = false
                        }
                    )
                    .appSwitcherPrivacyProtected(using: appState)
                }
                .sheet(item: $categoryDetailsPresentation, onDismiss: {
                    Task { await viewModel.refreshSelectedMonth(using: appState) }
                }) { details in
                    CategoryMonthDetailsView(details: details)
                        .appSwitcherPrivacyProtected(using: appState)
                }
                .sheet(item: $templateEditorTarget, onDismiss: {
                    Task { await viewModel.refreshSelectedMonth(using: appState) }
                }) { target in
                    BudgetTemplateEditorView(target: target) {
                        Task { await viewModel.refreshSelectedMonth(using: appState) }
                    }
                    .appSwitcherPrivacyProtected(using: appState)
                }
                .sheet(item: $noteTarget) { target in
                    if let budgetID = appState.settings.selectedBudgetID {
                        EntityNotesView(
                            target: target,
                            budgetID: budgetID,
                            isPrivacyModeEnabled: appState.settings.randomizedDisplayValuesEnabled,
                            repository: appState.localFirstStore.entityNotes,
                            onSaved: {
                                Task { await viewModel.refreshSelectedMonth(using: appState) }
                            }
                        )
                        .appSwitcherPrivacyProtected(using: appState)
                    }
                }
                .sheet(item: $holdTarget) { target in
                    BudgetHoldSheet(target: target)
                        .appSwitcherPrivacyProtected(using: appState)
                }
                .sheet(isPresented: $isOverspentCategoriesPresented) {
                    BudgetOverspentCategoriesView(
                        viewModel: viewModel,
                        isPrivacyModeEnabled: appState.settings.randomizedDisplayValuesEnabled
                    )
                    .appSwitcherPrivacyProtected(using: appState)
                }
                .sheet(item: .presentedItem(
                    { categoryLifecycleSheet },
                    onDismiss: { dismissCategoryLifecycle() }
                )) { sheet in
                    categoryLifecycleContent(sheet)
                        .appSwitcherPrivacyProtected(using: appState)
                }
                .sheet(isPresented: moveMoneyPresentationBinding) {
                    BudgetMoveMoneyView(
                        viewModel: viewModel,
                        onSaved: {}
                    )
                        .appSwitcherPrivacyProtected(using: appState)
                }
                .modifier(
                    BudgetTemplateConfirmationModifier(
                        confirmation: $pendingTemplateConfirmation,
                        categoryID: viewModel.activeAssignmentCategoryID,
                        month: viewModel.selectedMonth,
                        modeIdentity: viewModel.modeIdentity,
                        apply: applyTemplate
                    )
                )

        }
    }

    private var monthSwipePresentationBlocked: Bool {
        isHistoryPresented || isSchedulesPresented || isMonthPickerPresented || isUncategorizedTransactionsPresented
            || categoryDetailsPresentation != nil || isOverspentCategoriesPresented
            || pendingTemplateConfirmation != nil || templateEditorTarget != nil || noteTarget != nil
            || holdTarget != nil || categoryLifecycleSheet != nil
            || transactionPresenter.presentation != nil || appState.routeCoordinator.isSettingsPresented
            || categoryFlagWorkflow.isSubmitting || categoryLifecycle.isSubmitting || budgetSwitcher.isActive
    }

    private func applyTemplate(
        _ confirmation: BudgetTemplateConfirmation,
        reviewRevision: BudgetTemplateReviewRevision,
        excluded: Set<String>
    ) {
        Task {
            guard let budgetID = appState.settings.selectedBudgetID else { return }
            let applied = await BudgetTemplateWorkflow.applyReviewed(
                confirmation,
                revision: reviewRevision,
                excluding: excluded,
                model: viewModel,
                budgetID: budgetID,
                opening: categoryActionBudget.opening,
                repository: appState.budgetRepository
            )
            if applied {
                ActualistHaptics.success()
                reviewPrompt?.recordSuccessfulAction()
            }
        }
    }

    private var categoryActionBudget: BudgetActionBudgetScope {
        BudgetActionBudgetScope(
            visible: { [viewModel] in viewModel.loadedBudgetID },
            selected: { [appState] in appState.settings.selectedBudgetID },
            opening: BudgetActionOpening { [store = appState.localFirstStore] in store.budgetSessionGeneration }
        )
    }

    private func toggleCategoryHidden(
        _ category: BudgetMonthCategory,
        in group: BudgetMonthCategoryGroup
    ) {
        Task {
            await categoryFlagWorkflow.commitCategoryHidden(
                !BudgetCategoryVisibility.isHidden(category.hidden),
                categoryID: category.id,
                groupHidden: BudgetCategoryVisibility.isHidden(group.hidden),
                month: viewModel.selectedMonth,
                budget: categoryActionBudget,
                repository: appState.budgetRepository,
                refresh: { await viewModel.refreshSelectedMonth(using: appState) }
            )
        }
    }

    private func toggleCategoryCarryover(_ category: BudgetMonthCategory) {
        Task {
            await categoryFlagWorkflow.commitCategoryCarryover(
                !category.carryover,
                category: category,
                expectedMode: viewModel.modeIdentity,
                month: viewModel.selectedMonth,
                budget: categoryActionBudget,
                repository: appState.budgetRepository,
                refresh: { await viewModel.refreshSelectedMonth(using: appState) }
            )
        }
    }

    private func toggleGroupHidden(_ group: BudgetMonthCategoryGroup) {
        Task {
            await categoryFlagWorkflow.commitGroupHidden(
                !BudgetCategoryVisibility.isHidden(group.hidden),
                group: group,
                month: viewModel.selectedMonth,
                budget: categoryActionBudget,
                repository: appState.budgetRepository,
                refresh: { await viewModel.refreshSelectedMonth(using: appState) }
            )
        }
    }

    private var moveMoneyPresentationBinding: Binding<Bool> {
        .presented(
            when: { viewModel.moveMoneyWorkflow.isPresented(from: .budget) },
            onDismiss: { viewModel.cancelMoveMoney(from: .budget) }
        )
    }

    @ViewBuilder
    private var operationErrorBanner: some View {
        if let message = viewModel.errorMessage ?? categoryFlagWorkflow.errorMessage ?? categoryLifecycle.errorMessage {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.body.weight(.bold))

                Text(message)
                    .font(ActualistTypography.body(for: density))
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 0)
            }
            .foregroundStyle(ActualistTheme.danger)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(ActualistTheme.danger.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    private var showHiddenCategoriesBinding: Binding<Bool> {
        Binding(
            get: { appState.settings.showHiddenCategories },
            set: { appState.updateShowHiddenCategories($0) }
        )
    }

    private func applyShortcutRoute() {
        if case .settings = appState.routeCoordinator.pendingRoute {
            appState.routeCoordinator.presentSettings()
            _ = appState.routeCoordinator.consume()
            return
        }
        if case .history = appState.routeCoordinator.pendingRoute {
            isHistoryPresented = true
            _ = appState.routeCoordinator.consume()
            return
        }
        if let month = AppRouteApplication.uncategorizedMonth(from: appState.routeCoordinator.pendingRoute) {
            uncategorizedRouteMonth = month.isEmpty ? nil : month
            isUncategorizedTransactionsPresented = true
            _ = appState.routeCoordinator.consume()
            return
        }
        let categories = viewModel.budgetMonth?.categoryGroups.flatMap(\.categories) ?? []
        guard let applied = AppRouteApplication.category(
            from: appState.routeCoordinator.pendingRoute,
            in: categories
        ) else {
            return
        }
        _ = appState.routeCoordinator.consume()
        if viewModel.selectedMonth != applied.month {
            Task { await viewModel.selectMonth(applied.month, using: appState) }
        }
        categoryDetailsPresentation = CategoryMonthDetails(
            category: applied.category,
            month: applied.month,
            modeIdentity: viewModel.modeIdentity
        )
    }

    private func realCategory(id: String) -> BudgetMonthCategory? {
        viewModel.budgetMonth?.categoryGroups
            .flatMap(\.categories)
            .first { $0.id == id }
    }

    private func open(_ alert: BudgetAlert) {
        guard alert.isActionable || alert.kind == .toBudget else {
            return
        }

        switch alert.kind {
        case .uncategorizedTransactions:
            isUncategorizedTransactionsPresented = true
        case .overspending:
            isOverspentCategoriesPresented = true
        case .toBudget:
            presentHold()
        }
    }

    private var showsHoldMenuFallback: Bool {
        !appState.settings.randomizedDisplayValuesEnabled
            && !viewModel.isTrackingBudget
            && !viewModel.isSubmittingAssignment
            && viewModel.budgetMonth?.toBudget == 0
            && !appState.settings.showTotalAssigned
            && viewModel.loadedBudgetID == appState.settings.selectedBudgetID
            && viewModel.selectedMonth != nil
    }

    private func presentHold() {
        guard !appState.settings.randomizedDisplayValuesEnabled,
              !viewModel.isTrackingBudget,
              !viewModel.isSubmittingAssignment,
              let budgetID = viewModel.loadedBudgetID,
              budgetID == appState.settings.selectedBudgetID,
              let month = viewModel.selectedMonth else {
            return
        }
        dismissAssignmentKeypad {
            viewModel.cancelAssignmentEditing()
        }
        holdTarget = BudgetHoldTarget(
            budgetID: budgetID,
            month: month,
            modeIdentity: viewModel.modeIdentity
        )
    }

    private var cachedUncategorizedTransactions: LoadedUncategorizedTransactions? {
        guard let budgetID = appState.settings.selectedBudgetID else {
            return nil
        }
        let repository = appState.transactionRepository
        return repository.cachedUncategorizedTransactions(
            budgetID: budgetID,
            month: uncategorizedRouteMonth ?? viewModel.selectedMonth ?? viewModel.preferredMonth
        )
    }

    private func compactContent(_ model: BudgetViewModel) -> some View {
        BudgetCompactMonthContent(viewModel: model, canChangeVisibility: !categoryFlagWorkflow.isSubmitting) { action in
            switch action {
            case .edit(let id, let frame):
                guard !viewModel.isSubmittingAssignment, realCategory(id: id) != nil else { return }
                assignmentPresentation.select(categoryID: id, rowFrame: frame)
            case .toggle(let group):
                withAnimation(.smooth(duration: 0.2)) { viewModel.toggle(group) }
            case .alert(let alert): open(alert)
            case .categoryNote(let category):
                noteTarget = ActualNoteTarget.category(id: category.id, title: category.name.actualistCategoryNameParts.name)
            case .groupNote(let group):
                noteTarget = ActualNoteTarget.categoryGroup(id: group.id, title: group.name)
            case .templates(let category): presentTemplates(for: category)
            case .categoryVisibility(let category, let group): toggleCategoryHidden(category, in: group)
            case .groupVisibility(let group): toggleGroupHidden(group)
            case .categoryCarryover(let category): toggleCategoryCarryover(category)
            case .renameCategory(let category):
                presentCategoryLifecycle(.renameCategory(category, isTrackingBudget: viewModel.isTrackingBudget))
            case .renameGroup(let group):
                presentCategoryLifecycle(.renameGroup(group, isTrackingBudget: viewModel.isTrackingBudget))
            case .reorder:
                presentCategoryLifecycle(.reorder(
                    groups: categoryLifecycleGroups,
                    isTrackingBudget: viewModel.isTrackingBudget
                ))
            case .deleteCategory(let category):
                requestDeleteCategory(category)
            case .deleteGroup(let group):
                requestDeleteGroup(group)
            }
        }
    }

    private var categoryLifecycleGroups: [BudgetMonthCategoryGroup] {
        viewModel.budgetMonth?.categoryGroups ?? []
    }

    private var managedCategoryGroups: [BudgetMonthCategoryGroup] {
        BudgetCategoryLifecycleController.manageableGroups(
            categoryLifecycleGroups,
            isTrackingBudget: viewModel.isTrackingBudget
        )
    }

    private func presentCategoryLifecycle(_ sheet: BudgetCategoryLifecycleSheet) {
        guard !appState.settings.randomizedDisplayValuesEnabled else { return }
        categoryLifecycle.prepare(sheet)
        categoryLifecycleSheet = sheet
    }

    private func dismissCategoryLifecycle() {
        categoryLifecycle.cancel()
        categoryLifecycleSheet = nil
    }

    private func requestDeleteCategory(_ category: BudgetMonthCategory) {
        Task {
            await categoryLifecycle.startDeleteCategory(
                category,
                groups: categoryLifecycleGroups,
                isTrackingBudget: viewModel.isTrackingBudget,
                month: viewModel.selectedMonth,
                budget: categoryActionBudget,
                repository: appState.localFirstStore.categoryLifecycle,
                onReview: { categoryLifecycleSheet = $0 },
                onDeleted: { await viewModel.refreshSelectedMonth(using: appState) }
            )
        }
    }

    private func requestDeleteGroup(_ group: BudgetMonthCategoryGroup) {
        Task {
            await categoryLifecycle.startDeleteGroup(
                group,
                groups: categoryLifecycleGroups,
                isTrackingBudget: viewModel.isTrackingBudget,
                month: viewModel.selectedMonth,
                budget: categoryActionBudget,
                repository: appState.localFirstStore.categoryLifecycle,
                onReview: { categoryLifecycleSheet = $0 },
                onDeleted: { await viewModel.refreshSelectedMonth(using: appState) }
            )
        }
    }

    @ViewBuilder
    private func categoryLifecycleContent(_ sheet: BudgetCategoryLifecycleSheet) -> some View {
        BudgetCategoryLifecycleContent(
            controller: categoryLifecycle,
            sheet: sheet,
            selectedMonth: viewModel.selectedMonth,
            budgetID: appState.settings.selectedBudgetID,
            repository: appState.localFirstStore.categoryLifecycle,
            onSaved: { await viewModel.refreshSelectedMonth(using: appState) }
        )
    }

    private func presentMonthNote() {
        guard let month = viewModel.selectedMonth else {
            return
        }
        noteTarget = ActualNoteTarget.budgetMonth(
            month: month,
            title: viewModel.navigationTitle
        )
    }

    private func presentTemplates(for category: BudgetMonthCategory) {
        guard canManageTemplates(category), let month = viewModel.selectedMonth else {
            return
        }
        templateEditorTarget = BudgetTemplateEditorTarget(
            categoryID: category.id,
            categoryName: category.name.actualistCategoryNameParts.name,
            month: month
        )
    }

    private func canManageTemplates(_ category: BudgetMonthCategory) -> Bool {
        if category.isIncome {
            return viewModel.isTrackingBudget
        }
        return true
    }

    private var assignmentKeypad: some View {
        BudgetAssignmentKeypad(
            canSubmit: viewModel.canSubmitAssignment,
            showsApplyTemplate: viewModel.activeCategoryHasTemplate,
            showsMoveMoney: !viewModel.isTrackingBudget,
            canApplyTemplate: viewModel.canApplyCategoryTemplate,
            isSubmitting: viewModel.isSubmittingAssignment,
            errorMessage: viewModel.activeAssignmentErrorMessage,
            appendDigit: { viewModel.appendAssignmentDigit($0) },
            setMode: { viewModel.setAssignmentInputMode($0) },
            applyTemplate: {
                pendingTemplateConfirmation = .category
            },
            moveMoney: {
                withAnimation(BudgetLayout.assignmentKeypadAnimation) {
                    viewModel.beginMoveMoney()
                }
            },
            details: {
                guard let details = viewModel.activeCategoryMonthDetails else {
                    return
                }
                categoryDetailsPresentation = details
                dismissAssignmentKeypad {
                    viewModel.cancelAssignmentEditing()
                }
            },
            deleteDigit: { viewModel.deleteAssignmentDigit() },
            clearOrCancel: {
                dismissAssignmentKeypad {
                    viewModel.clearOrCancelAssignmentInput()
                }
            },
            cancel: {
                dismissAssignmentKeypad {
                    viewModel.cancelAssignmentEditing()
                }
            },
            submit: {
                Task { await viewModel.submitAssignment(using: appState) }
            }
        )
    }

    private func floatingTransactionButton(isExpanded: Bool) -> some View {
        HStack {
            Spacer(minLength: 0)
            BudgetAddTransactionButton(isExpanded: isExpanded) {
                transactionPresenter.present(using: appState)
            }
        }
        .padding(.horizontal, BudgetLayout.screenHorizontalPadding)
        .padding(.bottom, BudgetLayout.addTransactionFloatingPadding)
        .frame(maxWidth: .infinity)
        .background {
            if dynamicTypeSize.isAccessibilitySize {
                ActualistTheme.background
            }
        }
    }

    private func dismissAssignmentKeypad(_ dismiss: () -> Void) {
        withAnimation(BudgetLayout.assignmentKeypadAnimation) {
            dismiss()
            if !viewModel.isAssignmentKeypadPresented { assignmentPresentation.close() }
        }
    }

    private var loadingState: some View {
        GlassPanel {
            HStack {
                ProgressView()
                Text("Loading budget")
                    .foregroundStyle(ActualistTheme.secondaryText)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private var emptyState: some View {
        GlassPanel {
            VStack(spacing: 12) {
                Image(systemName: "list.bullet.rectangle.portrait")
                    .font(.title)
                    .foregroundStyle(ActualistTheme.accent)
                Text(viewModel.errorMessage ?? "No budget data for this month yet.")
                    .font(ActualistTypography.rowTitle(for: density))
                    .foregroundStyle(ActualistTheme.primaryText)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
        }
    }
}
