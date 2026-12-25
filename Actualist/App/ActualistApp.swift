import AppIntents
import SwiftUI

enum AppSwitcherSnapshotPolicy {
    static func shouldCover(
        mode: AppSwitcherPrivacyMode,
        scenePhase: ScenePhase,
        isAppInitiatedSystemUISuppressed: Bool
    ) -> Bool {
        switch mode {
        case .off:
            false
        case .whenBackgrounded:
            scenePhase == .background
        case .always:
            !isAppInitiatedSystemUISuppressed && scenePhase != .active
        }
    }

    @MainActor
    static func shouldCover(appState: AppState, scenePhase: ScenePhase) -> Bool {
        shouldCover(
            mode: appState.settings.appSwitcherPrivacyMode,
            scenePhase: scenePhase,
            isAppInitiatedSystemUISuppressed: appState.isAppSwitcherCoverSuppressedForSystemUI
        )
    }
}

@main
struct ActualistApp: App {
    @UIApplicationDelegateAdaptor(ActualistApplicationDelegate.self) private var applicationDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var appState: AppState
    @State private var reviewPrompt: ReviewPromptCoordinator
    private let watchSync: WatchSyncCoordinator?
    private let simulatorLaunchCommand: SimulatorLaunchCommand?

    init() {
        NumberPadPopoverPolicy.install()
        #if DEBUG
        let appState = SyntheticCredentialFaultHarness.make(arguments: ProcessInfo.processInfo.arguments)
            ?? AppState()
        #else
        let appState = AppState()
        #endif
        let session = ShortcutsBudgetSession(appState: appState)
        watchSync = PhoneWatchSession().map { WatchSyncCoordinator(appState: appState, session: session, link: $0) }
        PortableExportFiles().sweepStale()
        #if DEBUG
        let simulatorLaunchCommand = SimulatorLaunchCommand.fromProcessInfo()
        #else
        let simulatorLaunchCommand: SimulatorLaunchCommand? = nil
        #endif
        if let simulatorLaunchCommand {
            SimulatorLaunchApplier.prepareDemoReplacementIfNeeded(
                simulatorLaunchCommand,
                appState: appState
            )
        }
        _appState = State(initialValue: appState)
        _reviewPrompt = State(initialValue: ReviewPromptCoordinator(
            ignoresUsageRules: simulatorLaunchCommand?.reviewPromptNow == true,
            isSuppressed: { appState.isDemoMode }
        ))
        self.simulatorLaunchCommand = simulatorLaunchCommand
        SpringboardQuickActionCoordinator.shared.configure(appState: appState)
        BackgroundTransactionRefreshCoordinator.shared.configure(appState: appState)
        WidgetSnapshotCoordinator.shared.configure(appState: appState)
        BudgetCalendarCoordinator.shared.configure(appState: appState)
        AppDependencyManager.shared.add { session }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                #if DEBUG
                .environment(\.bankSyncScreenSource, simulatorLaunchCommand?.bankSyncPreview == true ? .preview : .live)
                #endif
                .appSwitcherPrivacyProtected(using: appState)
                .appearanceColorScheme(appState.settings.appearance)
                .environment(reviewPrompt)
                .reviewPromptHost(reviewPrompt)
                .onAppear {
                    BackgroundTransactionRefreshCoordinator.shared.scheduleIfNeeded(for: appState)
                }
                .onOpenURL { url in
                    AppDeepLinkRouter.handle(url, appState: appState)
                }
                .task {
                    LaunchSignpost.event(LaunchStage.foregroundSessionStart)
                    reviewPrompt.recordActiveDay()
                    BudgetCalendarCoordinator.shared.beginForeground()
                    #if DEBUG
                    await SyntheticCredentialFaultHarness.prepareCacheIfRequested(
                        arguments: ProcessInfo.processInfo.arguments, appState: appState
                    )
                    #endif
                    await appState.beginForegroundSession()
                    if let command = simulatorLaunchCommand {
                        await SimulatorLaunchApplier.apply(command, to: appState)
                    }
                }
                .onReceive(
                    NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)
                ) { _ in
                    appState.refreshCredentialAvailability()
                }
                .onChange(of: scenePhase) { _, phase in
                    if phase == .active {
                        BudgetCalendarCoordinator.shared.beginForeground()
                        reviewPrompt.recordActiveDay()
                        appState.clearAppInitiatedSystemUIPresentationSuppression()
                        #if DEBUG
                        // The synthetic cached fixture must finish installation
                        // before launch restoration starts in the window task.
                        if !ProcessInfo.processInfo.arguments.contains("-actualist-test-credential-session") {
                            Task { await appState.beginForegroundSession() }
                        }
                        #else
                        Task {
                            await appState.beginForegroundSession()
                        }
                        #endif
                    } else if phase == .background {
                        watchSync?.enteringBackground()
                        BudgetCalendarCoordinator.shared.endForeground()
                        appState.endForegroundSession()
                        BackgroundTransactionRefreshCoordinator.shared.scheduleOnEnteringBackground(for: appState)
                    }
                }
        }
    }
}

private struct AppSwitcherPrivacyProtectionModifier: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(AppState.self) private var appState

    func body(content: Content) -> some View {
        content.overlay {
            if shouldCover {
                AppSwitcherPrivacyCover(theme: appState.settings.appearance.option(for: colorScheme))
                    .transition(.identity)
            }
        }
    }

    private var shouldCover: Bool {
        AppSwitcherSnapshotPolicy.shouldCover(appState: appState, scenePhase: scenePhase)
    }
}

private struct AppSwitcherPrivacyAwareDragIndicatorModifier: ViewModifier {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(AppState.self) private var appState

    func body(content: Content) -> some View {
        content.presentationDragIndicator(shouldCover ? .hidden : .visible)
    }

    private var shouldCover: Bool {
        AppSwitcherSnapshotPolicy.shouldCover(appState: appState, scenePhase: scenePhase)
    }
}

extension View {
    // Presented views have separate hosting layers.
    func appSwitcherPrivacyProtected(using appState: AppState) -> some View {
        modifier(AppSwitcherPrivacyProtectionModifier())
            .environment(appState)
    }

    // The system-owned grabber sits above the presented content.
    func appSwitcherPrivacyAwareDragIndicator() -> some View {
        modifier(AppSwitcherPrivacyAwareDragIndicatorModifier())
    }
}

private struct AppSwitcherPrivacyCover: View {
    let theme: ActualistThemeOption

    var body: some View {
        let palette = theme.palette

        ZStack {
            palette.background
                .ignoresSafeArea()

            Text("Actualist")
                .font(.title2.weight(.semibold))
                .foregroundStyle(palette.primaryText)
        }
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}
