import Foundation
import Testing
@testable import Actualist

/// Provider routing and device-local consent aren't represented in the Actual oracle.
@MainActor
struct WalletBankSyncRunTests {
    @MainActor
    private struct Fixture {
        let simple: LocalFirstActualStoreTests.StubSimpleFINTransport
        let enable: EnableBankingTestSupport.StubTransport
        let client = TestWalletClient()
        let wallet: WalletImportWorkflows
        let store: LocalFirstActualStore
        let bank: BankSyncWorkflows
        let link: WalletLink

        init(mixed: Bool) async throws {
            let support = LocalFirstActualStoreTests()
            let row = support.remoteTransaction(id: "coffee", amount: "-10.00", dayID: "20260702", payeeName: "Cafe")
            let download = BankSyncAccountDownload(
                transactions: [row], startingBalance: nil, errorType: nil, errorCode: nil
            )
            simple = .init(support: mixed ? .configured : .notConfigured, response: .init(
                downloads: ["sfin-1": download, "sfin-2": download], errorType: nil, errorCode: nil
            ))
            enable = .init(["eb": .success(try EnableBankingTestSupport.download("empty-download"))])
            store = try await EnableBankingTestSupport.makeStore(
                support: support, simpleFIN: simple, enableBanking: enable
            ).store
            wallet = WalletImportWorkflows(store: store, client: client)
            bank = BankSyncWorkflows(store: store, wallet: wallet)
            link = WalletLink(source: client.shared[0], accountID: "savings", cutoff: Date().addingTimeInterval(-10))
            try await wallet.link([link], budgetID: "group-1", generation: wallet.generation)
            client.fields = [WalletTransactionFields(
                id: UUID(), amount: 13, creditDebitIndicator: .credit, merchantName: "Gift",
                transactionDescription: "Gift", transactionDate: link.cutoff, status: .booked,
                walletAccountID: link.source.id.uuidString.lowercased()
            )]
            if mixed {
                try await bank.linkBankAccount("checking", to: support.remoteAccount(), budgetID: "group-1")
                try await bank.linkBankAccount("tracking", to: support.remoteAccount(id: "sfin-2"), budgetID: "group-1")
                try await EnableBankingTestSupport.link(store, accountID: "credit", remoteAccountID: "eb", bankName: nil)
            }
        }

        func model() -> BankSyncViewModel {
            BankSyncViewModel(
                bankSync: bank, runs: store.bankSyncPlans, simpleFIN: store.simpleFIN, enableBanking: store.enableBanking,
                budgetID: "group-1", currency: .usd, wallet: WalletImportCoordinator(
                    repository: wallet, budgetID: "group-1", budgetName: "Home", suggestions: [:]
                )
            )
        }
    }

