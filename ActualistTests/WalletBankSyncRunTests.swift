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
        let budget: ActualBudget
        let bank: BankSyncWorkflows
        let link: WalletLink
        let card: WalletLink

        init(mixed: Bool, unreadable: Bool = false) async throws {
            let support = LocalFirstActualStoreTests()
            let row = support.remoteTransaction(id: "coffee", amount: unreadable ? "unreadable" : "-10.00", dayID: "20260702", payeeName: "Cafe")
            let download = BankSyncAccountDownload(
                transactions: [row], startingBalance: nil, errorType: nil, errorCode: nil
            )
            simple = .init(support: mixed ? .configured : .notConfigured, response: .init(
                downloads: ["sfin-1": download, "sfin-2": download], errorType: nil, errorCode: nil
            ))
            enable = .init(["eb": .success(try EnableBankingTestSupport.download("empty-download"))])
            let bundle = try await EnableBankingTestSupport.makeStore(
                support: support, simpleFIN: simple, enableBanking: enable,
                additionalFixtureSQL: "INSERT INTO accounts VALUES ('card', 'Travel Card', 0, 0, 0, 5);"
            )
            store = bundle.store
            budget = bundle.budget
            wallet = WalletImportWorkflows(store: store, client: client)
            bank = BankSyncWorkflows(store: store, wallet: wallet)
            link = WalletLink(source: client.shared[0], accountID: "savings", cutoff: Date().addingTimeInterval(-10))
            let source = WalletAccount(id: UUID(), name: "Apple Card", currency: "USD", isLiability: true)
            client.shared.append(source)
            card = WalletLink(source: source, accountID: "card", cutoff: link.cutoff)
            try await wallet.link([link, card], budgetID: "group-1", generation: wallet.generation)
            client.fields = [WalletTransactionFields(
                id: UUID(), amount: 13, creditDebitIndicator: .credit, merchantName: "Gift",
                transactionDescription: "Gift", transactionDate: link.cutoff, status: .booked,
                walletAccountID: link.source.id.uuidString.lowercased()
            )]
            if mixed {
                try await bank.linkBankAccount("checking", to: support.remoteAccount(), budgetID: "group-1")
                if unreadable { return }
                try await bank.linkBankAccount("tracking", to: support.remoteAccount(id: "sfin-2"), budgetID: "group-1")
                try await EnableBankingTestSupport.link(store, accountID: "credit", remoteAccountID: "eb", bankName: nil)
            }
        }

        func addPendingCardPurchase() {
            client.fields.append(WalletTransactionFields(
                id: UUID(), amount: 8, creditDebitIndicator: .debit, merchantName: "Cafe",
                transactionDescription: "Coffee", transactionDate: card.cutoff, status: .pending,
                walletAccountID: card.source.id.uuidString.lowercased()
            ))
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

    @Test(arguments: [false, true])
    func walletCreditSurvivesUnreadableRemoteSummary(background: Bool) async throws {
        let fixture = try await Fixture(mixed: true, unreadable: true)
        let model = fixture.model()
        if background {
            await #expect(throws: BankSyncWorkflows.BankSyncStoreError.unresolvedProblems) {
                _ = try await fixture.bank.backgroundBankSyncApply(budgetID: "group-1")
            }
        } else {
            await model.load()
            await model.syncAll()
        }
        let saved = try #require(try await fixture.bank.bankSyncLastRun(budgetID: "group-1"))
        #expect(saved.summary.contains("Apple Wallet · Added 1 transaction"))
        #expect(!saved.summary.contains("Nothing was saved"))
        guard !background else { return }
        #expect(model.failureMessage == saved.summary)
        #expect(model.resultLines.first?.problemCount == 1)
    }

    @Test func walletOnlyEnablesBothTriggersAndRespectsAlertConsent() async throws {
        let fixture = try await Fixture(mixed: false)
        let accounts = AccountsViewModel()
        let wallet = fixture.wallet
        let membership = wallet.linkRevision
        let snapshot = try await wallet.snapshot(budgetID: "group-1")
        let savings = try #require(snapshot.destinations.first { $0.id == "savings" })
        #expect(!savings.bankSyncLinked && snapshot.syncableLinks.count == 2)
        #expect(accounts.syncState(for: savings, wallet: wallet.cachedLinks(budgetID: "group-1")) == .healthy)
        let model = fixture.model()
        await model.load()
        #expect(model.canSyncAll && model.canEnableBackgroundSync && model.providerText == "Apple Wallet")
        let initial = try #require(model.displayedAccounts.first { $0.walletRow != nil })
        #expect(initial.subtitle == "Apple Wallet · Never synced")
        #expect(!model.displayedAccounts.contains { $0.id == "savings" })
        let first = try await fixture.bank.backgroundBankSyncApply(
            request: .init(budgetID: "group-1", notificationID: "background")
        )
        #expect(first.accountCount == 2 && first.insertedTransactionIDsByAccount["savings"]?.count == 1)
        let database = try fixture.store.requireDatabase(for: "group-1")
        let pending = try await PendingNewTransactionSQL.pendingNewTransactionIDsByAccount(in: database)
        #expect(pending == first.insertedTransactionIDsByAccount)
        let cached = try #require(wallet.cachedLinks(budgetID: "group-1"))
        #expect(cached.links.allSatisfy { $0.lastSync != nil })
        let revision = fixture.store.cacheCoherence.revision(of: [.walletLinks], budgetID: "group-1")
        // The view still holds the pre-background result for this authorization.
        await model.syncAll()
        #expect(model.phase == .ready && model.lastRun?.summary.contains("already matches") == true)
        #expect(fixture.store.cacheCoherence.revision(of: [.walletLinks], budgetID: "group-1") != revision)
        #expect(wallet.linkRevision == membership)
        #expect(accounts.syncState(for: savings, wallet: wallet.cachedLinks(budgetID: "group-1")) == .healthy)
        let ids = ["wallet-\(fixture.link.id)", "wallet-\(fixture.card.id)"]
        #expect(model.resultLines.map(\.id) == ids)
        #expect(model.resultLines.map(\.accountName) == ["Savings", "Travel Card"])
        // Sample Values masks the rows already on screen, under the same name the destination account shows elsewhere.
        model.updatePrivacyMode(true)
        let sampleNames = ["savings", "card"].map { PrivacyDisplay.sampleName(for: .account, id: $0) }
        #expect(model.resultLines.map(\.accountName) == sampleNames)
        #expect(model.displayedAccounts.filter { $0.walletRow != nil }.map(\.name) == sampleNames)
        #expect(model.linkedAccountDisplayName(for: initial) != initial.walletRow?.link.source.name)
        model.selectAccount(initial.id)
        await model.unlinkSelected()
        #expect(model.selectedAccountID == initial.id && model.canSyncAll)
        model.dismissAccountSheet()
        model.updatePrivacyMode(false)
        #expect(model.resultLines.map(\.accountName) == ["Savings", "Travel Card"])
        #expect(model.resultLines.allSatisfy {
            $0.addedCount == 0 && $0.updatedCount == 0 && $0.statusText == nil && $0.statusHintText == nil
        })
        // The background run already saved Savings' one Wallet credit, so the repeat finds it unchanged;
        // Travel Card has nothing to download.
        #expect(model.resultLines.map(\.unchangedCount) == [1, 0])
        #expect(model.resultLines.map(\.hasNoChanges) == [false, true])
        let synced = try #require(model.displayedAccounts.first { $0.id == initial.id })
        #expect(synced.subtitle == "Apple Wallet · Synced just now")
        #expect(synced.statusColorKind == .healthy && synced.canUnlink)
        #expect(fixture.client.queries.count == 4 && !fixture.client.requests.contains(true))
        fixture.addPendingCardPurchase()
        fixture.client.currentBalance = -1_000
        await model.syncAll()
        #expect(model.resultLines.map(\.id) == ids)
        #expect(model.resultLines.map(\.addedCount) == [0, 2])
        #expect(model.lastRun?.summary == "Apple Wallet · Added 1 transaction · Added 1 opening balance")
        fixture.client.fields[1].status = .booked
        await model.syncAll()
        #expect(model.resultLines.map(\.id) == ids)
        #expect(model.resultLines.map(\.addedCount) == [0, 0])
        #expect(model.resultLines.map(\.updatedCount) == [0, 1])
        #expect(model.resultLines.last?.statusHintText == nil)
        #expect(model.lastRun?.summary == "Apple Wallet · Updated 1 match")
        #expect(await fixture.simple.transactionsRequests.isEmpty)
        await #expect(throws: WalletAccessError.destinationChanged) {
            try await fixture.bank.linkBankAccount(
                "savings", to: LocalFirstActualStoreTests().remoteAccount(), budgetID: "group-1"
            )
        }
    }

    @Test(arguments: [(4, false), (0, false), (0, true)])
    func walletResultRowReadsLikeASimpleFINRow(unchanged: Int, fails: Bool) {
        let result: Result<BankSyncReview.ApplyResult, WalletAccessError> = fails
            ? .failure(.denied)
            : .success(BankSyncReview.ApplyResult(
                insertedCount: 0, updatedCount: 0, unchangedCount: unchanged,
                openingBalanceInserted: false, insertedTransactionIDsByAccount: [:]
            ))
        let outcome = WalletBankSyncRun.Outcome(linkID: UUID(), accountID: "savings", result: result)
        let line = outcome.resultSource(accountNames: ["savings": "Savings"])
            .line(BankSyncPrivacyProjection(isEnabled: false, currency: .usd))
        #expect(line.unchangedCount == unchanged)
        #expect(line.hasNoChanges == (unchanged == 0 && !fails))
        #expect((line.statusText != nil) == fails)
        #expect((line.statusHintText != nil) == fails)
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
        #expect(model.resultLines.map(\.id) == [account == "savings" ? "wallet-\(fixture.link.id)" : account])
        #expect(model.resultLines.map(\.accountName) == [name])
        let provider = account == "savings" ? "Apple Wallet" : account == "checking" ? "SimpleFIN" : "Enable Banking"
        #expect(saved.summary.hasPrefix("\(name) · \(provider) · "))
        #expect(BankSyncCopy.lastRunCaption(saved, now: saved.finishedAt) == "just now")
        let diagnostic = try #require(await fixture.store.bankSync.bankSyncDiagnosticSnapshot())
        #expect(diagnostic.lastRun?.summary == "")
        #expect(diagnostic.accounts.count == 3)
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
        fixture.addPendingCardPurchase()
        let client = fixture.client
        client.requests.removeAll()
        client.onAccess = { [weak client] in client?.error = client?.requests.count == 1 ? .denied : nil }
        let model = fixture.model()
        await model.load()
        await model.syncAll()
        let accounts = AccountsViewModel()
        let wallet = fixture.wallet
        let displays = fixture.store.accounts.accountDisplays(budgetID: "group-1")
        let savings = try #require(displays.first { $0.id == "savings" }?.account)
        let cached = try #require(wallet.cachedLinks(budgetID: "group-1"))
        #expect(accounts.syncState(for: savings, wallet: cached) == .failed)
        for id in ["checking", "credit"] {
            let remote = try #require(displays.first { $0.id == id }?.account)
            #expect(remote.bankSyncLinked && accounts.syncState(for: remote, wallet: cached) == remote.bankSyncState)
        }
        let blocked = try #require(model.displayedAccounts.first { $0.walletRow != nil })
        #expect(blocked.statusColorKind == .failed && blocked.statusText == "Needs attention")
        #expect(blocked.walletRow?.status == WalletAccessError.denied.errorDescription)
        let remoteIDs = ["checking", "credit", "tracking"]
        #expect(model.resultLines.map(\.id) == remoteIDs + ["wallet-\(fixture.link.id)", "wallet-\(fixture.card.id)"])
        #expect(model.resultLines.map(\.accountName) == ["Checking", "Credit Card", "Tracking", "Savings", "Travel Card"])
        let skipped = try #require(model.resultLines.first { $0.id == blocked.id })
        #expect(skipped.statusText == "Skipped · Needs attention" && skipped.statusHintText == blocked.walletRow?.status)
        #expect(skipped.addedCount == 0 && skipped.updatedCount == 0 && skipped.unchangedCount == 0)
        let saved = try #require(model.resultLines.last)
        #expect(saved.addedCount == 1 && saved.statusText == nil && saved.statusHintText == nil)
        #expect(model.resultLines.map(\.addedCount) == [1, 1, 1, 0, 1])
        #expect(model.resultLines.map(\.updatedCount) == [0, 0, 0, 0, 0])
        #expect(model.lastRun?.summary == """
            Added 2 transactions · Added 1 opening balance
            Apple Wallet · Added 1 transaction
            Some Wallet accounts couldn’t sync.
            """)
        #expect(await fixture.simple.transactionsRequests.count == 1)
        #expect(await fixture.enable.requests.count == 1)
        client.onAccess = nil
        let background = try await fixture.bank.backgroundBankSyncApply(budgetID: "group-1")
        #expect(background.insertedTransactionIDsByAccount["savings"]?.count == 1)
        #expect(accounts.syncState(for: savings, wallet: wallet.cachedLinks(budgetID: "group-1")) == .healthy)
        #expect(await fixture.simple.transactionsRequests.count == 1)

        client.error = .cancelled
        await model.syncAll()
        #expect(model.phase == .ready && model.resultLines.map(\.id) == remoteIDs)
        #expect(model.lastRun?.summary == "Everything already matches.")
        client.error = nil

        // The first Wallet attempt finishes before the final link is interrupted.
        client.fields[1].status = .booked
        fixture.store.seams.walletImportBeforeCommitHook = { _ in withUnsafeCurrentTask { $0?.cancel() } }
        await model.syncAll()
        #expect(model.phase == .ready && model.canSyncAll)
        #expect(model.resultLines.map(\.id) == remoteIDs + ["wallet-\(fixture.link.id)"])
        let stopped = """
            Everything already matches.
            Apple Wallet · Sync stopped after 1 of 2 accounts. Everything already matches.
            """
        #expect(model.lastRun?.summary == stopped)
        #expect(try await fixture.bank.bankSyncLastRun(budgetID: "group-1")?.summary == stopped)

        fixture.store.seams.walletImportBeforeCommitHook = { [weak store = fixture.store, budget = fixture.budget] _ in
            guard let store else { return }
            store.closeOpenBudget()
            do {
                #expect(try await store.openCachedBudget(budget))
                store.openedServerURLString = "https://sync.example"
            } catch { Issue.record(error) }
        }
        await model.syncAll()
        #expect(model.phase == .applying && !model.canSyncAll)
        #expect(model.resultLines.map(\.id) == remoteIDs)
        #expect(model.lastRun?.summary.contains("Wallet") == false)
        #expect(wallet.cachedLinks(budgetID: "group-1") == nil)
        await fixture.store.budgetLaunch.warmLaunchCaches(budgetID: "group-1")
        #expect(accounts.syncState(for: savings, wallet: wallet.cachedLinks(budgetID: "group-1")) == .healthy)
        let replacement = fixture.model()
        await replacement.load()
        #expect(replacement.canSyncAll && replacement.resultLines.isEmpty)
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
        #expect(fixture.client.queries.map(\.0) == [link.source.id, fixture.card.source.id])

        // A new opening can import the same link before the retired attempt unwinds.
        fixture.addPendingCardPurchase()
        fixture.client.fields[1].status = .booked
        let card = fixture.card
        fixture.store.seams.walletImportBeforeCommitHook = { [weak store = fixture.store, budget = fixture.budget] _ in
            guard let store else { return }
            store.seams.walletImportBeforeCommitHook = nil
            store.closeOpenBudget()
            do {
                try #require(try await store.openCachedBudget(budget))
                store.openedServerURLString = "https://sync.example"
                let fresh = try await wallet.sync(card, budgetID: "group-1")
                #expect(fresh.insertedCount == 1)
            } catch { Issue.record(error) }
        }
        await #expect(throws: CancellationError.self) {
            _ = try await wallet.sync(card, budgetID: "group-1")
        }
    }
}
