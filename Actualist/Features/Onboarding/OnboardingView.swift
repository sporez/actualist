import AuthenticationServices
import SwiftUI
import UIKit

struct OnboardingView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.actualistDensity) private var density
    @Environment(\.openURL) private var openURL
    @Environment(\.webAuthenticationSession) private var webAuthenticationSession
    @State private var viewModel = OnboardingViewModel()
    @State private var showDemoConfirmation = false
    @State private var showCustomHeaders = false

    var body: some View {
        ZStack {
            ActualistTheme.background.ignoresSafeArea()

            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    Spacer(minLength: 42)

                    VStack(alignment: .leading, spacing: 10) {
                        Text("Actualist")
                            .font(.system(.largeTitle, design: .rounded, weight: .bold))
                            .foregroundStyle(ActualistTheme.primaryText)

                        Text("Connect to your Actual Budget server.")
                            .font(ActualistTypography.sectionTitle(for: density))
                            .foregroundStyle(ActualistTheme.secondaryText)

                        Text("Enter your server address. Next, you will be asked to sign in.")
                            .font(ActualistTypography.body(for: density))
                            .foregroundStyle(ActualistTheme.secondaryText.opacity(0.82))
                    }

                    GlassPanel {
                        VStack(alignment: .leading, spacing: 18) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Server URL")
                                    .font(ActualistTypography.rowLabel(for: density))
                                    .foregroundStyle(ActualistTheme.secondaryText)

                                TextField(
                                    "",
                                    text: $viewModel.serverURLString,
                                    prompt: Text("https://actual.example.com")
                                        .foregroundStyle(ActualistTheme.secondaryText)
                                )
                                .font(ActualistTypography.rowTitle(for: density))
                                .foregroundStyle(ActualistTheme.primaryText)
                                .tint(ActualistTheme.primaryText)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .keyboardType(.URL)
                                .textContentType(.URL)
                                .multilineTextAlignment(.leading)
                                .accessibilityLabel("Server URL")
                            }
                        }
                    }

                    if viewModel.showsPasswordForm {
                        GlassPanel {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Server Password")
                                    .font(ActualistTypography.rowLabel(for: density))
                                    .foregroundStyle(ActualistTheme.secondaryText)

                                SecureField(
                                    "Password",
                                    text: $viewModel.actualPassword,
                                    prompt: Text("Password").foregroundStyle(ActualistTheme.secondaryText)
                                )
                                .font(ActualistTypography.rowTitle(for: density))
                                .foregroundStyle(ActualistTheme.primaryText)
                                .textContentType(.password)
                                .textInputAutocapitalization(.never)
                                .multilineTextAlignment(.leading)
                                .accessibilityLabel("Server Password")
                            }
                        }
                    }

                    if let message = viewModel.unsupportedAuthenticationMessage {
                        Text(message)
                            .font(ActualistTypography.rowTitle(for: density))
                            .foregroundStyle(ActualistTheme.warning)
                    }

                    if let warning = viewModel.connectionSecurityWarning {
                        Text(warning)
                            .font(ActualistTypography.rowLabel(for: density))
                            .foregroundStyle(ActualistTheme.warning)
                    }

                    if let message = appState.lastErrorMessage {
                        Text(message)
                            .font(ActualistTypography.rowTitle(for: density))
                            .foregroundStyle(ActualistTheme.danger)

                        if viewModel.showsLocalNetworkSettingsAction(for: message) {
                            Button {
                                guard let settingsURL = URL(string: UIApplication.openSettingsURLString) else {
                                    return
                                }
                                openURL(settingsURL)
                            } label: {
                                Label("Open Actualist Settings", systemImage: "gearshape.fill")
                                    .font(ActualistTypography.control(for: density))
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.glass)
                        }
                    }

                    if !viewModel.hasLoadedLoginMethods {
                        Button {
                            Task {
                                await viewModel.continueFromServer(using: appState) { authorizationURL in
                                    try await authenticate(using: authorizationURL)
                                }
                            }
                        } label: {
                            HStack {
                                if viewModel.isLoadingLoginMethods {
                                    ProgressView()
                                }
                                Text(viewModel.isLoadingLoginMethods ? "Checking Server" : "Continue")
                                    .font(ActualistTypography.control(for: density))
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glassProminent)
                        .tint(ActualistTheme.accent)
                        .disabled(!viewModel.canLoadLoginMethods)
                    }

                    if viewModel.showsOpenIDAction {
                        Button {
                            Task {
                                await viewModel.connectWithOpenID(using: appState) { authorizationURL in
                                    try await authenticate(using: authorizationURL)
                                }
                            }
                        } label: {
                            HStack {
                                if viewModel.isConnecting {
                                    ProgressView()
                                }
                                Text(viewModel.isConnecting ? "Signing In" : "Continue with OpenID")
                                    .font(ActualistTypography.control(for: density))
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glassProminent)
                        .tint(ActualistTheme.accent)
                        .disabled(viewModel.isConnecting)
                    }

                    if viewModel.showsPasswordForm {
                        Button {
                            Task { await viewModel.connectWithPassword(using: appState) }
                        } label: {
                            HStack {
                                if viewModel.isConnecting {
                                    ProgressView()
                                }
                                Text(viewModel.isConnecting ? "Connecting" : "Connect with Password")
                                    .font(ActualistTypography.control(for: density))
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glassProminent)
                        .tint(ActualistTheme.accent)
                        .disabled(!viewModel.canConnectWithPassword)
                    }

                    if viewModel.hasLoadedLoginMethods && viewModel.supportsPassword && viewModel.supportsOpenID {
                        Button {
                            viewModel.isUsingPassword.toggle()
                            appState.lastErrorMessage = nil
                        } label: {
                            Text(viewModel.isUsingPassword ? "Use OpenID instead" : "Use server password")
                                .font(ActualistTypography.control(for: density))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glass)
                        .disabled(viewModel.isConnecting)
                    }

                    if !viewModel.hasLoadedLoginMethods && appState.canEnterDemoMode {
                        Button {
                            showDemoConfirmation = true
                        } label: {
                            HStack {
                                if viewModel.isEnteringDemo {
                                    ProgressView()
                                }
                                Text(viewModel.isEnteringDemo ? "Starting Demo" : "Demo")
                                    .font(ActualistTypography.control(for: density))
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glass)
                        .disabled(viewModel.isEnteringDemo || viewModel.isLoadingLoginMethods || viewModel.isConnecting)
                        .accessibilityHint("Explore Actualist with sample data")
                        .confirmationDialog(
                            "Try With Sample Data?",
                            isPresented: $showDemoConfirmation,
                            titleVisibility: .visible
                        ) {
                            Button("Enter Demo") {
                                Task { await viewModel.enterDemo(using: appState) }
                            }
                            Button("Cancel", role: .cancel) {}
                        } message: {
                            Text("Explore Actualist with sample data. Nothing is sent to a server.")
                        }
                    }

                    Button("Custom Headers") { showCustomHeaders = true }
                        .buttonStyle(.glass)
                        .disabled(!viewModel.canEditCustomHeaders)

                    if appState.canCancelReauthentication {
                        Button {
                            appState.cancelReauthentication()
                        } label: {
                            Text("Cancel")
                                .font(ActualistTypography.control(for: density))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glass)
                        .disabled(viewModel.isConnecting || viewModel.isLoadingLoginMethods)
                    }
                }
                .padding(24)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .vertical)
            .scrollDismissesKeyboard(.interactively)
        }
        .sheet(isPresented: $showCustomHeaders) {
            CustomHeadersSettingsView(
                store: appState.localFirstStore,
                primaryURLString: viewModel.serverURLString,
                fallbackURLString: appState.settings.fallbackServerURLString,
                context: .onboarding
            )
            .reviewSheetPresentation(appState: appState)
        }
        .onAppear {
            viewModel.hydrate(from: appState)
        }
        .onChange(of: viewModel.serverURLString) { _, _ in
            if viewModel.hasLoadedLoginMethods {
                viewModel.serverURLDidChange()
            }
        }
    }

    private func authenticate(using request: ActualOpenIDBrowserRequest) async throws -> URL {
        try await webAuthenticationSession.authenticate(
            using: request.url,
            callback: .customScheme(ActualOpenIDAuthenticationCoordinator.callbackScheme),
            preferredBrowserSession: nil,
            additionalHeaderFields: request.additionalHeaderFields
        )
    }
}

