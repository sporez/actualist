import Foundation
import Testing
@testable import Actualist

/// The Bank Sync screen with Enable Banking accounts: which accounts Sync All
/// downloads, mixed SimpleFIN and Enable Banking runs, and the copy.
@MainActor
struct EnableBankingBankSyncViewModelTests {
    private let support = LocalFirstActualStoreTests()
    private typealias StubSimpleFINTransport = LocalFirstActualStoreTests.StubSimpleFINTransport
    private typealias StubEnableBankingTransport = EnableBankingTestSupport.StubTransport

    private func makeModel(
        simpleFIN: StubSimpleFINTransport,
        enableBanking: StubEnableBankingTransport,
        linkSavingsToSimpleFIN: Bool,
        enableBankingStatus: String? = nil
    ) async throws -> (BankSyncViewModel, LocalFirstActualStoreTests.OpenedWritableStoreBundle) {
        let bundle = try await EnableBankingTestSupport.makeStore(
            support: support, simpleFIN: simpleFIN, enableBanking: enableBanking
        )
        if linkSavingsToSimpleFIN {
            try await bundle.store.bankSync.linkBankAccount("savings", to: support.remoteAccount(), budgetID: "group-1")
        }
        try await EnableBankingTestSupport.link(
            bundle.store, accountID: "credit", remoteAccountID: "eb-acct-checking",
            bankName: "Synthetic Bank", status: enableBankingStatus
        )
        let model = BankSyncViewModel(store: bundle.store, budgetID: "group-1", currency: .usd)
        await model.load()
        return (model, bundle)
    }

    private func simpleFINDownload(errorCode: String? = nil) -> StubSimpleFINTransport {
        StubSimpleFINTransport(
            remoteAccounts: [support.remoteAccount(balance: "0.00")],
            response: SimpleFINTransactionsResponse(
                downloads: errorCode == nil ? ["sfin-1": BankSyncAccountDownload(
                    transactions: [support.remoteTransaction(id: "sf-1", amount: "-10.00", dayID: "20261001", payeeName: "Coffee Shop")],
                    startingBalance: nil, errorType: nil, errorCode: nil
                )] : [:],
                errorType: errorCode,
                errorCode: errorCode
            )
        )
    }

    private func enableBankingTransport(_ scenario: String = "booked-and-pending") throws -> StubEnableBankingTransport {
        StubEnableBankingTransport(["eb-acct-checking": .success(try EnableBankingTestSupport.download(scenario))])
    }

    // MARK: - Mixed runs

    /// A failed SimpleFIN batch names its cause once, and the Enable Banking accounts' lines stay.
    @Test func mixedWholeRequestFailureKeepsTheEnableBankingResultLines() async throws {
        let (model, bundle) = try await makeModel(
            simpleFIN: simpleFINDownload(errorCode: "SERVER_DOWN"),
            enableBanking: try enableBankingTransport(),
            linkSavingsToSimpleFIN: true
        )
        defer { withExtendedLifetime(bundle) {} }
        #expect(model.canSyncAll)

        await model.syncAll()

        #expect(model.phase == .ready)
        #expect(model.resultLines.map(\.id) == ["credit"])
        #expect(model.resultLines.first?.addedCount == 3)
        #expect(model.resultLines.first?.openingBalanceText != nil)
        let run = try #require(model.lastRun)
        #expect(run.failure == .serverDown)
        #expect(run.summary.hasPrefix("1 of 2 accounts synced"))
        #expect(run.summary.hasSuffix(BankSyncWholeRequestFailure.serverDown.otherAccountsNote(on: .server)))
        #expect(model.accountLines.first { $0.id == "savings" }?.statusText == "Not synced")
    }

    @Test func simpleFINOnlyWholeRequestFailureStillShowsOneCause() async throws {
        let (model, bundle) = try await makeModel(
            simpleFIN: simpleFINDownload(errorCode: "SERVER_DOWN"),
            enableBanking: StubEnableBankingTransport(support: .success(.notConfigured)),
            linkSavingsToSimpleFIN: true
        )
        defer { withExtendedLifetime(bundle) {} }
        await model.syncAll()
        #expect(model.resultLines.isEmpty)
        #expect(model.lastRun?.summary == "No accounts synced\n" + BankSyncWholeRequestFailure.serverDown.summary(on: .server))
    }

