import Foundation
import Testing
@testable import Actualist

/// The background bank-sync step with Enable Banking accounts: the account
/// filter, the `/enablebanking/status` probe, the time budget, and a SimpleFIN
/// failure beside Enable Banking accounts.
@MainActor
struct EnableBankingBackgroundApplyTests {
    private let support = LocalFirstActualStoreTests()
    private typealias StubSimpleFINTransport = LocalFirstActualStoreTests.StubSimpleFINTransport
    private typealias StubEnableBankingTransport = EnableBankingTestSupport.StubTransport

    private func simpleFIN(response: SimpleFINTransactionsResponse? = nil, support status: BankSyncServerSupport = .configured) -> StubSimpleFINTransport {
        StubSimpleFINTransport(
            support: status,
            remoteAccounts: [support.remoteAccount(balance: "0.00")],
            response: response
        )
    }

    private func simpleFINDownload() -> SimpleFINTransactionsResponse {
        SimpleFINTransactionsResponse(
            downloads: ["sfin-1": BankSyncAccountDownload(
                transactions: [support.remoteTransaction(id: "sf-1", amount: "-10.00", dayID: "20261001", payeeName: "Coffee Shop")],
                startingBalance: nil, errorType: nil, errorCode: nil
            )],
            errorType: nil, errorCode: nil
        )
    }

    private func store(
        simpleFIN: StubSimpleFINTransport,
        enableBanking: StubEnableBankingTransport,
        linkSimpleFIN: Bool = true,
        additionalFixtureSQL: String = ""
    ) async throws -> LocalFirstActualStore {
        let bundle = try await EnableBankingTestSupport.makeStore(
            support: support, simpleFIN: simpleFIN, enableBanking: enableBanking,
            additionalFixtureSQL: additionalFixtureSQL
        )
        if linkSimpleFIN {
            try await bundle.store.bankSync.linkBankAccount("savings", to: support.remoteAccount(), budgetID: "group-1")
        }
        try await EnableBankingTestSupport.link(bundle.store, accountID: "credit", remoteAccountID: "eb-acct-checking", bankName: nil)
        return bundle.store
    }

    // Oracle gap: the server and matching replays do not run a background wake through AppState.
    @Test func backgroundRefreshImportsSandboxDownloadOnceAcrossTwoWakes() async throws {
        let download = try EnableBankingTestSupport.download("sandbox-mock-aspsp")
        let bank = StubEnableBankingTransport(["eb-acct-checking": .success(download)])
        let sync = RecordingSyncTransport()
        let bundle = try await support.makeOpenedWritableStoreBundle(
            syncTransportFactory: { _ in sync },
            enableBankingTransportFactory: { _ in bank },
            additionalFixtureSQL: LocalFirstActualStoreTests.bankSyncColumnsSQL
        )
        try bundle.keychain.saveActualSyncToken("test-sync-token")
        try await EnableBankingTestSupport.link(
            bundle.store, accountID: "credit", remoteAccountID: "eb-acct-checking", bankName: "Mock ASPSP"
        )
        bundle.store.reset()
        let state = try support.makeAppState(for: bundle)
        #expect(bundle.store.openedServerURLString == nil)
        state.settings.simplefinBackgroundSyncEnabled = true
        state.settings.backgroundTransactionRefreshEnabled = false

        var firstIDs: Set<String> = []
        for wake in 1...2 {
            let success = await state.performBackgroundTransactionRefresh()
            let details = try #require(state.settings.backgroundRefreshDebug.recentRuns.first?.diagnosticDetails)
            #expect(success)
            #expect(bundle.store.openedServerURLString == state.settings.localFirstServerURLString)
            #expect(details.bankOutcome == .succeeded)
            #expect(details.bankAccountCount == 1)
            #expect(await bank.statusRequests == wake)
            #expect(await bank.requests.count == wake)
            #expect(try await EnableBankingTestSupport.storedStatus(bundle.store, accountID: "credit") == "ok")

            let database = try bundle.store.requireDatabase(for: "group-1")
            let rows = try await BankSyncMatchSQL.bankSyncExistingRows(
                accountID: "credit", window: 0...99_999_999, in: database
            )
            #expect(rows.compactMap(\.financialID).sorted() == download.transactions.compactMap(\.id).sorted())
            let ids = Set(rows.map(\.id))
            if wake == 1 {
                firstIDs = ids
                #expect(details.bankInsertedCount == rows.count)
            } else {
                #expect(details.bankInsertedCount == 0)
                #expect(ids == firstIDs)
            }
        }
    }