struct BudgetPickerView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.actualistDensity) private var density
    @State private var viewModel = BudgetPickerViewModel()
    @State private var encryptedBudgetPrompt: ActualBudget?
    @State private var encryptionPassword = ""
    @State private var emptyBudgetCoordinator = EmptyBudgetPickerCoordinator()

    var body: some View {
        NavigationStack {
            List {
                if let message = bannerErrorMessage {
                    Section {
                        Text(message)
                            .font(ActualistTypography.rowTitle(for: density))
                            .foregroundStyle(ActualistTheme.danger)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }

                if !appState.budgets.isEmpty {
                    Section {
                        ForEach(appState.budgets) { budget in
                            Button {
                                viewModel.selectBudget(budget, using: appState)
                            } label: {
                                HStack {
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(budgetDisplayName(budget))
                                            .font(ActualistTypography.rowTitle(for: density))
                                        if !appState.settings.randomizedDisplayValuesEnabled {
                                            Text(budget.syncID)
                                                .font(ActualistTypography.rowLabel(for: density))
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer()
                                    if viewModel.openingBudgetID == budget.syncID {
                                        ProgressView()
                                    } else {
                                        Image(systemName: "chevron.right")
                                            .foregroundStyle(ActualistTheme.secondaryText)
                                    }
                                }
                            }
                            .disabled(viewModel.hasInFlightOpen)
                        }
                    } header: {
                        Text("Choose Budget")
                    } footer: {
                        SampleValuesPickerFooter()
                    }
                }

                if emptyBudgetCoordinator.offer(using: appState) == .offered {
                    EmptyBudgetPickerSection(coordinator: emptyBudgetCoordinator)
                }
            }
            .scrollContentBackground(.hidden)
            .background(ActualistTheme.background)
            .emptyBudgetPickerPresentations(coordinator: emptyBudgetCoordinator)
            .navigationTitle("Budgets")
            .task {
                if appState.budgets.isEmpty {
                    let succeeded = await viewModel.reload(using: appState)
                    emptyBudgetCoordinator.recordDiscovery(succeeded: succeeded)
                }
            }
            .refreshable {
                let succeeded = await viewModel.reload(using: appState)
                emptyBudgetCoordinator.recordDiscovery(succeeded: succeeded)
            }
            .onChange(of: viewModel.openState) { _, newState in
                switch newState {
                case .needsEncryptionPassword(let budget):
                    encryptedBudgetPrompt = budget
                case .idle:
                    // A successful open clears the encrypted-budget sheet.
                    if encryptedBudgetPrompt != nil {
                        encryptedBudgetPrompt = nil
                        encryptionPassword = ""
                    }
                default:
                    break
                }
            }
            .sheet(item: $encryptedBudgetPrompt, onDismiss: clearEncryptedBudgetPassword) { budget in
                EncryptedBudgetUnlockSheet(
                    encryptionPassword: $encryptionPassword,
                    isUnlocking: isUnlockingEncryptedBudget,
                    errorMessage: encryptedSheetErrorMessage,
                    onCancel: {
                        encryptedBudgetPrompt = nil
                        viewModel.dismissEncryptionPrompt()
                        clearEncryptedBudgetPassword()
                    },
                    onUnlock: {
                        viewModel.unlockBudget(budget, password: encryptionPassword, using: appState)
                    }
                )
                .environment(appState)
            }
        }
    }

    private var bannerErrorMessage: String? {
        if case .failed(let message) = viewModel.openState {
            return message
        }
        return nil
    }

    private var encryptedSheetErrorMessage: String? {
        if case .failed(let message) = viewModel.openState {
            return message
        }
        return nil
    }

    private var isUnlockingEncryptedBudget: Bool {
        guard let budget = encryptedBudgetPrompt else { return false }
        return viewModel.openingBudgetID == budget.syncID
    }

    private func clearEncryptedBudgetPassword() {
        encryptionPassword = ""
    }

    private func budgetDisplayName(_ budget: ActualBudget) -> String {
        guard appState.settings.randomizedDisplayValuesEnabled else {
            return budget.name
        }

        return PrivacyDisplay.sampleName(for: .budget, id: budget.syncID)
    }
}
