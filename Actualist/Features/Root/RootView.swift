import SwiftUI

/// Delay before the shared launch placeholder draws. Long enough that a cached
/// launch goes straight from the system launch screen into the Budget, short
/// enough that a genuinely slow open — first import, migration, key access, old
/// hardware — still explains itself instead of showing an empty screen.
private let launchPlaceholderRevealDelay: Duration = .milliseconds(250)

struct RootView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @State private var accountSearch = AccountSearchHandoff()
    @State private var spendingVisit = SpendingVisit()
    @State private var budgetSession: AdaptiveBudgetSession?
    @State private var transactionPresenter = RootTransactionEditorPresenter()
    @State private var budgetSwitcher = BudgetSwitcherModel()
    @State private var adaptiveSelection: AdaptiveRootDestination? = .budget
    @State private var isLaunchPlaceholderRevealed = false
    @State private var launchPlaceholderRevealTask: Task<Void, Never>?
    @State private var hasPresentedInitialBudget = false

    var body: some View {
        // A system light/dark switch re-reads this without changing `themeIdentity`.
        let theme = appState.settings.appearance.option(for: colorScheme).palette

        Group {
            switch appState.setupPhase {
            case .needsConnection:
                OnboardingView()
            case .selectingBudget:
                BudgetPickerView()
            case .restoringBudget:
                sessionPlaceholder(theme: theme)
            case .credentialUnavailable:
                CredentialRecoveryView()
            case .ready:
                if appState.isReadyForMainTabs {
                    adaptiveShell(theme: theme)
                } else if appState.credentialRecoveryMessage != nil {
                    CredentialRecoveryView()
                } else if appState.hasSyncCredentials {
                    BudgetPickerView()
                } else {
                    OnboardingView()
                }
            }
        }
        .id(appState.themeIdentity)
        .background(theme.background.ignoresSafeArea())
        .tint(theme.chromeForeground)
        .environment(\.actualistDensity, appState.settings.displayDensity)
        .environment(transactionPresenter)
        .environment(spendingVisit)
        .environment(accountSearch)
        .onChange(of: appState.selectedTab) { _, tab in
            if tab != .spending { spendingVisit.leave(state: appState) }
        }
        .onChange(of: adaptiveSelection) { _, selection in
            if selection == .settings { spendingVisit.leave(state: appState) }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background: spendingVisit.enteredBackground()
            case .active: spendingVisit.returned(state: appState)
            default: break
            }
        }
        .modifier(MakeTransferConfirmationAlert(warning: spendingVisit.transferWarning))
        .modifier(TransactionFilterReplacementAlert(replacement: spendingVisit.model.filterReplacement, host: .list))
        .onChange(of: appState.dataRevision(of: [.savedFilters])) {
            DeletedSavedFilter.forget(in: TransactionFilterContext(appState), list: spendingVisit.model)
        }
        .syncResetHost(depth: 0, isEnabled: appState.isReadyForMainTabs)
        // After the host, which shows the switcher's menu presentations.
        .environment(budgetSwitcher)
        .onBudgetSessionChange {
            accountSearch = AccountSearchHandoff()
            spendingVisit = SpendingVisit()
            transactionPresenter.reconcile(using: appState)
        }
        .onChange(of: isLaunchGatePending, initial: true) { _, isPending in
            updateLaunchPlaceholderReveal(isPending)
        }
        .onChange(of: appState.setupPhase) { _, phase in
            handleSetupPhaseChange(phase)
        }
        .onChange(of: appState.settings.localFirstServerURLString) {
            transactionPresenter.reconcile(using: appState)
        }
        .onChange(of: transactionPresenter.presentation?.id) { _, id in
            guard id == nil else { return }
            if !transactionPresenter.consumeNewTransaction(using: appState) {
                transactionPresenter.presentPendingSharedEdit(
                    currentContext: TransactionEditorSession.Context(appState: appState)
                )
            }
        }
        .onChange(of: appState.routeCoordinator.readyAccountLifecycleReceiptID) { _, id in
            guard let id else { return }
            adaptiveSelection = AccountLifecycleRouting.consume(
                receiptID: id,
                using: appState,
                selection: adaptiveSelection
            )
        }
        .task {
            if budgetSession == nil {
                budgetSession = AdaptiveBudgetSession(repository: appState.budgetRepository, expansionStore: appState)
            }
        }
    }

    /// A session teardown unmounts the adaptive shell while RootView keeps this
    /// selection. Drop it so the next budget session starts on the current tab
    /// instead of restoring the destroyed session's Settings destination, and
    /// tell the app-session coordinator that no Budget is currently presented.
    private func handleSetupPhaseChange(_ phase: SetupPhase) {
        guard phase != .ready else { return }
        adaptiveSelection = nil
        appState.budgetDidPresent(nil)
    }

    private var currentPresentation: AdaptiveBudgetSession.Context? {
        guard let context = budgetSession?.presentedContext,
              context.budgetID == appState.settings.selectedBudgetID,
              context.generation == appState.localFirstStore.budgetSessionGeneration else { return nil }
        return context
    }

    /// The presented window: either the compact tab shell or the wide workspace,
    /// for the session's current context. Extracted from `body` so the launch
    /// gates above stay cheap for the type checker.
    private func adaptiveShell(theme: ActualistThemePalette) -> some View {
        GeometryReader { proxy in
            let mode = AdaptiveRootPresentationMode.mode(
                for: proxy.size.width,
                dynamicTypeScale: dynamicTypeSize.budgetLayoutScale
            )
            ZStack {
                if let budgetSession, let context = currentPresentation {
                    switch context.mode {
                    case .compact:
                        MainTabView(budgetViewModel: budgetSession.compactModel)
                            .environment(\.budgetRootWidth, proxy.size.width)
                            .transition(hasPresentedInitialBudget ? .opacity : .identity)
                            .onAppear {
                                hasPresentedInitialBudget = true
                                LaunchSignpost.event(LaunchStage.compactPresentation)
                                if let budgetID = context.budgetID {
                                    appState.budgetDidPresent(budgetID)
                                }
                            }
                    case .sidebar:
                        AdaptiveRootShell(
                            selection: $adaptiveSelection,
                            viewport: budgetSession.viewport,
                            budgetID: context.budgetID,
                            rootWidth: proxy.size.width
                        )
                        .transition(hasPresentedInitialBudget ? .opacity : .identity)
                        .onAppear {
                            hasPresentedInitialBudget = true
                            LaunchSignpost.event(LaunchStage.sidebarPresentation)
                            if let budgetID = context.budgetID {
                                appState.budgetDidPresent(budgetID)
                            }
                        }
                    }
                } else {
                    sessionPlaceholder(theme: theme)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(
                hasPresentedInitialBudget && !reduceMotion ? .easeInOut(duration: 0.22) : nil,
                value: budgetSession?.presentedContext?.mode
            )
            .onChange(of: mode) { _, newMode in
                applyPresentationMode(newMode)
            }
            .onChange(of: budgetSession?.presentedContext?.mode) { _, presentedMode in
                guard presentedMode == .compact else { return }
                adaptiveSelection = AdaptiveRootRouting.selectionAfterPresenting(
                    .compact,
                    from: adaptiveSelection,
                    using: appState
                )
            }
            .onChange(of: budgetSession != nil) { _, ready in
                guard ready else { return }
                requestSessionUpdate(mode: mode)
            }
            .task(id: appState.budgetSessionTransitions.keepsShell ? nil : AdaptiveBudgetSession.Context(
                mode: mode, budgetID: appState.settings.selectedBudgetID,
                generation: appState.localFirstStore.budgetSessionGeneration
            )) {
                requestSessionUpdate(mode: mode)
            }
        }
        #if DEBUG && targetEnvironment(simulator)
        // Simulator XCTest cannot drive the Duo hinge. Resize the real shell.
        .frame(maxWidth: spendingVisit.simulateFold ? 390 : .infinity)
        #endif
        .sheet(item: $transactionPresenter.presentation) { presentation in
            RootTransactionEditorContent(presentation: presentation)
                .appSwitcherPrivacyProtected(using: appState)
        }
        .modifier(SharedTransactionLinkStatus(
            resolver: transactionPresenter.sharedLinks,
            onCancel: transactionPresenter.cancelSharedLink
        ))
    }

    private func requestSessionUpdate(mode: AdaptiveRootPresentationMode) {
        // During a swap the installed database can precede the selection and launch seed.
        guard !appState.budgetSessionTransitions.keepsShell else { return }
        budgetSession?.update(
            mode: mode,
            budgetID: appState.settings.selectedBudgetID,
            appState: appState
        )
    }

    private func applyPresentationMode(_ mode: AdaptiveRootPresentationMode) {
        accountSearch.prepareForResize()
        if mode == .compact, let adaptiveSelection, adaptiveSelection.isAccount {
            AdaptiveRootRouting.activate(adaptiveSelection, using: appState)
        }
        requestSessionUpdate(mode: mode)
    }

    /// `true` while either launch gate is unresolved: restoring the saved budget,
    /// then preparing the session's first presentable month. Both draw the same
    /// placeholder.
    private var isLaunchGatePending: Bool {
        switch appState.setupPhase {
        case .restoringBudget:
            return true
        case .ready:
            guard appState.isReadyForMainTabs else { return false }
            return currentPresentation == nil
        case .needsConnection, .selectingBudget, .credentialUnavailable:
            return false
        }
    }

    /// Runs the reveal timer once per unresolved gate and cancels it the moment
    /// the Budget is presentable, so a late timer can never draw a loader over it.
    private func updateLaunchPlaceholderReveal(_ isPending: Bool) {
        guard isPending else {
            launchPlaceholderRevealTask?.cancel()
            launchPlaceholderRevealTask = nil
            isLaunchPlaceholderRevealed = false
            return
        }
        guard launchPlaceholderRevealTask == nil else { return }
        launchPlaceholderRevealTask = Task {
            // Invariant: a cancelled sleep returns early, and the
            // `Task.isCancelled` guard below then skips the reveal, so the
            // swallowed cancellation cannot show a stale placeholder.
            try? await Task.sleep(for: launchPlaceholderRevealDelay)
            guard !Task.isCancelled else { return }
            isLaunchPlaceholderRevealed = true
        }
    }

    /// The one launch placeholder, shared by both sequential gates — restoring
    /// the saved budget and creating/preparing the adaptive session — so they
    /// read as one continuous load instead of two loaders. Keep this centered and
    /// framed; an intrinsic-sized placeholder inside `GeometryReader` lands in
    /// the top-leading corner instead. It stays invisible for the first
    /// `launchPlaceholderRevealDelay` so a normal cached launch transitions from
    /// the system launch experience straight into the Budget.
    private func sessionPlaceholder(theme: ActualistThemePalette) -> some View {
        VStack(spacing: 12) {
            if isLaunchPlaceholderRevealed {
                ProgressView()
                Text("Opening local budget")
                    .foregroundStyle(theme.secondaryText)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