    @Test func thrownSimpleFINFailureStillSyncsTheEnableBankingAccounts() async throws {
        // The SimpleFIN status answers; its transactions route is missing.
        let simpleFIN = StubSimpleFINTransport(remoteAccounts: [support.remoteAccount(balance: "0.00")], response: nil)
        let (model, bundle) = try await makeModel(
            simpleFIN: simpleFIN, enableBanking: try enableBankingTransport(), linkSavingsToSimpleFIN: true
        )

        await model.syncAll()

        #expect(model.resultLines.map(\.id) == ["credit"])
        guard case .failed(let message) = model.phase else {
            Issue.record("expected the SimpleFIN failure on screen")
            return
        }
        #expect(!message.contains(BankSyncRunTally.simpleFINNotSyncedNote))
        #expect(model.lastRun?.summary.hasSuffix(BankSyncRunTally.simpleFINNotSyncedNote) == true)
        #expect(try await EnableBankingTestSupport.storedStatus(bundle.store, accountID: "credit") == "ok")
    }

    // MARK: - Enable Banking only

    @Test func enableBankingOnlyBudgetSyncsWithoutSimpleFIN() async throws {
        let (model, bundle) = try await makeModel(
            simpleFIN: StubSimpleFINTransport(support: .notConfigured),
            enableBanking: try enableBankingTransport(),
            linkSavingsToSimpleFIN: false
        )
        defer { withExtendedLifetime(bundle) {} }
        #expect(model.enableBankingSupport == .configured)
        #expect(model.canSyncAll)
        #expect(!model.canLinkAccounts)
        #expect(model.canEnableBackgroundSync)
        // SimpleFIN can still be set up on this device beside Enable Banking.
        #expect(model.showsSimpleFINTokenSection)
        let credit = try #require(model.accountLines.first { $0.id == "credit" })
        #expect(credit.provider == .enableBanking)
        #expect(credit.isSyncable)
        #expect(!credit.canUnlink)
        #expect(model.linkedAccountDisplayName(for: credit) == "Credit Card")

        await model.syncAll()
        #expect(model.phase == .ready)
        #expect(model.resultLines.map(\.id) == ["credit"])
    }

    @Test func serverWithoutEnableBankingLeavesThoseAccountsUnsynced() async throws {
        let enableBanking = StubEnableBankingTransport(support: .success(.notConfigured))
        let (model, bundle) = try await makeModel(
            simpleFIN: StubSimpleFINTransport(support: .notConfigured),
            enableBanking: enableBanking,
            linkSavingsToSimpleFIN: false
        )
        defer { withExtendedLifetime(bundle) {} }
        #expect(model.enableBankingSupport == .notConfigured)
        #expect(!model.canSyncAll)
        #expect(!model.canEnableBackgroundSync)
        #expect(model.showsSimpleFINTokenSection)
        #expect(await enableBanking.requests.isEmpty)
        #expect(await model.prepareAccount("credit"))
        model.updatePrivacyMode(true)
        let name = PrivacyDisplay.sampleName(for: .account, id: "credit")
        let alert = await model.syncAccount("credit")
        #expect(alert == "\(name) didn’t sync\nEnable Banking is unavailable. Check your Actual server.")
        #expect(try await bundle.store.bankSync.bankSyncLastRun(budgetID: "group-1") == nil)
    }

    @Test func budgetWithoutEnableBankingAccountsNeverAsksItsStatus() async throws {
        let enableBanking = StubEnableBankingTransport()
        let bundle = try await EnableBankingTestSupport.makeStore(
            support: support, simpleFIN: simpleFINDownload(), enableBanking: enableBanking
        )
        try await bundle.store.bankSync.linkBankAccount("savings", to: support.remoteAccount(), budgetID: "group-1")
        let model = BankSyncViewModel(store: bundle.store, budgetID: "group-1", currency: .usd)
        await model.load()
        #expect(model.enableBankingSupport == nil)
        #expect(await enableBanking.statusRequests == 0)
        #expect(model.canSyncAll)
    }

    @Test func expiredConsentSaysToReconnectInTheWebApp() async throws {
        let (model, bundle) = try await makeModel(
            simpleFIN: StubSimpleFINTransport(support: .notConfigured),
            enableBanking: try enableBankingTransport(),
            linkSavingsToSimpleFIN: false,
            enableBankingStatus: "reauth-required"
        )
        defer { withExtendedLifetime(bundle) {} }
        let credit = try #require(model.accountLines.first { $0.id == "credit" })
        #expect(credit.statusText == "Reconnect in Actual web app")
        #expect(credit.linkedFooterText.contains("Reconnect this account in the Actual web app"))
    }

    // MARK: - Copy