    @Test func walletOnlyEnablesBothTriggersAndRespectsAlertConsent() async throws {
        let fixture = try await Fixture(mixed: false)
        let model = fixture.model()
        await model.load()
        #expect(model.canSyncAll && model.canEnableBackgroundSync && model.providerText == "Apple Wallet")
        let initial = try #require(model.displayedAccounts.first { $0.walletRow != nil })
        #expect(initial.subtitle == "Apple Wallet · Never synced")
        #expect(!model.displayedAccounts.contains { $0.id == "savings" })
        let first = try await fixture.bank.backgroundBankSyncApply(
            request: .init(budgetID: "group-1", notificationID: "background")
        )
        #expect(first.accountCount == 1 && first.insertedTransactionIDsByAccount["savings"]?.count == 1)
        let database = try fixture.store.requireDatabase(for: "group-1")
        let pending = try await PendingNewTransactionSQL.pendingNewTransactionIDsByAccount(in: database)
        #expect(pending == first.insertedTransactionIDsByAccount)
        // The view still holds the pre-background result for this authorization.
        await model.syncAll()
        #expect(model.phase == .ready && model.lastRun?.summary.contains("already matches") == true)
        let synced = try #require(model.displayedAccounts.first { $0.id == initial.id })
        #expect(synced.subtitle == "Apple Wallet · Synced just now")
        #expect(synced.statusColorKind == .healthy && synced.canUnlink)
        #expect(fixture.client.queries.count == 2 && !fixture.client.requests.contains(true))
        #expect(await fixture.simple.transactionsRequests.isEmpty)
        await #expect(throws: WalletAccessError.destinationChanged) {
            try await fixture.bank.linkBankAccount(
                "savings", to: LocalFirstActualStoreTests().remoteAccount(), budgetID: "group-1"
            )
        }
    }

    @Test(arguments: ["savings", "checking", "credit"])
    func accountMenuRequestsAndWritesOnlyItsFeed(account: String) async throws {
        let fixture = try await Fixture(mixed: true)
        let model = fixture.model()
        #expect(await model.prepareAccount(account))
        #expect(await fixture.simple.statusRequests == 0)
        let message = await model.syncAccount(account)
        #expect(message != nil && model.phase == .ready && model.lastRun?.trigger == .account)
        let saved = try #require(try await fixture.bank.bankSyncLastRun(budgetID: "group-1"))
        let name = try #require(model.accountLines.first { $0.id == account }?.name)
        let provider = account == "savings" ? "Apple Wallet" : account == "checking" ? "SimpleFIN" : "Enable Banking"
        #expect(saved.summary.hasPrefix("\(name) · \(provider) · "))
        #expect(BankSyncCopy.lastRunCaption(saved, now: saved.finishedAt) == "just now")
        let diagnostic = try #require(await fixture.store.bankSyncDiagnosticSnapshot())
        #expect(diagnostic.lastRun?.summary == "")
        #expect(fixture.client.queries.count == (account == "savings" ? 1 : 0))
        let simpleRequests = await fixture.simple.transactionsRequests
        let enableRequests = await fixture.enable.requests
        #expect(simpleRequests.map(\.accountIDs) == (account == "checking" ? [["sfin-1"]] : []))
        #expect(enableRequests.map(\.accountID) == (account == "credit" ? ["eb"] : []))
        let rows = try await fixture.bank.bankSyncAccountRows(budgetID: "group-1")
        #expect(rows.filter { $0.id != account }.allSatisfy { $0.lastSyncEpochMilliseconds == nil })
        let database = try fixture.store.requireDatabase(for: "group-1")
        #expect(try await PendingNewTransactionSQL.pendingNewTransactionIDsByAccount(in: database).isEmpty)
    }

    @Test func walletDenialLeavesOtherProvidersUsableAndPacingDoesNotBlockWallet() async throws {
        let fixture = try await Fixture(mixed: true)
        fixture.client.error = .denied
        let model = fixture.model()
        await model.load()
        await model.syncAll()
        let blocked = try #require(model.displayedAccounts.first { $0.walletRow != nil })
        #expect(blocked.statusColorKind == .failed && blocked.statusText == "Needs attention")
        #expect(blocked.walletRow?.status == WalletAccessError.denied.errorDescription)
        #expect(model.lastRun?.summary.contains("\nSome Wallet accounts couldn’t sync") == true)
        #expect(await fixture.simple.transactionsRequests.count == 1)
        #expect(await fixture.enable.requests.count == 1)
        fixture.client.error = nil
        let background = try await fixture.bank.backgroundBankSyncApply(budgetID: "group-1")
        #expect(background.insertedTransactionIDsByAccount["savings"]?.count == 1)
        #expect(await fixture.simple.transactionsRequests.count == 1)
    }

    @Test func overlappingWalletRunCannotCommitTwice() async throws {
        let fixture = try await Fixture(mixed: false)
        let wallet = fixture.wallet
        let link = fixture.link
        fixture.store.seams.walletImportBeforeCommitHook = { _ in
            await #expect(throws: BankSyncWorkflows.BankSyncStoreError.staleGeneration) {
                _ = try await wallet.sync(link, budgetID: "group-1")
            }
        }
        let result = try await fixture.bank.backgroundBankSyncApply(budgetID: "group-1")
        #expect(result.insertedTransactionIDsByAccount["savings"]?.count == 1)
        #expect(fixture.client.queries.count == 1)
    }
}
