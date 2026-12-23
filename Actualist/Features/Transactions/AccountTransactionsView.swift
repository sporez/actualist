import SwiftUI

struct AccountTransactionsView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var localVisit = NotificationTransactionVisit()
    @State private var hostID = UUID()
    private let spendingVisit: SpendingVisit?
    private var notificationVisit: NotificationTransactionVisit { spendingVisit?.review ?? localVisit }
    @Environment(AccountSearchHandoff.self) private var accountSearch
    @Environment(AppState.self) private var appState
    @Environment(RootTransactionEditorPresenter.self) private var transactionPresenter
    @Environment(\.actualistDensity) private var density
    @Environment(\.budgetCurrency) private var budgetCurrency
    @Environment(\.dismiss) private var dismiss
    let scope: TransactionFeedScope
    let onChanged: @MainActor () -> Void
    let categoryCarryoverIsEnabled: Bool?
    let categoryNotePresentation: ActualNotePresentation?
    let categoryCarryoverIsUpdating: Bool
    let canEditCategoryCarryover: Bool
    let categoryCarryoverErrorMessage: String?
    let onCategoryCarryoverChanged: @MainActor (Bool) -> Void
    let templateDoor: BudgetTemplateDoorRow?
    let onOpenTemplates: () -> Void
    let presentation: AccountTransactionsPresentation

    @FocusState private var isSearchFieldFocused: Bool
    @State private var viewModel: AccountTransactionsViewModel
    @State private var reconciliationCoordinator = AccountReconciliationCoordinator()
    @State private var lifecycleCoordinator = AccountLifecycleCoordinator()
    @State private var transactionFilterPresentation = TransactionFilterPresentation()
    @State private var transactionBatchPresentation = TransactionBatchPresentation()
    @State private var scheduleConversionCoordinator = TransactionScheduleConversionCoordinator()
    @State private var clearedSwipe = TransactionClearedSwipeCoordinator()
    @State private var isCSVExportPresented = false
    @State private var isCSVImportPresented = false

    init(account: ActualAccount) {
        self.spendingVisit = nil
        self.scope = .account(account)
        self.onChanged = {}
        self.categoryCarryoverIsEnabled = nil
        self.categoryNotePresentation = nil
        self.categoryCarryoverIsUpdating = false
        self.canEditCategoryCarryover = false
        self.categoryCarryoverErrorMessage = nil
        self.onCategoryCarryoverChanged = { _ in }
        self.templateDoor = nil
        self.onOpenTemplates = {}
        self.presentation = .navigation
        _viewModel = State(initialValue: AccountTransactionsViewModel(scope: .account(account)))
    }

    init(
        scope: TransactionFeedScope,
        spendingVisit: SpendingVisit? = nil,
        categoryModel: CategoryMonthDetailsViewModel? = nil,
        onChanged: @escaping @MainActor () -> Void = {},
        categoryCarryoverIsEnabled: Bool? = nil,
        categoryNotePresentation: ActualNotePresentation? = nil,
        categoryCarryoverIsUpdating: Bool = false,
        canEditCategoryCarryover: Bool = false,
        categoryCarryoverErrorMessage: String? = nil,
        onCategoryCarryoverChanged: @escaping @MainActor (Bool) -> Void = { _ in },
        templateDoor: BudgetTemplateDoorRow? = nil,
        onOpenTemplates: @escaping () -> Void = {},
        presentation: AccountTransactionsPresentation = .navigation
    ) {
        self.spendingVisit = spendingVisit
        self.scope = scope
        self.onChanged = onChanged
        self.categoryCarryoverIsEnabled = categoryCarryoverIsEnabled
        self.categoryNotePresentation = categoryNotePresentation
        self.categoryCarryoverIsUpdating = categoryCarryoverIsUpdating
        self.canEditCategoryCarryover = canEditCategoryCarryover
        self.categoryCarryoverErrorMessage = categoryCarryoverErrorMessage
        self.onCategoryCarryoverChanged = onCategoryCarryoverChanged
        self.templateDoor = templateDoor
        self.onOpenTemplates = onOpenTemplates
        self.presentation = presentation
        _viewModel = State(initialValue: spendingVisit?.model ?? AccountTransactionsViewModel(scope: scope, categoryModel: categoryModel))
    }

    private var budgetID: String? {
        appState.settings.selectedBudgetID
    }

    /// Schedule-authoring capability from the store's cached schedules read.
    /// Unknown (schedules not loaded yet) keeps the entry available; the write
    /// path's tester-voiced failure remains the backstop.
    private var supportsScheduleAuthoring: Bool {
        guard let budgetID else { return true }
        return appState.localFirstStore.schedules.cachedSchedules(budgetID: budgetID)?.supportsAuthoring ?? true
    }

    private var transactionRepository: any TransactionRepositoryProtocol {
        appState.transactionRepository
    }

    private var transactionBatchFeedContext: TransactionSelectionContext? {
        viewModel.transactionBatchFeedContext(
            budgetID: budgetID,
            sessionGeneration: appState.localFirstStore.budgetSessionGeneration,
            repository: transactionRepository
        )
    }

    private var activeSavedFilterTitle: String? {
        guard let budgetID, let filterID = viewModel.activeSavedFilterID,
              let filter = appState.localFirstStore.savedFilters
                  .cachedSavedTransactionFilter(id: filterID, budgetID: budgetID) else { return nil }
        return SavedTransactionFilterPresentation.activeTitle(of: filter, query: viewModel.activeFeedQuery)
    }

    private var presentTransactionFilters: () -> Void {
        {
            transactionFilterPresentation.present(
                viewModel: viewModel,
                budgetID: budgetID,
                currency: budgetCurrency,
                repository: transactionRepository
            )
        }
    }

    private var presentSavedTransactionFilters: () -> Void {
        {
            transactionFilterPresentation.savedFilters.present(viewModel: viewModel, appState: appState)
        }
    }

    private var reconciliationRepository: any AccountReconciliationRepositoryProtocol {
        appState.reconciliationRepository
    }

    private var reconciliationIdentity: AccountReconciliationIdentity? {
        guard let budgetID, let account = scope.account else { return nil }
        return AccountReconciliationIdentity(
            budgetID: budgetID, accountID: account.id,
            sessionGeneration: appState.localFirstStore.budgetSessionGeneration
        )
    }

    private var pendingNewTransactionIDs: Set<String> {
        guard let budgetID else {
            return []
        }
        switch scope {
        case .account(let account):
            return appState.pendingNewTransactionIDs(budgetID: budgetID, accountID: account.id)
        case .spending, .category:
            return appState.pendingNewTransactionIDs(budgetID: budgetID)
        }
    }

    private var notificationPresentation: NotificationTransactionVisit.Presentation {
        .init(
            receipt: appState.routeCoordinator.notificationReceipt,
            isVisible: scenePhase == .active && appState.selectedTab == .spending
                && appState.routeCoordinator.settingsAreHidden && transactionPresenter.presentation == nil
                && !transactionFilterPresentation.isPresented && !transactionFilterPresentation.savedFilters.isPresented
                && !transactionBatchPresentation.isSheetPresented && !scheduleConversionCoordinator.isPresented
                && viewModel.deletePresentation == nil && clearedSwipe.unlockRequest == nil
        )
    }

    var body: some View {
        ScrollViewReader { proxy in
            feed
                .onAppear {
                    if let anchor = spendingVisit?.mount(hostID, state: appState), viewModel.activeFeedQuery == .all {
                        proxy.scrollTo(anchor, anchor: .center)
                    }
                }
                .onChange(of: notificationVisit.reveal) { _, reveal in
                    if let reveal, reveal.opening == appState.routeCoordinator.notificationReceipt.opening {
                        proxy.scrollTo(reveal.rowID, anchor: .center)
                    }
                }
        }
    }

    private var feed: some View {
        let presentationState = notificationPresentation
        let pendingIDs = pendingNewTransactionIDs
        let reviewIntent = viewModel.pendingNewTransactionReviewIntent(
            sessionGeneration: appState.localFirstStore.budgetSessionGeneration,
            budgetID: budgetID, pendingTransactionIDs: pendingIDs
        )
        let displayState = viewModel.displayState(
            budgetID: budgetID,
            repository: transactionRepository,
            pendingNewTransactionIDs: notificationVisit.highlights(pending: pendingIDs, state: appState),
            privacyModeEnabled: appState.settings.randomizedDisplayValuesEnabled,
            currency: budgetCurrency,
            supportsScheduleAuthoring: supportsScheduleAuthoring
        )

        return List {
            if viewModel.isSearchFieldVisible || viewModel.isSearchActive {
                Section {
                    AccountTransactionsSearchBar(
                        text: searchTextBinding,
                        isFocused: $isSearchFieldFocused,
                        isSearchActive: viewModel.isSearchActive,
                        onClear: { viewModel.clearSearch(budgetID: budgetID, repository: transactionRepository) },
                        onClose: hideSearch
                    )
                    .plainListRow()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            if scope.showsSummaryHeader {
                Section {
                    header(displayState)
                        .plainListRow()
                }
            }

            if scope.categoryDetails == nil {
                TransactionActiveFilterSections(
                    status: viewModel.statusFilter,
                    structuredConditionCount: viewModel.activeFeedQuery.conditions.count,
                    savedFilterTitle: activeSavedFilterTitle,
                    onSelectStatus: { filter in
                        Task {
                            await viewModel.selectFilter(filter, budgetID: budgetID, repository: transactionRepository)
                        }
                    },
                    onEditStructured: presentTransactionFilters,
                    onClearStructured: {
                        Task {
                            await viewModel.applyStructuredConditions(
                                [], join: .and, savedFilterID: nil, budgetID: budgetID, repository: transactionRepository
                            )
                        }
                    }
                )
            }

            if let presentation = reconciliationCoordinator.panelPresentation(
                privacyModeEnabled: appState.settings.randomizedDisplayValuesEnabled
            ) {
                Section {
                    reconciliationPanel(presentation)
                        .plainListRow()
                }
            }

            AccountTransactionFeedRows(
                groups: AccountTransactionFeedGroups(displayState.groups),
                scope: scope,
                isSelectionMode: transactionBatchPresentation.isSelectionMode,
                selectedIdentities: transactionBatchPresentation.selection.selectedIdentities,
                selectionFailureMessage: transactionBatchPresentation.selectionFailureMessage,
                isPrivacyModeEnabled: appState.settings.randomizedDisplayValuesEnabled,
                highlightsIncomeAmounts: appState.settings.greenIncomeTransactionAmountsEnabled,
                deletingTransactionID: viewModel.deletingTransactionID,
                deletePresentation: deletePresentationBinding,
                clearedSwipe: clearedSwipe,
                onVisibilityChange: { id, visible in
                    spendingVisit?.visibilityChanged(
                        id, visible: visible, in: hostID, state: appState, presented: presentationState.isVisible
                    )
                },
                onCenter: { spendingVisit?.centered($0, in: hostID) },
                onOpenTransaction: { transaction in
                    viewModel.showEditor(for: transaction, using: appState, presenter: transactionPresenter)
                },
                onToggleSelection: { transactionBatchPresentation.toggle($0) },
                onConvertToSchedule: { entryPoint in
                    guard let budgetID else { return }
                    scheduleConversionCoordinator.beginReview(
                        budgetID: budgetID,
                        expectedGeneration: appState.localFirstStore.budgetSessionGeneration,
                        entryPoint: entryPoint,
                        currency: budgetCurrency,
                        isPrivacyModeEnabled: appState.settings.randomizedDisplayValuesEnabled,
                        repository: appState.localFirstStore.schedules
                    )
                },
                onRequestDelete: { transaction in
                    let context = rowContext
                    Task {
                        guard let context, context == rowContext else { return }
                        await viewModel.requestDelete(
                            transaction,
                            budgetID: context.budgetID,
                            repository: transactionRepository,
                            reconciliationRepository: reconciliationRepository,
                            context: context
                        )
                    }
                },
                onConfirmDelete: { review in
                    Task {
                        await viewModel.confirmDelete(
                            review, currentContext: rowContext,
                            repository: transactionRepository,
                            onChanged: localDataDidMutate
                        )
                    }
                },
                onToggleCleared: toggleCleared,
                onConfirmUnlock: { request in
                    Task {
                        await clearedSwipe.confirmUnlock(
                            request, currentContext: rowContext,
                            reconciliationRepository: reconciliationRepository,
                            onUnlocked: localDataDidMutate
                        )
                    }
                }
            )

            AccountTransactionsFeedFooter(
                mode: viewModel.showsSearchFooter(hasLoadedSnapshot: displayState.hasLoadedSnapshot)
                    ? .search(isLoading: viewModel.isSearchLoading(budgetID: budgetID), errorMessage: viewModel.searchErrorMessage)
                    : .browse,
                statusFilter: viewModel.statusFilter,
                hasStructuredConditions: viewModel.activeFeedQuery.hasStructuredConditions,
                transactionCount: displayState.transactionCount,
                reachedEnd: displayState.reachedEnd,
                hasLoadedSnapshot: displayState.hasLoadedSnapshot,
                isLoadingOlder: viewModel.isLoadingOlder,
                onRetrySearch: { viewModel.retrySearch(budgetID: budgetID, repository: transactionRepository) },
                onLoadOlder: {
                    Task { await viewModel.loadOlder(budgetID: budgetID, repository: transactionRepository) }
                }
            )

            if viewModel.isLoading {
                ProgressView(viewModel.statusFilter.loadingMessage)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 16)
                    .plainListRow()
            }

            if let errorMessage = viewModel.loadErrorMessage ?? viewModel.errorMessage ?? clearedSwipe.errorMessage {
                Text(errorMessage)
                    .font(ActualistTypography.rowTitle(for: density))
                    .foregroundStyle(ActualistTheme.danger)
                    .padding(.horizontal, 16)
                    .plainListRow()

                if displayState.transactionCount == 0 {
                    Button("Retry") {
                        Task { await viewModel.loadLocal(budgetID: budgetID, repository: transactionRepository) }
                    }
                    .font(ActualistTypography.control(for: density))
                    .frame(maxWidth: .infinity)
                    .plainListRow()
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(ActualistTheme.background)
        .modifier(HorizontalSafeAreaContentMargins())
        .modifier(TransactionNavigationTitleModifier(
            title: displayState.title,
            isVisible: !presentation.isCategoryInspector
        ))
        .safeAreaBar(edge: .top, spacing: 0) {
            if presentation.isCategoryInspector {
                inspectorHeader(displayState)
            }
        }
        .toolbar {
            if !presentation.isCategoryInspector {
                if transactionBatchPresentation.isBatchFlowActive {
                    if transactionBatchPresentation.isSelectionMode {
                        AccountTransactionsSelectionToolbar(
                            batchPresentation: transactionBatchPresentation,
                            feedContext: transactionBatchFeedContext,
                            budgetID: budgetID,
                            transactionRepository: transactionRepository,
                            appState: appState
                        )
                    }
                } else {
                    if scope.categoryDetails != nil {
                        ToolbarItem(placement: .topBarLeading) {
                            Button {
                                dismiss()
                            } label: {
                                Image(systemName: "xmark")
                            }
                            .accessibilityLabel("Close Category Details")
                        }
                    }

                    if let account = scope.account {
                        ToolbarItem(placement: .topBarTrailing) {
                            AccountTransactionActionsMenu(
                                accountID: account.id,
                                lifecycleCoordinator: lifecycleCoordinator,
                                viewModel: viewModel,
                                budgetID: budgetID,
                                repository: transactionRepository,
                                runningBalanceSetting: displayState.runningBalanceSetting,
                                onReconcile: startReconciliation,
                                onBankSync: localDataDidMutate,
                                onMoreFilters: presentTransactionFilters,
                                onSavedFilters: presentSavedTransactionFilters,
                                onSelectTransactions: {
                                    transactionBatchPresentation.enter(context: transactionBatchFeedContext)
                                },
                                onExportCSV: { isCSVExportPresented = true },
                                onImportCSV: { isCSVImportPresented = true }
                            )
                        }
                    } else if scope.categoryDetails == nil {
                        ToolbarItem(placement: .topBarTrailing) {
                            TransactionFeedActionsMenu(
                                viewModel: viewModel,
                                budgetID: budgetID,
                                repository: transactionRepository,
                                onMoreFilters: presentTransactionFilters,
                                onSavedFilters: presentSavedTransactionFilters,
                                onSelectTransactions: {
                                    transactionBatchPresentation.enter(context: transactionBatchFeedContext)
                                }
                            )
                        }
                    }

                    if scope.categoryDetails == nil {
                        ToolbarSpacer(.fixed, placement: .topBarTrailing)
                    }

                    ToolbarItemGroup(placement: .topBarTrailing) {
                        Button {
                            showSearch()
                        } label: {
                            Image(systemName: "magnifyingglass")
                        }
                        .actualistToolbarGlassButton()
                        .accessibilityLabel("Search Transactions")
                        #if DEBUG && targetEnvironment(simulator)
                        .accessibilityValue(
                            Text("\(pendingIDs.count) pending"), isEnabled: NotificationReviewFixture.enabled(in: appState)
                        )
                        #endif

                        Button {
                            viewModel.showCreateEditor(using: appState, presenter: transactionPresenter)
                        } label: {
                            Image(systemName: "plus")
                        }
                        .actualistToolbarGlassButton()
                        .keyboardShortcut("n", modifiers: [.command])
                        .accessibilityLabel("Add Transaction")
                    }
                }
            }
        }
        .onAppear { notificationVisit.appeared(routes: appState.routeCoordinator) }
        .task(id: presentationState) {
            await notificationVisit.update(presentationState, model: viewModel, state: appState) {
                isSearchFieldFocused = false
                viewModel.isSearchFieldVisible = false
            }
        }
        .task {
            accountSearch.attach(viewModel, budgetID: budgetID)
            await viewModel.feedDidAppear(
                budgetID: budgetID,
                changeRevision: appState.dataRevision(of: AccountTransactionsViewModel.followedCaches),
                repository: transactionRepository
            )
        }
        .refreshable {
            await viewModel.refresh(
                budgetID: budgetID,
                repository: transactionRepository,
                sync: {
                    guard let budgetID else { return }
                    _ = await appState.refreshLocalFirstData(budgetID: budgetID, force: true)
                },
                onChanged: onChanged
            )
        }
        .onChange(of: appState.dataRevision(of: AccountTransactionsViewModel.followedCaches)) { _, revision in
            Task {
                guard await viewModel.followChange(revision, budgetID: budgetID, repository: transactionRepository),
                      let reconciliationIdentity else { return }
                reconciliationCoordinator.refreshIfActive(
                    identity: reconciliationIdentity,
                    repository: reconciliationRepository
                )
            }
        }
        .onSpendingSearchRoute(isSpendingFeed: scope == .spending, budgetID: budgetID) { query in
            guard viewModel.applyRoutedSearch(query, budgetID: budgetID, repository: transactionRepository) else {
                return false
            }
            showSearch()
            return true
        }
        .onBudgetSessionChange {
            clearedSwipe.reset()
            viewModel.resetDeleteReview()
            Task { await viewModel.budgetDidChange(to: budgetID, repository: transactionRepository) }
        }
        .onChange(of: transactionPresenter.presentation == nil) { _, editorDismissed in
            viewModel.editorPresentationChanged(
                editorDismissed: editorDismissed,
                budgetID: budgetID,
                repository: transactionRepository
            )
        }
        .onChange(of: reconciliationIdentity) {
            reconciliationCoordinator.reconcileContext(reconciliationIdentity)
        }
        .onDisappear {
            reconciliationCoordinator.cancel()
            transactionBatchPresentation.feedDidDisappear()
            if let spendingVisit {
                spendingVisit.unmount(hostID)
                return
            }
            accountSearch.detach(viewModel)
            viewModel.feedDidDisappear(editorIsPresented: transactionPresenter.presentation != nil)
            guard notificationVisit.disappeared(
                spending: scope == .spending, routes: appState.routeCoordinator
            ) else { return }
            Task {
                await viewModel.reviewPendingNewTransactions(reviewIntent) { intent in
                    await appState.clearPendingNewTransactionIDs(intent)
                }
            }
        }
        .sensoryFeedback(.selection, trigger: viewModel.deleteIntentFeedback)
        .sensoryFeedback(.success, trigger: viewModel.deleteSuccessFeedback)
        .sensoryFeedback(.selection, trigger: clearedSwipe.successFeedback)
        .sheet(isPresented: reconciliationSheetBinding) {
            AccountReconciliationTargetSheet(
                coordinator: reconciliationCoordinator,
                privacyModeEnabled: appState.settings.randomizedDisplayValuesEnabled,
                onRetry: retryReconciliationStart
            )
        }
        .modifier(AccountLifecyclePresentationHost(coordinator: lifecycleCoordinator))
        .modifier(TransactionFilterPresentationHost(presentation: transactionFilterPresentation))
        .modifier(TransactionScheduleConversionPresentationHost(
            coordinator: scheduleConversionCoordinator,
            onCurrentSessionCommitted: onChanged
        ))
        .modifier(TransactionCSVExportPresentationHost(
            isPresented: $isCSVExportPresented,
            accountID: scope.account?.id
        ))
        .modifier(TransactionCSVImportPresentationHost(
            isPresented: $isCSVImportPresented,
            accountID: scope.account?.id
        ))
        .modifier(TransactionBatchPresentationHost(
            presentation: transactionBatchPresentation,
            selectedBudgetID: budgetID,
            sessionGeneration: appState.localFirstStore.budgetSessionGeneration,
            context: transactionBatchFeedContext,
            feedContext: {
                viewModel.transactionBatchFeedContext(
                    budgetID: budgetID,
                    sessionGeneration: appState.localFirstStore.budgetSessionGeneration,
                    repository: transactionRepository
                )
            },
            batchRepository: appState.localFirstStore.transactionCommands,
            onCommitted: { localDataDidMutate(ifSessionCurrent: $0.sessionCurrent) },
            duplicateRepository: appState.localFirstStore.transactionCommands,
            mergeRepository: appState.localFirstStore.transactionCommands,
            onDuplicateCommitted: { localDataDidMutate(ifSessionCurrent: $0.sessionCurrent) },
            onMergeCommitted: { localDataDidMutate(ifSessionCurrent: $0.sessionCurrent) }
        ))
    }

    private var searchTextBinding: Binding<String> {
        Binding(
            get: { viewModel.searchText },
            set: { viewModel.searchTextDidChange($0, budgetID: budgetID, repository: transactionRepository) }
        )
    }

    private var deletePresentationBinding: Binding<TransactionDeletePresentation?> {
        Binding(
            get: { viewModel.deletePresentation },
            set: { viewModel.deletePresentation = $0 }
        )
    }

    private var reconciliationSheetBinding: Binding<Bool> {
        .presented(
            when: { reconciliationCoordinator.presentsTargetSheet },
            onDismiss: { reconciliationCoordinator.targetSheetDismissed() }
        )
    }

    private func header(_ displayState: AccountTransactionsDisplayState) -> some View {
        AccountTransactionsSummaryView(
            scope: scope,
            displayState: displayState,
            categoryCarryoverIsEnabled: categoryCarryoverIsEnabled,
            categoryNotePresentation: categoryNotePresentation,
            categoryCarryoverIsUpdating: categoryCarryoverIsUpdating,
            canEditCategoryCarryover: canEditCategoryCarryover,
            categoryCarryoverErrorMessage: categoryCarryoverErrorMessage,
            onCategoryCarryoverChanged: onCategoryCarryoverChanged,
            templateDoor: templateDoor,
            onOpenTemplates: onOpenTemplates
        )
    }

    private func inspectorHeader(_ displayState: AccountTransactionsDisplayState) -> some View {
        HStack(spacing: 12) {
            Button {
                presentation.closeInspector()
            } label: {
                Image(systemName: "xmark")
            }
            .accessibilityLabel("Close Category Details")

            Text(displayState.title)
                .font(.headline)
                .lineLimit(1)

            Spacer(minLength: 0)

            Button {
                showSearch()
            } label: {
                Image(systemName: "magnifyingglass")
            }
            .accessibilityLabel("Search Transactions")

            Button {
                viewModel.showCreateEditor(using: appState, presenter: transactionPresenter)
            } label: {
                Image(systemName: "plus")
            }
            .accessibilityLabel("Add Transaction")
        }
        .buttonStyle(.glass)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(ActualistTheme.background)
        .overlay(alignment: .bottom) {
            Divider().overlay(ActualistTheme.separator)
        }
    }

    private func reconciliationPanel(
        _ presentation: AccountReconciliationPanelPresentation
    ) -> some View {
        AccountReconciliationPanel(
            presentation: presentation,
            onCreateAdjustment: {
                reconciliationCoordinator.createAdjustment(
                    repository: reconciliationRepository,
                    didMutate: localDataDidMutate
                )
            },
            onLockTransactions: {
                reconciliationCoordinator.lockTransactions(
                    repository: reconciliationRepository,
                    didMutate: localDataDidMutate
                )
            },
            onExit: {
                reconciliationCoordinator.exit(
                    repository: reconciliationRepository,
                    didMutate: localDataDidMutate
                )
            },
            onRetryRefresh: {
                guard let reconciliationIdentity else { return }
                reconciliationCoordinator.refreshIfActive(
                    identity: reconciliationIdentity,
                    repository: reconciliationRepository
                )
            }
        )
        .padding(.horizontal, 16)
        .padding(.top, 4)
    }

    private func showSearch() {
        withAnimation(.snappy(duration: 0.22)) {
            viewModel.isSearchFieldVisible = true
        }
    }

    private func hideSearch() {
        viewModel.clearSearch(budgetID: budgetID, repository: transactionRepository)
        isSearchFieldFocused = false

        withAnimation(.snappy(duration: 0.2)) {
            viewModel.isSearchFieldVisible = false
        }
    }

    private func startReconciliation() {
        guard let reconciliationIdentity else { return }
        reconciliationCoordinator.start(
            identity: reconciliationIdentity,
            currency: budgetCurrency,
            repository: reconciliationRepository,
            currentSessionGeneration: { [appState] in appState.localFirstStore.budgetSessionGeneration }
        )
    }

    private func retryReconciliationStart() {
        reconciliationCoordinator.cancel()
        startReconciliation()
    }

    private var rowContext: TransactionSelectionContext? {
        TransactionClearedSwipeCoordinator.context(
            scope: scope,
            budgetID: budgetID,
            sessionGeneration: appState.localFirstStore.budgetSessionGeneration
        )
    }

    private func toggleCleared(_ transaction: ActualTransaction) {
        let context = rowContext
        Task {
            guard context == rowContext else { return }
            await clearedSwipe.toggle(
                transaction,
                context: context,
                batchRepository: appState.localFirstStore.transactionCommands,
                reconciliationRepository: reconciliationRepository
            ) { localDataDidMutate(ifSessionCurrent: $0.sessionCurrent) }
        }
    }

    private func localDataDidMutate() {
        onChanged()
    }

    /// A commit's tail reports whether the budget it wrote is still open; a
    /// write to a closed session changes nothing on this screen.
    private func localDataDidMutate(ifSessionCurrent sessionCurrent: Bool) {
        if sessionCurrent { localDataDidMutate() }
    }
}