    @Test func copyNamesEveryProviderTheServerServes() {
        let mixed = BankSyncCopy.connections(support: .configured, hasDeviceKey: true, hasWallet: true, isDemoMode: false)
        #expect(mixed.title == "Connections" && mixed.text == "SimpleFIN, Apple Wallet")
        #expect(mixed.footer == "SimpleFIN syncs through your Actual server. Apple Wallet syncs on this device.")
        let local = BankSyncCopy.connections(support: .notConfigured, hasDeviceKey: true, hasWallet: true, isDemoMode: false)
        #expect(local.footer == "SimpleFIN and Apple Wallet sync on this device.")
        #expect(BankSyncCopy.connections(support: .configured, hasDeviceKey: false, enableBanking: .configured, isDemoMode: false).text
            == "SimpleFIN, Enable Banking")
        #expect(BankSyncCopy.connections(support: .notConfigured, hasDeviceKey: false, enableBanking: .configured, isDemoMode: false).text
            == "Enable Banking")
        #expect(BankSyncCopy.connections(support: .notConfigured, hasDeviceKey: true, enableBanking: .configured, isDemoMode: false).text
            == "SimpleFIN, Enable Banking")
        #expect(BankSyncCopy.connections(support: .configured, hasDeviceKey: false, isDemoMode: false).text
            == "SimpleFIN")
        #expect(BankSyncCopy.connections(support: nil, hasDeviceKey: false, enableBanking: .notConfigured, isDemoMode: false).text
            == "Not connected")
        #expect(BankSyncCopy.backgroundSyncFooter(support: .notConfigured, enableBanking: .configured, phase: .ready, isDemoMode: false)
            == "After a background sync, Actualist downloads transactions from this budget’s linked bank accounts. You will not get a notification.")
        #expect(BankSyncCopy.backgroundSyncFooter(support: .notConfigured, phase: .ready, isDemoMode: false)
            == "Works when SimpleFIN or Enable Banking is set up on your Actual server, or a SimpleFIN key is saved on this device.")
        #expect(BankSyncCopy.statusText(durableStatus: "reauth-required", provider: .simpleFIN) == "Reconnect required")
        #expect(BankSyncCopy.statusText(durableStatus: "reauth-required", provider: .enableBanking) == "Reconnect in Actual web app")
        #expect(BankSyncCopy.statusText(durableStatus: "not-configured") == "Not set up on server")
    }

    /// A revoked Enable Banking session reaches Actual as a plain failure, so the status stays
    /// `failed`; only a failed Enable Banking account adds where to reconnect. SimpleFIN and
    /// `reauth-required` wording is unchanged.
    @Test func failedEnableBankingAccountSaysWhereToReconnect() {
        let hint = "If this keeps happening, reconnect it in the Actual web app."
        #expect(BankSyncCopy.failedHint(durableStatus: "failed", provider: .enableBanking) == hint)
        #expect(BankSyncCopy.failedHint(durableStatus: "failed", provider: .simpleFIN) == nil)
        #expect(BankSyncCopy.failedHint(durableStatus: "reauth-required", provider: .enableBanking) == nil)
        #expect(BankSyncCopy.failedHint(durableStatus: "ok", provider: .enableBanking) == nil)
        #expect(BankSyncCopy.failedHint(durableStatus: nil, provider: .enableBanking) == nil)
        #expect(BankSyncCopy.failedHint(durableStatus: "failed", provider: nil) == nil)

        #expect(BankSyncCopy.statusText(durableStatus: "failed", provider: .enableBanking) == "Failed")
        #expect(BankSyncCopy.linkedFooter(provider: .enableBanking, durableStatus: "failed")
            == "Bank Sync failed for this account. " + hint)
        #expect(BankSyncCopy.linkedFooter(provider: .enableBanking, durableStatus: "ok")
            == "This account syncs through Enable Banking. Link, reconnect or unlink it in the Actual web app.")
        #expect(BankSyncCopy.linkedFooter(provider: .enableBanking, durableStatus: "reauth-required")
            == "Your bank needs you to sign in again. Reconnect this account in the Actual web app, then sync here.")
        #expect(BankSyncCopy.linkedFooter(provider: .simpleFIN, durableStatus: "failed")
            == "Unlinking keeps this account’s transactions. Only the bank connection is removed.")
    }

    /// Only SimpleFIN accounts are linked here; with Enable Banking alone the footer points to the web app.
    @Test func accountsFooterSaysWhereEnableBankingAccountsAreLinked() {
        let link = "Tap an account to link it to a bank account or unlink it."
        let webApp = "Tap an account to see how it syncs. Link Enable Banking accounts in the Actual web app."
        #expect(BankSyncCopy.accountsFooter(support: .notConfigured, hasDeviceKey: false, enableBanking: .configured) == webApp)
        #expect(BankSyncCopy.accountsFooter(support: nil, hasDeviceKey: false, enableBanking: .configured) == webApp)
        #expect(BankSyncCopy.accountsFooter(support: .configured, hasDeviceKey: false, enableBanking: .configured) == link)
        #expect(BankSyncCopy.accountsFooter(support: .notConfigured, hasDeviceKey: true, enableBanking: .configured) == link)
        #expect(BankSyncCopy.accountsFooter(support: .configured, hasDeviceKey: false, enableBanking: nil) == link)
        #expect(BankSyncCopy.accountsFooter(support: .unsupported, hasDeviceKey: false, enableBanking: .notConfigured) == link)
    }
}