    @Test(arguments: [true, false])
    func backgroundSyncsBothProviders(importPending: Bool) async throws {
        let enableBanking = StubEnableBankingTransport([
            "eb-acct-checking": .success(try EnableBankingTestSupport.download("booked-and-pending")),
        ])
        // On is the default, so only the off case stores a preference.
        let store = try await store(
            simpleFIN: simpleFIN(response: simpleFINDownload()),
            enableBanking: enableBanking,
            additionalFixtureSQL: importPending ? "" : """
                CREATE TABLE IF NOT EXISTS preferences (id TEXT PRIMARY KEY, value TEXT);
                INSERT INTO preferences (id, value) VALUES ('sync-import-pending-credit', 'false');
                """
        )

        let result = try await store.bankSync.backgroundBankSyncApply(request: .init(
            budgetID: "group-1", notificationID: nil, timeLimit: .seconds(20)
        ))

        #expect(result.accountCount == 2)
        #expect(await enableBanking.requests.map(\.importPending) == [importPending])
        // The opening balance and the three rows, or the two booked ones.
        #expect(result.insertedTransactionIDsByAccount["credit"]?.count == (importPending ? 4 : 3))
        #expect(result.insertedTransactionIDsByAccount["savings"]?.isEmpty == false)
        #expect(await enableBanking.statusRequests == 1)
        #expect(try await EnableBankingTestSupport.storedStatus(store, accountID: "credit") == "ok")
    }

    @Test(arguments: [false, true])
    func serverWithoutEnableBankingSkipsThoseAccountsForThisRun(probeFails: Bool) async throws {
        let enableBanking = StubEnableBankingTransport(
            ["eb-acct-checking": .success(try EnableBankingTestSupport.download("booked-and-pending"))],
            support: probeFails ? .failure(.transport(.timedOut)) : .success(.notConfigured)
        )
        let store = try await store(simpleFIN: simpleFIN(response: simpleFINDownload()), enableBanking: enableBanking)

        let result = try await store.bankSync.backgroundBankSyncApply(budgetID: "group-1")

        #expect(result.insertedTransactionIDsByAccount["savings"]?.isEmpty == false)
        #expect(result.insertedTransactionIDsByAccount["credit"] == nil)
        #expect(await enableBanking.requests.isEmpty)
        #expect(try await EnableBankingTestSupport.storedStatus(store, accountID: "credit") == nil)
    }

    @Test func withoutServerSimpleFINOrADeviceKeyOnlyTheEnableBankingAccountsSync() async throws {
        let transport = simpleFIN(response: simpleFINDownload(), support: .notConfigured)
        let store = try await store(
            simpleFIN: transport,
            enableBanking: StubEnableBankingTransport([
                "eb-acct-checking": .success(try EnableBankingTestSupport.download("booked-and-pending")),
            ])
        )

        let result = try await store.bankSync.backgroundBankSyncApply(budgetID: "group-1")

        #expect(result.accountCount == 1)
        #expect(result.insertedTransactionIDsByAccount["credit"]?.isEmpty == false)
        #expect(await transport.transactionsRequests.isEmpty)
        #expect(try await EnableBankingTestSupport.storedStatus(store, accountID: "savings") == nil)
    }

    @Test func anUnreadableDeviceKeyStillLetsTheEnableBankingAccountsSync() async throws {
        let backend = FakeKeychainBackend()
        let enableBanking = StubEnableBankingTransport([
            "eb-acct-checking": .success(try EnableBankingTestSupport.download("booked-and-pending")),
        ])
        let bundle = try await support.makeBankSyncStore(
            transport: simpleFIN(response: simpleFINDownload(), support: .notConfigured),
            enableBankingTransportFactory: { _ in enableBanking },
            keychainBackend: backend
        )
        try await bundle.store.bankSync.linkBankAccount("savings", to: support.remoteAccount(), budgetID: "group-1")
        try await EnableBankingTestSupport.link(bundle.store, accountID: "credit", remoteAccountID: "eb-acct-checking", bankName: nil)
        try bundle.keychain.saveSimpleFINAccessURL("https://user:secret@bridge.example.com/simplefin")
        backend.copyFailureAccountStatuses[bundle.keychain.simplefinAccessKeyAccount] = errSecInteractionNotAllowed

        await #expect(throws: KeychainReadError.unavailable(errSecInteractionNotAllowed)) {
            try await bundle.store.bankSync.backgroundBankSyncApply(budgetID: "group-1")
        }

