import Foundation
import GRDB
import Testing
@testable import Actualist

extension BankSyncViewModel {
    /// Integration tests exercise the same workflow injection as the screen.
    convenience init(store: LocalFirstActualStore, budgetID: String, currency: BudgetCurrency) {
        self.init(
            bankSync: store.bankSync,
            runs: store.bankSyncPlans,
            simpleFIN: store.simpleFIN,
            enableBanking: store.enableBanking,
            budgetID: budgetID,
            currency: currency
        )
    }
}

/// One-tap Bank Sync through the real local store and synthetic providers.
extension LocalFirstActualStoreTests {
    @MainActor
    private func makeViewModel(
        transport: StubSimpleFINTransport,
        linkSavings: Bool,
        additionalFixtureSQL: String = ""
    ) async throws -> (BankSyncViewModel, OpenedWritableStoreBundle) {
        let bundle = try await makeBankSyncStore(
            transport: transport,
            additionalFixtureSQL: additionalFixtureSQL
        )
        if linkSavings {
            try await bundle.store.bankSync.linkBankAccount("savings", to: SimpleFINRemoteAccount(
                accountID: "sfin-1",
                name: "Checking",
                balance: "100.00",
                currency: "USD",
                institution: "Chase",
                orgName: "Chase",
                orgDomain: "chase.example",
                orgID: "org-1"
            ), budgetID: "group-1")
        }
        let model = BankSyncViewModel(
            store: bundle.store,
            budgetID: "group-1",
            currency: .usd
        )
        await model.load()
        return (model, bundle)
    }

    private func stubbedTransport(
        transactions: [BankSyncRemoteTransaction],
        remoteAccounts: [SimpleFINRemoteAccount] = []
    ) -> StubSimpleFINTransport {
        StubSimpleFINTransport(
            remoteAccounts: remoteAccounts,
            response: SimpleFINTransactionsResponse(
                downloads: [
                    "sfin-1": BankSyncAccountDownload(
                        transactions: transactions,
                        startingBalance: nil,
                        errorType: nil,
                        errorCode: nil
                    )
                ],
                errorType: nil,
                errorCode: nil
            )
        )
    }

