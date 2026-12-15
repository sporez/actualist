import Foundation
import Observation

@MainActor
@Observable
final class OnboardingViewModel {
    var serverURLString = ""
    var actualPassword = ""
    var loginMethods: [ActualLoginMethod] = []
    var hasLoadedLoginMethods = false
    var isLoadingLoginMethods = false
    var isConnecting = false
    var isUsingPassword = false
    var isEnteringDemo = false

    typealias LoginMethodsLoader = @MainActor (AppState, String) async -> ActualLoginMethodsResponse?
    private let loginMethodsLoader: LoginMethodsLoader
    @ObservationIgnored private var loginMethodsGeneration = OperationGeneration()

    init(loginMethodsLoader: @escaping LoginMethodsLoader = { appState, url in
        await appState.loadLocalFirstLoginMethods(serverURLString: url)
    }) {
        self.loginMethodsLoader = loginMethodsLoader
    }

    func hydrate(from appState: AppState) {
        serverURLString = appState.settings.localFirstServerURLString
    }

    func serverURLDidChange() {
        loginMethodsGeneration.begin()
        isLoadingLoginMethods = false
        loginMethods = []
        hasLoadedLoginMethods = false
        isUsingPassword = false
        actualPassword = ""
    }

    func continueFromServer(
        using appState: AppState,
        browserSession: @escaping ActualOpenIDBrowserSession
    ) async {
        guard await loadLoginMethods(using: appState),
              supportsOpenID, !supportsPassword else {
            return
        }
        await connectWithOpenID(using: appState, browserSession: browserSession)
    }

    /// Enter demo mode with sample data. No server traffic is involved; the
    /// store seeds a local-only budget so the user can explore the app.
    func enterDemo(using appState: AppState) async {
        isEnteringDemo = true
        appState.lastErrorMessage = nil
        await appState.enterDemoMode()
        isEnteringDemo = false
    }

    /// Returns true only when the response was applied. A response for a
    /// superseded request or an edited URL is dropped so it can never start
    /// OpenID against a server the user is no longer pointing at.
    private func loadLoginMethods(using appState: AppState) async -> Bool {
        let generation = loginMethodsGeneration.begin()
        let requestedURL = serverURLString
        isLoadingLoginMethods = true
        appState.lastErrorMessage = nil
        let response = await loginMethodsLoader(appState, requestedURL)
        guard loginMethodsGeneration.isCurrent(generation, requiringNotCancelled: false) else { return false }
        isLoadingLoginMethods = false
        guard serverURLString == requestedURL, let response else { return false }
        loginMethods = response.availableLoginMethods
        hasLoadedLoginMethods = true
        isUsingPassword = supportsPassword && !supportsOpenID
        return true
    }

    func connectWithPassword(using appState: AppState) async {
        isConnecting = true
        appState.lastErrorMessage = nil
        let succeeded = await appState.saveLocalFirstConnection(serverURLString: serverURLString, password: actualPassword)
        if succeeded {
            actualPassword = ""
        }
        isConnecting = false
    }

    func connectWithOpenID(
        using appState: AppState,
        browserSession: @escaping ActualOpenIDBrowserSession
    ) async {
        isConnecting = true
        appState.lastErrorMessage = nil
        _ = await appState.saveLocalFirstOpenIDConnection(
            serverURLString: serverURLString,
            browserSession: browserSession
        )
        isConnecting = false
    }

    var canEditCustomHeaders: Bool {
        HTTPOrigin.validatedURL(from: serverURLString) != nil
            && !isLoadingLoginMethods && !isConnecting && !isEnteringDemo
    }

    var canLoadLoginMethods: Bool {
        ConnectionInputValidation.hasContent(serverURLString)
            && !isLoadingLoginMethods
            && !isConnecting
            && !isEnteringDemo
    }

    var canConnectWithPassword: Bool {
        ConnectionInputValidation.canConnect(
            serverURL: serverURLString, password: actualPassword, isBusy: isConnecting
        )
    }

    var supportsPassword: Bool {
        loginMethods.contains { $0.authenticationMethod == .password }
    }

    var supportsOpenID: Bool {
        loginMethods.contains { $0.authenticationMethod == .openID }
    }

    var showsPasswordForm: Bool {
        hasLoadedLoginMethods && supportsPassword && isUsingPassword
    }

    var showsOpenIDAction: Bool {
        hasLoadedLoginMethods && supportsOpenID && !isUsingPassword
    }