        #expect(try await EnableBankingTestSupport.storedStatus(bundle.store, accountID: "credit") == "ok")
        #expect(try await EnableBankingTestSupport.storedStatus(bundle.store, accountID: "savings") == nil)
    }

    /// The next wake paces SimpleFIN out and syncs Enable Banking only; the record still says
    /// SimpleFIN failed, whether the failure came as an error code or was thrown.
    @Test(arguments: [true, false])
    func aPacedRunKeepsTheEarlierSimpleFINFailureInTheRecord(failureHasACode: Bool) async throws {
        let transport = simpleFIN(response: failureHasACode
            ? SimpleFINTransactionsResponse(downloads: [:], errorType: "SERVER_DOWN", errorCode: "SERVER_DOWN")
            : nil)
        let store = try await store(
            simpleFIN: transport,
            enableBanking: StubEnableBankingTransport([
                "eb-acct-checking": .success(try EnableBankingTestSupport.download("booked-and-pending")),
            ])
        )
        _ = try? await store.bankSync.backgroundBankSyncApply(budgetID: "group-1")
        let failed = try #require(try await store.bankSync.bankSyncLastRun(budgetID: "group-1"))
        #expect(failed.failure == (failureHasACode ? .serverDown : nil))
        #expect(failed.summary.contains("SimpleFIN accounts were not synced"))

        for _ in 1...2 {
            let paced = try await store.bankSync.backgroundBankSyncApply(budgetID: "group-1")
            #expect(paced.accountCount == 1)
            let record = try #require(try await store.bankSync.bankSyncLastRun(budgetID: "group-1"))
            #expect(record.failure == failed.failure)
            #expect(record.summary == "1 account synced\nNo changes · " + BankSyncRunTally.simpleFINNotSyncedNote)
        }
        #expect(await transport.transactionsRequests.count == 1)
    }

    @Test func aPacedRunSkipsSimpleFINAndStillSyncsEnableBanking() async throws {
        let transport = simpleFIN(response: simpleFINDownload())
        let store = try await store(
            simpleFIN: transport,
            enableBanking: StubEnableBankingTransport([
                "eb-acct-checking": .success(try EnableBankingTestSupport.download("booked-and-pending")),
            ])
        )
        let database = try store.requireDatabase(for: "group-1")
        let now = Int64(Date().timeIntervalSince1970 * 1_000)
        let queue = await database.queue
        try await queue.write { db in
            try db.execute(sql: "UPDATE accounts SET last_sync = ? WHERE id = 'savings'", arguments: [String(now)])
        }

        let result = try await store.bankSync.backgroundBankSyncApply(budgetID: "group-1")

        #expect(result.accountCount == 1)
        #expect(result.insertedTransactionIDsByAccount["credit"]?.isEmpty == false)
        #expect(await transport.statusRequests == 0)
        #expect(await transport.transactionsRequests.isEmpty)
        #expect(try await BankSyncRunSQL.simpleFINBackgroundAttempt(in: database) == nil)
        // With no earlier SimpleFIN failure, the record says nothing about SimpleFIN.
        #expect(try await store.bankSync.bankSyncLastRun(budgetID: "group-1")?.summary.contains("SimpleFIN") == false)
    }

    @Test func enableBankingOnlyBudgetOnAServerWithoutItRefuses() async throws {
        let enableBanking = StubEnableBankingTransport(support: .success(.unsupported))
        let store = try await store(simpleFIN: simpleFIN(), enableBanking: enableBanking, linkSimpleFIN: false)

        await #expect(throws: BankSyncWorkflows.BankSyncStoreError.serverCannotBankSync) {
            try await store.bankSync.backgroundBankSyncApply(budgetID: "group-1")
        }
    }

    @Test func noLinkedAccountsOnAnEnableBankingServerIsNotARefusal() async throws {
        let enableBanking = StubEnableBankingTransport()
        let bundle = try await EnableBankingTestSupport.makeStore(
            support: support, simpleFIN: simpleFIN(support: .notConfigured), enableBanking: enableBanking
        )
        let result = try await bundle.store.bankSync.backgroundBankSyncApply(budgetID: "group-1")
        #expect(result.accountCount == 0)
        #expect(await enableBanking.statusRequests == 1)
    }

    /// Less time left than the apply needs: the Enable Banking accounts wait for the next run.
    @Test func shortTimeLimitLeavesTheEnableBankingAccountsForTheNextRun() async throws {
        let enableBanking = StubEnableBankingTransport([
            "eb-acct-checking": .success(try EnableBankingTestSupport.download("booked-and-pending")),
        ])
        let store = try await store(simpleFIN: simpleFIN(response: simpleFINDownload()), enableBanking: enableBanking)

        let result = try await store.bankSync.backgroundBankSyncApply(request: .init(
            budgetID: "group-1", notificationID: nil,
            timeLimit: BankSyncWorkflows.backgroundApplyReserve - .seconds(1)
        ))

        #expect(await enableBanking.requests.isEmpty)
        #expect(result.insertedTransactionIDsByAccount["savings"]?.isEmpty == false)
        #expect(try await EnableBankingTestSupport.storedStatus(store, accountID: "credit") == nil)
    }

    @Test func simpleFINFailureStillAppliesTheEnableBankingAccountsThenReportsIt() async throws {
        let enableBanking = StubEnableBankingTransport([
            "eb-acct-checking": .success(try EnableBankingTestSupport.download("booked-and-pending")),
        ])
        // The SimpleFIN status answers; its transactions route is missing.
        let store = try await store(simpleFIN: simpleFIN(response: nil), enableBanking: enableBanking)

        await #expect(throws: BankSyncWorkflows.BankSyncStoreError.notConfigured) {
            try await store.bankSync.backgroundBankSyncApply(budgetID: "group-1")
        }

        #expect(try await EnableBankingTestSupport.storedStatus(store, accountID: "credit") == "ok")
        let run = try #require(try await store.bankSync.bankSyncLastRun(budgetID: "group-1"))
        #expect(run.trigger == .background)
        #expect(run.summary.hasSuffix(BankSyncRunTally.simpleFINNotSyncedNote))
    }
}