    @MainActor
    @Test func bankCancellationLeavesLoadsAndDownloadsRetryable() async throws {
        let transport = StubSimpleFINTransport(accountsFailure: .transport(.cancelled))
        let (model, bundle) = try await makeViewModel(transport: transport, linkSavings: true)
        await model.ensureRemoteAccounts()
        #expect(model.remoteAccountsStatus == .idle)
        await transport.setFailure(.transport(.cancelled))
        await model.syncAll()
        #expect(model.phase == .ready)
        #expect(model.resultLines.isEmpty)
        #expect(model.canSyncAll)
        try bundle.keychain.saveSimpleFINAccessURL("https://test:test@bridge.example/user")
        do {
            _ = try await bundle.store.simpleFIN.provider(budgetID: "group-1")
            Issue.record("Cancellation must not fall back to the device provider")
        } catch { #expect(error.isCancellation) }
    }

    @MainActor
    @Test(arguments: [BankSyncLastRun.Trigger.account, .manual, .background])
    func legacySummaryPrivacy(trigger: BankSyncLastRun.Trigger) {
        let text = trigger == .account ? "Orchid · SimpleFIN · West · Added 1 transaction" : "Added 1 transaction"
        let run = BankSyncLastRun(finishedAt: Date(), trigger: trigger, summary: text)
        let masked = BankSyncPrivacyProjection(isEnabled: true, currency: .usd)
        let visible = BankSyncPrivacyProjection(isEnabled: false, currency: .usd)
        let projected = masked.summary(run)
        let original = visible.summary(run)
        #expect(projected?.text == (trigger == .account ? nil : text))
        #expect(original?.text == text)
    }

    @MainActor
    @Test func loadShowsLinkedAndUnlinkedRowsWithServerSupport() async throws {
        let transport = stubbedTransport(
            transactions: [],
            remoteAccounts: [SimpleFINRemoteAccount(
                accountID: "sfin-1",
                name: "Checking",
                balance: "1.00",
                currency: "USD",
                institution: nil,
                orgName: "Friendly Bank",
                orgDomain: "chase.example",
                orgID: nil
            )]
        )
        let (model, bundle) = try await makeViewModel(transport: transport, linkSavings: true)
        defer { withExtendedLifetime(bundle) {} }

        #expect(model.phase == .ready)
        #expect(model.serverSupport == .configured)
        #expect(model.remoteAccountsStatus == .idle)
        let savings = try #require(model.accountLines.first { $0.id == "savings" })
        #expect(savings.isLinked)
        #expect(savings.isSyncable)
        #expect(savings.remoteAccountID == "sfin-1")
        #expect(savings.lastSyncText == "Never synced") // link never sets last_sync
        let credit = try #require(model.accountLines.first { $0.id == "credit" })
        #expect(!credit.isLinked)
        #expect(!credit.isSyncable)
        #expect(credit.lastSyncText == "Not linked")
        #expect(credit.statusColorKind == .none)

        await model.ensureRemoteAccounts()
        #expect(model.remoteAccountsStatus == .ready)
        #expect(model.linkedAccountDisplayName(for: savings) == "Checking")
        #expect(model.linkableRemoteAccounts.isEmpty) // the only remote is linked
        let remote = try #require(model.remoteAccounts.first)
        #expect(model.institutionDisplayName(remote) == "Friendly Bank")
        model.updatePrivacyMode(true)
        #expect(model.institutionDisplayName(remote) == PrivacyDisplay.sampleName(for: .payee, id: "Friendly Bank"))
    }

    @MainActor
    @Test func syncAllAppliesAndFinishesWithoutConfirmation() async throws {
        let transport = stubbedTransport(transactions: [
            BankSyncRemoteTransaction(
                id: "d1",
                dateUnixSeconds: 1_782_974_400,
                amount: "-10.00",
                currency: "USD",
                payeeName: "Coffee Shop",
                notes: "latte",
                booked: true,
                accountID: "sfin-1"
            )
        ])
        let (model, bundle) = try await makeViewModel(transport: transport, linkSavings: true)

        let savings = try #require(model.accountLines.first { $0.id == "savings" })
        #expect(model.linkedAccountDisplayName(for: savings) == "Savings")
        #expect(model.canSyncAll)
        await model.syncAll()
        let line = try #require(model.resultLines.first)
        #expect(line.accountName == "Savings")
        #expect(line.addedCount == 1)
        #expect(line.updatedCount == 0)

        #expect(model.phase == .ready)
        #expect(model.lastRun?.summary.contains("1 added") == true)

        // The write really happened.
        let messages = try storedCRDTMessages(at: try bundle.fileManager.databaseURL(fileID: "file-1"))
        #expect(messages.contains {
            $0.dataset == "transactions" && $0.column == "financial_id" && $0.serializedValue == "S:d1"
        })
    }

    @MainActor
    @Test func matchedReviewDisclosesEveryPlannedFieldWrite() async throws {
        let transport = stubbedTransport(transactions: [
            BankSyncRemoteTransaction(
                id: "bank-match",
                dateUnixSeconds: 1_782_993_600,
                amount: "-10.00",
                currency: "USD",
                payeeName: "Coffee Shop",
                notes: "bank memo",
                booked: true,
                accountID: "sfin-1"
            )
        ])
        let (model, bundle) = try await makeViewModel(
            transport: transport,
            linkSavings: true,
            additionalFixtureSQL: """
                INSERT INTO transactions
                    (id, acct, date, amount, category, tombstone, parent_id, is_parent,
                     description, notes, cleared)
                VALUES
                    ('local-match', 'savings', 20260702, -1000, 'groceries', 0, NULL, 0,
                     'coffee', '', 0);
                """
        )

        await model.syncAll()

        let line = try #require(model.resultLines.first)
        #expect(line.updatedCount == 1)
        let match = try #require(line.matchLines.first)
        #expect(match.title == "Coffee Shop")
        #expect(match.dateText == ActualDateDisplay.mediumDay("2026-07-02"))
        #expect(match.changes == [
            "Link to bank import",
            "Bank payee: None → “Coffee Shop”",
            "Notes: None → “bank memo”",
            "Cleared: No → Yes"
        ])

        let messages = try storedCRDTMessages(
            at: try bundle.fileManager.databaseURL(fileID: "file-1")
        ).filter { $0.dataset == "transactions" && $0.row == "local-match" }
        #expect(Set(messages.map { "\($0.column)=\($0.serializedValue)" }) == [
            "financial_id=S:bank-match",
            "imported_description=S:Coffee Shop",
            "notes=S:bank memo",
            "cleared=N:1"
        ])
    }

    @MainActor
    @Test func repeatingSyncAllIsIdempotent() async throws {
        let transport = stubbedTransport(transactions: [
            BankSyncRemoteTransaction(
                id: "d1",
                dateUnixSeconds: 1_782_974_400,
                amount: "-10.00",
                currency: "USD",
                payeeName: "Coffee Shop",
                notes: nil,
                booked: true,
                accountID: "sfin-1"
            )
        ])
        let (model, bundle) = try await makeViewModel(transport: transport, linkSavings: true)

        await model.syncAll()
        #expect(model.lastRun?.summary == "1 account synced\n1 added")
        await model.syncAll()
        #expect(model.phase == .ready)
        #expect(model.lastRun?.summary == "1 account synced\nNo changes")

        let messages = try storedCRDTMessages(at: try bundle.fileManager.databaseURL(fileID: "file-1"))
        #expect(messages.filter { $0.dataset == "transactions" && $0.column == "financial_id" }.count == 1)
    }

    @MainActor
    @Test func normalizationProblemsBlockOneTapApplyAndRemainVisible() async throws {
        let transport = stubbedTransport(transactions: [
            BankSyncRemoteTransaction(
                id: "bad-amount",
                dateUnixSeconds: 1_782_974_400,
                amount: nil,
                currency: "USD",
                payeeName: "Unreadable",
                notes: nil,
                booked: true,
                accountID: "sfin-1"
            )
        ])
        let (model, bundle) = try await makeViewModel(transport: transport, linkSavings: true)

        await model.syncAll()
        guard case .failed = model.phase else { Issue.record("Expected blocked run"); return }
        #expect(model.resultLines.first?.problemCount == 1)
        #expect(model.resultLines.first?.problemSummary == "1× Unreadable amount")
        #expect(model.resultLines.first?.addedCount == 0)
        #expect(model.accountLines.first { $0.id == "savings" }?.statusText == "Failed")
        #expect(model.canSyncAll)
        let messages = try storedCRDTMessages(at: bundle.fileManager.databaseURL(fileID: "file-1"))
        #expect(!messages.contains { $0.dataset == "transactions" })
    }

    @MainActor
    @Test func backgroundSyncCopyReflectsServerCapability() {
        #expect(BankSyncCopy.backgroundSyncFooter(
            support: nil,
            phase: .loading,
            isDemoMode: false
        ) == "Checking your server…")
        #expect(BankSyncCopy.backgroundSyncFooter(
            support: .unsupported,
            phase: .ready,
            isDemoMode: false
        ) == "Works when SimpleFIN or Enable Banking is set up on your Actual server, or a SimpleFIN key is saved on this device.")
        #expect(BankSyncCopy.backgroundSyncFooter(
            support: .configured,
            phase: .ready,
            isDemoMode: false
        ) == "After a background sync, Actualist downloads transactions from this budget’s linked bank accounts. SimpleFIN accounts download at most every 4 hours. You will not get a notification.")
        #expect(BankSyncCopy.backgroundSyncFooter(
            support: .notConfigured,
            hasDeviceKey: true,
            phase: .ready,
            isDemoMode: false
        ) == "After a background sync, Actualist downloads transactions from this budget’s linked bank accounts. SimpleFIN uses the key saved on this device, at most every 4 hours. You will not get a notification.")
    }

    @MainActor
    @Test func loadEnablesSyncAllWithoutFetchingRemoteAccounts() async throws {
        let transport = stubbedTransport(
            transactions: [],
            remoteAccounts: [SimpleFINRemoteAccount(
                accountID: "sfin-1",
                name: "Checking",
                balance: "1.00",
                currency: "USD",
                institution: nil,
                orgName: "Friendly Bank",
                orgDomain: "chase.example",
                orgID: nil
            )]
        )
        let (model, bundle) = try await makeViewModel(transport: transport, linkSavings: true)
        defer { withExtendedLifetime(bundle) {} }

        #expect(model.phase == .ready)
        #expect(model.canSyncAll)
        #expect(model.remoteAccountsStatus == .idle)
        #expect(await transport.statusRequests == 1)
        #expect(await transport.accountsRequests == 0)

        await model.ensureRemoteAccounts()
        #expect(model.remoteAccountsStatus == .ready)
        #expect(await transport.statusRequests == 1)
        #expect(await transport.accountsRequests == 1)
    }

    @MainActor
    @Test func cachedSupportKeepsSyncEnabledWhenRefreshFails() async throws {
        let transport = stubbedTransport(transactions: [])
        let (model, bundle) = try await makeViewModel(transport: transport, linkSavings: true)
        defer { withExtendedLifetime(bundle) {} }
        #expect(model.canSyncAll)
        #expect(model.serverSupport == .configured)

        await transport.setFailure(.transport(URLError.Code.timedOut))
        await model.load()

        #expect(model.phase == .ready)
        #expect(model.canSyncAll)
        #expect(model.serverSupport == .configured)
    }

    @MainActor
    @Test func remoteAccountFailureIsNotPresentedAsAnEmptyList() async throws {
        let transport = StubSimpleFINTransport(
            accountsFailure: ActualAPIError.decoding
        )
        let bundle = try await makeBankSyncStore(transport: transport)
        let model = BankSyncViewModel(store: bundle.store, budgetID: "group-1", currency: .usd)

        await model.load()
        #expect(model.phase == .ready)
        #expect(model.remoteAccountsStatus == .idle)

        await model.ensureRemoteAccounts()
        guard case .failed(let message) = model.remoteAccountsStatus else {
            Issue.record("expected account metadata failure, got \(model.remoteAccountsStatus)")
            return
        }
        #expect(message == "Actualist could not understand the server's reply. Try again later.")
        #expect(model.phase == .ready)
        #expect(model.linkableRemoteAccounts.isEmpty)
    }

    @MainActor
    @Test func staleRemoteAccountsResultIsIgnoredAfterAReload() async throws {
        let transport = stubbedTransport(
            transactions: [],
            remoteAccounts: [SimpleFINRemoteAccount(
                accountID: "sfin-2", name: "Brokerage", balance: "1.00", currency: "USD",
                institution: nil, orgName: "Friendly Bank", orgDomain: "bank.example", orgID: nil
            )]
        )
        let (model, bundle) = try await makeViewModel(transport: transport, linkSavings: true)
        defer { withExtendedLifetime(bundle) {} }
        let gate = TestLatch()
        await transport.setAccountsGate(gate)
        let task = Task { await model.ensureRemoteAccounts() }
        defer { task.cancel(); gate.trip() }
        await transport.accountsEntered.wait()
        #expect(model.remoteAccountsStatus == .loading)

        await model.load()
        gate.trip()
        await task.value

        // The obsolete fetch has completed; a reload already owns this state.
        #expect(model.remoteAccountsStatus == .idle)
        #expect(model.remoteAccounts.isEmpty)
    }

    @MainActor
    @Test(.timeLimit(.minutes(1))) func supersededRemoteAccountsLoadDoesNotStayLoading() async throws {
        let transport = stubbedTransport(
            transactions: [],
            remoteAccounts: [SimpleFINRemoteAccount(
                accountID: "sfin-2", name: "Brokerage", balance: "1.00", currency: "USD",
                institution: nil, orgName: "Friendly Bank", orgDomain: "bank.example", orgID: nil
            )]
        )
        let (model, bundle) = try await makeViewModel(transport: transport, linkSavings: true)
        defer { withExtendedLifetime(bundle) {} }
        let gate = TestLatch()
        await transport.setAccountsGate(gate)
        let task = Task { await model.ensureRemoteAccounts() }
        defer { task.cancel(); gate.trip() }
        #expect(await transport.accountsEntered.wait(timeout: TestWait.defaultTimeout) { gate.trip() })
        #expect(model.remoteAccountsStatus == .loading)

        // Sync All supersedes the load generation without touching the status.
        // Sync All reads the remote accounts too, so the gate is released
        // first; tripping only schedules the parked load, and `syncAll` bumps
        // the generation synchronously before any suspension.
        gate.trip()
        await model.syncAll()
        await task.value

        #expect(model.remoteAccountsStatus == .idle)
    }

    @MainActor
    @Test(.timeLimit(.minutes(1))) func doubleLinkIssuesOneWrite() async throws {
        let remote = SimpleFINRemoteAccount(
            accountID: "sfin-1", name: "Checking", balance: "100.00", currency: "USD",
            institution: nil, orgName: "Chase", orgDomain: "chase.example", orgID: nil
        )
        let single = try await makeViewModel(transport: stubbedTransport(transactions: []), linkSavings: false)
        single.0.selectAccount("savings")
        let singleBefore = try await outboxCount(single.1)
        single.0.updatePrivacyMode(true)
        await single.0.link(selectedRemote: remote)
        #expect(try await outboxCount(single.1) == singleBefore)
        single.0.updatePrivacyMode(false)
        await single.0.link(selectedRemote: remote)
        let singleDelta = try await outboxCount(single.1) - singleBefore
        single.0.selectAccount("savings")
        single.0.updatePrivacyMode(true)
        await single.0.unlinkSelected()
        #expect(try await outboxCount(single.1) - singleBefore == singleDelta)

        let (model, bundle) = try await makeViewModel(transport: stubbedTransport(transactions: []), linkSavings: false)
        model.selectAccount("savings")
        let before = try await outboxCount(bundle)
        async let first: Void = model.link(selectedRemote: remote)
        async let second: Void = model.link(selectedRemote: remote)
        _ = await (first, second)

        #expect(singleDelta > 0)
        #expect(try await outboxCount(bundle) - before == singleDelta)
    }

    private func outboxCount(_ bundle: OpenedWritableStoreBundle) async throws -> Int {
        let url = try bundle.fileManager.databaseURL(fileID: "file-1")
        let queue = try DatabaseQueue(path: url.path)
        return try await queue.read { db in
            guard try db.tableExists("actualist_outbox") else { return 0 }
            return try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM actualist_outbox") ?? 0
        }
    }

    @MainActor
    @Test func noLinkedAccountsDoesNotStartDownload() async throws {
        let transport = stubbedTransport(transactions: [])
        let (model, bundle) = try await makeViewModel(transport: transport, linkSavings: false)
        defer { withExtendedLifetime(bundle) {} }

        #expect(!model.canSyncAll)
        await model.syncAll()
        #expect(model.phase == .ready)
        #expect(model.lastRun?.summary == nil)
        #expect(await transport.transactionsRequests.isEmpty)
    }
}