    var unsupportedAuthenticationMessage: String? {
        guard hasLoadedLoginMethods, !supportsPassword, !supportsOpenID else {
            return nil
        }
        let identifiers = loginMethods.map(\.identifier)
        if identifiers.contains("header") {
            return "This server signs people in with a method Actualist does not support."
        }
        if identifiers.isEmpty {
            return "Actualist cannot sign in to this server. It does not offer a sign-in method Actualist supports."
        }
        return "This server signs people in with a method Actualist does not support."
    }

    var connectionSecurityWarning: String? {
        ActualServerConnectionSecurity.warningMessage(for: serverURLString)
    }

    func showsLocalNetworkSettingsAction(for errorMessage: String?) -> Bool {
        errorMessage == ActualAPIError.localNetworkDenied.localizedDescription
    }
}

/// State machine for the budget-open workflow surfaced by `BudgetPickerView`.
///
/// Kept as an explicit enum (rather than loose flags) because a budget open is a
/// multi-step flow (download -> decrypt -> import -> sync) whose in-flight,
/// encryption-prompt, and failure outcomes must stay coherent.
enum BudgetPickerOpenState: Equatable {
    case idle
    case opening(budgetID: String)
    case needsEncryptionPassword(ActualBudget)
    case failed(message: String)
}

@MainActor
@Observable
final class BudgetPickerViewModel {
    var isLoading = false
    var openState: BudgetPickerOpenState = .idle

    init(openIdleTimeout: Duration = .seconds(60)) {
        self.openIdleTimeout = openIdleTimeout
    }

    /// Idle window for a budget-open attempt (`BudgetOpenWatchdog`).
    private let openIdleTimeout: Duration

    private(set) var openTask: Task<Void, Never>?
    @ObservationIgnored private var openGeneration = OperationGeneration()

    var openingBudgetID: String? {
        if case .opening(let budgetID) = openState { return budgetID }
        return nil
    }

    var hasInFlightOpen: Bool {
        openingBudgetID != nil
    }

    /// Reloads the budget list and reports whether discovery completed
    /// successfully. A thrown error — including cancellation — is `false`:
    /// callers must never treat it as a discovered empty server.
    @discardableResult
    func reload(using appState: AppState) async -> Bool {
        isLoading = true
        let succeeded: Bool
        do {
            try await appState.loadBudgets()
            if case .failed = openState {
                openState = .idle
            }
            succeeded = true
        } catch {
            appState.lastErrorMessage = error.userFacingMessage
            openState = error.userFacingMessage.map { .failed(message: $0) } ?? .idle
            succeeded = false
        }
        isLoading = false
        return succeeded
    }

    func selectBudget(_ budget: ActualBudget, using appState: AppState) {
        startOpen(budget, password: nil, using: appState)
    }

    func unlockBudget(_ budget: ActualBudget, password: String, using appState: AppState) {
        startOpen(budget, password: password, using: appState)
    }

    /// Called when the encrypted-budget sheet is dismissed without unlocking.
    func dismissEncryptionPrompt() {
        if case .needsEncryptionPassword = openState {
            openState = .idle
        }
    }

    private func startOpen(_ budget: ActualBudget, password: String?, using appState: AppState) {
        openTask?.cancel()
        let generation = openGeneration.begin()
        openState = .opening(budgetID: budget.syncID)
        appState.lastErrorMessage = nil

        openTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.runOpen(budget, password: password, using: appState, generation: generation)
        }
    }

    private func runOpen(
        _ budget: ActualBudget,
        password: String?,
        using appState: AppState,
        generation: Int
    ) async {
        // A cancelled caller (a newer open replacing this one) cancels the
        // transition the same way the watchdog does.
        let transitions = appState.budgetSessionTransitions
        let result = await BudgetOpenWatchdog.run(
            idleTimeout: openIdleTimeout, cancel: { transitions.cancel() }
        ) {
            await appState.selectBudgetForCurrentBackend(budget, encryptionPassword: password)
        }

        // A newer open (or dismissal) should own the screen state; bail before
        // overwriting it with a stale result.
        guard openGeneration.isCurrent(generation, requiringNotCancelled: false), !Task.isCancelled else { return }

        if result.didStall {
            appState.lastErrorMessage = BudgetOpenWatchdog.stallMessage
            openState = .failed(message: BudgetOpenWatchdog.stallMessage)
        } else {
            switch result.outcome {
            case .needsEncryptionPassword:
                openState = .needsEncryptionPassword(budget)
            case .failed(let message?):
                openState = .failed(message: message)
            case .opened, .failed(nil), .superseded, .busy:
                // Success: AppState moves to .ready and RootView swaps in MainTabView.
                openState = .idle
            }
        }
    }
}
