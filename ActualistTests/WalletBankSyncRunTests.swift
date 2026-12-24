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
        #expect(saved.summary == "2 of 3 accounts synced\n1 added · 1 needs attention")
        #expect(!saved.summary.contains("Nothing was saved"))
        guard !background else { return }
        #expect(model.failureMessage == "Bank Sync found transactions it could not read.")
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
        #expect(model.canSyncAll && model.canEnableBackgroundSync && model.connections.text == "Apple Wallet")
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
        #expect(model.phase == .ready && model.lastRun?.summary == "2 accounts synced\nNo changes")
        #expect(fixture.store.cacheCoherence.revision(of: [.walletLinks], budgetID: "group-1") != revision)
        #expect(wallet.linkRevision == membership)
        #expect(accounts.syncState(for: savings, wallet: wallet.cachedLinks(budgetID: "group-1")) == .healthy)
        let cardID = "wallet-\(fixture.card.id)"
        #expect(model.resultLines.isEmpty)
        model.updatePrivacyMode(true)
        let sampleNames = ["savings", "card"].map { PrivacyDisplay.sampleName(for: .account, id: $0) }
        #expect(model.displayedAccounts.filter { $0.walletRow != nil }.map(\.name) == sampleNames)
        #expect(model.linkedAccountDisplayName(for: initial) != initial.walletRow?.link.source.name)
        model.selectAccount(initial.id)
        await model.unlinkSelected()
        #expect(model.selectedAccountID == initial.id && model.canSyncAll)
        model.dismissAccountSheet()
        model.updatePrivacyMode(false)
        #expect(model.resultLines.isEmpty)
        let synced = try #require(model.displayedAccounts.first { $0.id == initial.id })
        #expect(synced.subtitle == "Apple Wallet · Synced just now")
        #expect(synced.statusColorKind == .healthy && synced.canUnlink)
        #expect(fixture.client.queries.count == 4 && !fixture.client.requests.contains(true))
        fixture.addPendingCardPurchase()
        fixture.client.currentBalance = -1_000
        await model.syncAll()
        #expect(model.resultLines.map(\.id) == [cardID])
        #expect(model.resultLines.first?.addedCount == 1)
        #expect(model.lastRun?.summary == "2 accounts synced\n1 added · 1 opening balance added")
        let opening = try #require(model.resultLines.first?.openingBalanceText)
        model.updatePrivacyMode(true)
        #expect(model.resultLines.first?.accountName == sampleNames[1])
        #expect(model.resultLines.first?.openingBalanceText != opening)
        model.updatePrivacyMode(false)
        #expect(model.resultLines.first?.openingBalanceText == opening)
        fixture.client.fields[1].status = .booked
        await model.syncAll()
        #expect(model.resultLines.map(\.id) == [cardID])
        #expect(model.resultLines.first?.addedCount == 0 && model.resultLines.first?.updatedCount == 1)
        #expect(model.lastRun?.summary == "2 accounts synced\n1 updated")
        #expect(await fixture.simple.transactionsRequests.isEmpty)
        await #expect(throws: WalletAccessError.destinationChanged) {
            try await fixture.bank.linkBankAccount(
                "savings", to: LocalFirstActualStoreTests().remoteAccount(), budgetID: "group-1"
            )
        }
    }

    @Test(arguments: ["unchanged", "added", "updated", "opening", "unreadable", "not saved", "skipped", "wallet"])
    func changesOnlyShowInformationMissingFromAccounts(scenario: String) throws {
        let privacy = BankSyncPrivacyProjection(isEnabled: false, currency: .usd)
        let names = ["savings": "Savings"]
        if scenario == "wallet" {
            let outcome = WalletBankSyncRun.Outcome(linkID: UUID(), accountID: "savings", result: .failure(.denied))
            let line = outcome.resultSource(accountNames: names).line(privacy, accounts: [])
            #expect(line?.statusHintText == WalletAccessError.denied.errorDescription)
            return
        }
        let status: ActualBankSyncDurableStatus = scenario == "skipped" ? .reauthRequired : .ok
        let source = BankSyncLinkEligibility.enableBankingSource
        let row = BankSyncAccountStatusRow(
            id: "savings", name: "Savings", isLinked: true, syncSource: source, remoteAccountID: "eb",
            lastSyncEpochMilliseconds: nil, durableStatus: status.rawValue
        ).toLine(lastRunFailure: nil)
        let plan = BankSyncReview.AccountPlan(
            link: .init(storageID: "test", accountID: row.id, remoteAccountID: "eb", syncSource: source),
            durableStatus: status, inserts: [], updates: [], matchDetails: [], unchangedCount: 4,
            problems: scenario == "unreadable" ? [.invalidCustomMapping] : [],
            openingBalance: nil, balanceDisposition: .preserve, generation: UUID()
        )
        let saved = BankSyncReview.ApplyResult(
            insertedCount: scenario == "added" ? 2 : 0, updatedCount: scenario == "updated" ? 1 : 0,
            openingBalanceMinorUnits: scenario == "opening" ? 100 : nil, insertedTransactionIDsByAccount: [:]
        )
        let result = plan.resultSource(accountNames: names, applied: ["unreadable", "not saved"].contains(scenario) ? nil : saved)
        let line = result.line(privacy, accounts: [row])
        switch scenario {
        case "unchanged": #expect(line == nil)
        case "added": #expect(line?.addedText == "2 added")
        case "updated": #expect(line?.updatedText == "1 updated")
        case "opening": #expect(line?.openingBalanceText != nil && line?.addedText == nil)
        case "unreadable": #expect(line?.problemCount == 1)
        case "not saved": #expect(line?.statusText == "Not saved")
        default:
            #expect(line == nil)
            #expect(result.line(privacy, accounts: [])?.statusText == "Skipped · Reconnect in Actual web app")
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
        #expect(model.resultLines.map(\.id) == [account == "savings" ? "wallet-\(fixture.link.id)" : account])
        #expect(model.resultLines.map(\.accountName) == [name])
        let provider = account == "savings" ? "Apple Wallet" : account == "checking" ? "SimpleFIN" : "Enable Banking"
        #expect(saved.summary.hasPrefix("\(name) · \(provider) · "))
        #expect(BankSyncCopy.lastRunCaption(saved, now: saved.finishedAt) == "just now")
        let diagnostic = try #require(await fixture.store.bankSync.bankSyncDiagnosticSnapshot())
        #expect(diagnostic.lastRun?.summary == "" && diagnostic.lastRun?.tally == nil)
        #expect(message?.hasPrefix("\(name) synced\n") == true)
        let revisit = fixture.model()
        revisit.updatePrivacyMode(true)
        await revisit.load()
        let sample = PrivacyDisplay.sampleName(for: .account, id: account)
        #expect(revisit.lastRunSummary?.headline == "\(sample) synced")
        revisit.updatePrivacyMode(false)
        #expect(revisit.lastRunSummary?.text == message)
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
        #expect(skipped.addedCount == 0 && skipped.updatedCount == 0)
        let saved = try #require(model.resultLines.last)
        #expect(saved.addedCount == 1 && saved.statusText == nil && saved.statusHintText == nil)
        #expect(model.resultLines.map(\.addedCount) == [1, 0, 1, 0, 1])
        #expect(model.resultLines.map(\.updatedCount) == [0, 0, 0, 0, 0])
        #expect(model.resultLines.compactMap(\.openingBalanceText).count == 1)
        #expect(model.lastRun?.summary == "4 of 5 accounts synced\n3 added · 1 opening balance added · 1 needs attention")
        #expect(model.connections.text == "SimpleFIN, Enable Banking, Apple Wallet")
        #expect(await fixture.simple.transactionsRequests.count == 1)
        #expect(await fixture.enable.requests.count == 1)
        client.onAccess = nil
        let background = try await fixture.bank.backgroundBankSyncApply(budgetID: "group-1")
        #expect(background.insertedTransactionIDsByAccount["savings"]?.count == 1)
        #expect(accounts.syncState(for: savings, wallet: wallet.cachedLinks(budgetID: "group-1")) == .healthy)
        #expect(await fixture.simple.transactionsRequests.count == 1)

        client.error = .cancelled
        await model.syncAll()
        #expect(model.phase == .ready && model.resultLines.isEmpty)
        #expect(model.lastRun?.summary == "3 accounts synced\nNo changes")
        client.error = nil

        // The first Wallet attempt finishes before the final link is interrupted.
        client.fields[1].status = .booked
        fixture.store.seams.walletImportBeforeCommitHook = { _ in withUnsafeCurrentTask { $0?.cancel() } }
        await model.syncAll()
        #expect(model.phase == .ready && model.canSyncAll)
        #expect(model.resultLines.isEmpty)
        let stopped = "Stopped after 4 of 5 accounts\nNo changes"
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
        #expect(model.resultLines.isEmpty)
        #expect(model.lastRun?.summary.contains("Wallet") == false)
        #expect(wallet.cachedLinks(budgetID: "group-1") == nil)
        await fixture.store.budgetLaunch.warmLaunchCaches(budgetID: "group-1")
        #expect(accounts.syncState(for: savings, wallet: wallet.cachedLinks(budgetID: "group-1")) == .healthy)
        let replacement = fixture.model()
        await replacement.load()
        #expect(replacement.canSyncAll && replacement.resultLines.isEmpty)
    }

    // The server oracle has no concurrent foreground result or device-local Wallet step.
    @Test(arguments: [false, true])
    func pacedWalletRunOwnsItsCountsAcrossAnAccountSync(previousFailure: Bool) async throws {
        let fixture = try await Fixture(mixed: true, unreadable: true)
        let database = try fixture.store.requireDatabase(for: "group-1")
        try await BankSyncRunSQL.saveSimpleFINBackgroundAttempt(Date(), in: database)
        if previousFailure {
            try await fixture.bank.recordBankSyncLastRun(.init(
                finishedAt: Date(), trigger: .background, summary: "Previous failure", failure: .serverDown
            ), budgetID: "group-1")
        }
        let entered = TestLatch()
        let resume = TestLatch()
        fixture.store.seams.walletImportBeforeCommitHook = { _ in
            entered.trip()
            await resume.wait()
        }
        let background = Task { try await fixture.bank.backgroundBankSyncApply(budgetID: "group-1") }
        defer { resume.trip() }
        try #require(await entered.wait(onTimeout: { resume.trip() }))
        #expect(await fixture.simple.transactionsRequests.isEmpty)
        let model = fixture.model()
        try #require(await model.prepareAccount("checking"))
        let message = await model.syncAccount("checking")
        #expect(message?.hasPrefix("Checking didn’t sync") == true)
        #expect(try await fixture.bank.bankSyncLastRun(budgetID: "group-1")?.trigger == .account)
        resume.trip()
        #expect(try await background.value.accountCount == 2)
        let saved = try #require(try await fixture.bank.bankSyncLastRun(budgetID: "group-1"))
        let note = previousFailure ? " · SimpleFIN accounts were not synced." : ""
        #expect(saved.trigger == .background && saved.tally?.account == nil)
        #expect(saved.summary == "2 accounts synced\n1 added" + note)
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