// MARK: - Phase 5/6 follow-up: device key survives a failed server probe

extension LocalFirstActualStoreTests {
    @MainActor
    @Test func failedServerProbeStillSurfacesStoredDeviceKey() async throws {
        let transport = StubSimpleFINTransport(failure: ActualAPIError.transport(URLError.Code.timedOut))
        let bundle = try await makeBankSyncStore(transport: transport)
        // A claimed device token exists, but the server probe throws.
        try bundle.keychain.saveSimpleFINAccessURL("https://user:secret@bridge.example/user")

        let model = BankSyncViewModel(store: bundle.store, budgetID: "group-1", currency: .usd)
        await model.load()

        #expect(model.phase == .ready)
        #expect(model.hasDeviceKey)
        #expect(model.canLinkAccounts)
        // The device-token provider text is shown, not "Not connected".
        #expect(BankSyncCopy.connections(support: model.serverSupport, hasDeviceKey: model.hasDeviceKey, isDemoMode: false).text
            == "SimpleFIN")
    }

    /// Sync All would not fall back to the key after this answer, so the screen reports it.
    @MainActor
    @Test func aServerErrorWithADeviceKeyIsReportedInsteadOfOfferingSync() async throws {
        let bundle = try await makeBankSyncStore(transport: StubSimpleFINTransport(failure: .httpStatus(500)))
        try bundle.keychain.saveSimpleFINAccessURL("https://user:secret@bridge.example/user")

        let model = BankSyncViewModel(store: bundle.store, budgetID: "group-1", currency: .usd)
        await model.load()

        guard case .failed = model.phase else {
            Issue.record("Expected the server error, got \(model.phase)")
            return
        }
        #expect(model.hasDeviceKey)
    }

    @MainActor
    @Test func aDeviceKeyAloneAllowsBackgroundSync() async throws {
        let bundle = try await makeBankSyncStore(transport: StubSimpleFINTransport(support: .notConfigured))
        try bundle.keychain.saveSimpleFINAccessURL("https://user:secret@bridge.example.com/simplefin")

        let model = BankSyncViewModel(store: bundle.store, budgetID: "group-1", currency: .usd)
        await model.load()

        #expect(model.canEnableBackgroundSync)
    }

    @Test func lastRunCaptionNamesTheTriggerAndAge() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let manual = BankSyncLastRun(finishedAt: now.addingTimeInterval(-10), trigger: .manual, summary: "")
        let background = BankSyncLastRun(
            finishedAt: now.addingTimeInterval(-3 * 3_600),
            trigger: .background,
            summary: ""
        )
        #expect(BankSyncCopy.lastRunCaption(manual, now: now) == "Sync All · just now")
        #expect(BankSyncCopy.lastRunCaption(background, now: now) == "Background sync · 3h ago")
    }
}
