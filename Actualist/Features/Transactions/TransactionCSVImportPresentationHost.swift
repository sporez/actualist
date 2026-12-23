import SwiftUI
import UniformTypeIdentifiers

/// File-picker and review presentation for transaction imports. Mirrors the export
/// host: the view only flips `isPresented`; the coordinator owns the workflow
/// state and the store does all parsing, matching, and writing.
struct TransactionCSVImportPresentationHost: ViewModifier {
    @Environment(AppState.self) private var appState
    @Binding var isPresented: Bool
    let accountID: String?
    @State private var coordinator = TransactionCSVImportCoordinator()

    private static let importTypes: [UTType] = {
        let statements = ["ofx", "qfx", "qif"].compactMap { UTType(filenameExtension: $0) }
        return [.commaSeparatedText, .tabSeparatedText, .plainText, .xml] + statements
    }()

    func body(content: Content) -> some View {
        content
            .fileImporter(
                isPresented: pickerPresentation,
                allowedContentTypes: Self.importTypes,
                allowsMultipleSelection: false
            ) { result in
                guard case .success(let urls) = result, let url = urls.first, let loadFile else { return }
                Task { await loadFile(url) }
            }
            #if DEBUG && targetEnvironment(simulator)
            .onChange(of: isPresented) { _, requested in
                guard requested, let demoFile, let loadFile else { return }
                isPresented = false
                Task {
                    guard appState.isDemoMode, appState.localFirstStore.isDemoBudgetActive else { return }
                    let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).\(demoFile.ext)")
                    defer { try? FileManager.default.removeItem(at: url) }
                    do {
                        try demoFile.text.write(to: url, atomically: true, encoding: .utf8)
                        await loadFile(url)
                    } catch {
                        assertionFailure("Could not stage the demo file.")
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
        if demoFile != nil { return .constant(false) }
        #endif
        return $isPresented
    }

    #if DEBUG && targetEnvironment(simulator)
    private typealias DemoFile = (ext: String, text: String)

    private var demoFile: DemoFile? {
        guard let file = Self.fixture, appState.isDemoMode, appState.localFirstStore.isDemoBudgetActive else { return nil }
        return file
    }

    private static let fixture: DemoFile? = {
        guard let command = SimulatorLaunchCommand.fromProcessInfo(), command.enterDemo else { return nil }
        switch command.screenPath {
        case ["accounts", "csv-import-fixture", "large"]:
            return ("qif", "!Type:Bank\n" + String(repeating: "D12/15/2026\nT-1.25\nPBulk\n^\n", count: TransactionCSVImportLimits.maxRows))
        case ["accounts", "csv-import-fixture", "clean"]:
            return ("csv", "Date,Payee,Amount\n2026-01-19,Sample Market,42.37\n")
        case ["accounts", "csv-import-fixture", "invalid-date"]:
            return ("csv", "Date,Payee,Amount,Notes,Posted\nunknown,Sample Market,42.37,Receipt,01/19/2026\n")
        case ["accounts", "csv-import-fixture", "qif"]:
            return ("qif", "!Type:Bank\nD01/19/2026\nT42.37\nPSample Market\nMSample Memo\n^\n")
        case ["accounts", "csv-import-fixture", "camt"]:
            return ("xml", """
                <Document><BkToCstmrStmt><Stmt><Ntry>
                <Amt Ccy="USD">42.37</Amt><CdtDbtInd>DBIT</CdtDbtInd>
                <BookgDt><Dt>2026-01-19</Dt></BookgDt><AcctSvcrRef>sample-camt-1</AcctSvcrRef>
                <NtryDtls><TxDtls><RltdPties><Cdtr><Nm>Sample Market</Nm></Cdtr></RltdPties>
                <RmtInf><Ustrd>Sample Memo</Ustrd></RmtInf></TxDtls></NtryDtls>
                </Ntry></Stmt></BkToCstmrStmt></Document>
                """)
        case ["accounts", "csv-import-fixture", "qfx"]:
            return ("qfx", """
                <OFX><BANKMSGSRSV1><STMTTRNRS><STMTRS><BANKTRANLIST>
                <STMTTRN><DTPOSTED>20260119</DTPOSTED><TRNAMT>42.37</TRNAMT>
                <FITID>demo-1</FITID><NAME>Sample Market</NAME><MEMO>Sample Memo</MEMO></STMTTRN>
                </BANKTRANLIST></STMTRS></STMTTRNRS></BANKMSGSRSV1></OFX>
                """)
        default:
            return nil
        }
    }()
    #endif

    private var loadFile: (@MainActor (URL) async -> Void)? {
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
