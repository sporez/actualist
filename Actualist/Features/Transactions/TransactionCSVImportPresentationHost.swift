import SwiftUI
import UniformTypeIdentifiers

/// File-picker and review presentation for CSV import. Mirrors the export
/// host: the view only flips `isPresented`; the coordinator owns the workflow
/// state and the store does all parsing, matching, and writing.
struct TransactionCSVImportPresentationHost: ViewModifier {
    @Environment(AppState.self) private var appState
    @Binding var isPresented: Bool
    let accountID: String?
    @State private var coordinator = TransactionCSVImportCoordinator()

    func body(content: Content) -> some View {
        content
            .fileImporter(
                isPresented: pickerPresentation,
                allowedContentTypes: [UTType.commaSeparatedText, UTType.tabSeparatedText, UTType.plainText],
                allowsMultipleSelection: false
            ) { result in
                guard case .success(let urls) = result, let url = urls.first, let loadCSV else { return }
                Task { await loadCSV(url) }
            }
            #if DEBUG && targetEnvironment(simulator)
            .onChange(of: isPresented) { _, requested in
                guard requested, let demoCSV, let loadCSV else { return }
                isPresented = false
                Task {
                    guard appState.isDemoMode, appState.localFirstStore.isDemoBudgetActive else { return }
                    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).csv")
                    defer { try? FileManager.default.removeItem(at: url) }
                    do {
                        try demoCSV.write(to: url, atomically: true, encoding: .utf8)
                        await loadCSV(url)
                    } catch {
                        assertionFailure("Could not stage the demo CSV.")
                    }
                }
            }
            #endif
            .sheet(isPresented: reviewBinding) {
                reviewSheet
            }
            .sensoryFeedback(.success, trigger: coordinator.importFeedback)
            .onBudgetSessionChange { coordinator.reset() }
    }

    private var pickerPresentation: Binding<Bool> {
        #if DEBUG && targetEnvironment(simulator)
        if demoCSV != nil { return .constant(false) }
        #endif
        return $isPresented
    }

    #if DEBUG && targetEnvironment(simulator)
    private var demoCSV: String? {
        guard let csv = Self.fixture, appState.isDemoMode, appState.localFirstStore.isDemoBudgetActive else { return nil }
        return csv
    }

    private static let fixture: String? = {
        guard let command = SimulatorLaunchCommand.fromProcessInfo(), command.enterDemo else { return nil }
        switch command.screenPath {
        case ["accounts", "csv-import-fixture", "clean"]:
            return "Date,Payee,Amount\n2026-01-19,Sample Market,42.37\n"
        case ["accounts", "csv-import-fixture", "invalid-date"]:
            return "Date,Payee,Amount,Notes,Posted\nunknown,Sample Market,42.37,Receipt,01/19/2026\n"
        default:
            return nil
        }
    }()
    #endif

    private var loadCSV: (@MainActor (URL) async -> Void)? {
        guard let budgetID = appState.settings.selectedBudgetID, let accountID else { return nil }
        return { url in
            await coordinator.load(
                contentsOf: url,
                accountID: accountID,
                budgetID: budgetID,
                repository: appState.localFirstStore.transactionCSV
            )
        }
    }

    private var reviewBinding: Binding<Bool> {
        .presented(
            when: { coordinator.isPresenting },
            onDismiss: { coordinator.reset() }
        )
    }

    @ViewBuilder
    private var reviewSheet: some View {
        if let budgetID = appState.settings.selectedBudgetID {
            TransactionCSVImportReviewView(
                coordinator: coordinator,
                repository: appState.localFirstStore.transactionCSV,
                currency: appState.localFirstStore.budgetCurrency(budgetID: budgetID),
                isPrivacyModeEnabled: appState.settings.randomizedDisplayValuesEnabled,
                onCancel: { coordinator.reset() }
            )
            .appSwitcherPrivacyProtected(using: appState)
        } else {
            ChooseBudgetUnavailableView()
        }
    }
}
