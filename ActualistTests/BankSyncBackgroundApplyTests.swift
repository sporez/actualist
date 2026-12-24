import Foundation
import GRDB
import Testing
@testable import Actualist

/// The background bank-sync step with SimpleFIN accounts: linked accounts apply
/// through the server or the device key and report inserted IDs, paced to
/// SimpleFIN's request limits.
extension LocalFirstActualStoreTests {
    private func backgroundTransport(
        support: BankSyncServerSupport = .configured,
        transactionCount: Int = 1
    ) -> StubSimpleFINTransport {
        let transactions = (0..<transactionCount).map { index in
            BankSyncRemoteTransaction(
                id: "bg-\(index)",
                dateUnixSeconds: 1_783_000_000,
                amount: "-10.00",
                currency: "USD",
                payeeName: "Background Payee",
                notes: nil,
                booked: true,
                accountID: "sfin-1"
            )
        }
        return StubSimpleFINTransport(
            support: support,
            remoteAccounts: [
                SimpleFINRemoteAccount(
                    accountID: "sfin-1",
                    name: "Checking",
                    balance: "100.00",
                    currency: "USD",
                    institution: nil,
                    orgName: "Chase",
                    orgDomain: "chase.example",
                    orgID: "org-1"
                )
            ],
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

    @Test func backgroundApplyInsertsAndReportsIDsThenIsIdempotent() async throws {
        let transport = backgroundTransport()
        let bundle = try await makeBankSyncStore(transport: transport)
        try await bundle.store.bankSync.linkBankAccount("savings", to: SimpleFINRemoteAccount(
            accountID: "sfin-1",
            name: "Checking",
            balance: "100.00",
            currency: "USD",
            institution: nil,
            orgName: "Chase",
            orgDomain: "chase.example",
            orgID: "org-1"
        ), budgetID: "group-1")

        let first = try await bundle.store.bankSync.backgroundBankSyncApply(budgetID: "group-1")
        #expect(first.accountCount == 1)
        // One download + one opening balance (100.00 − (−10.00)).
        #expect(first.insertedTransactionIDsByAccount["savings"]?.count == 2)
        #expect(await transport.accountsRequests == 1)
        let database = try #require(bundle.store.database)
        #expect(try await PendingNewTransactionSQL.pendingNewTransactionIDsByAccount(in: database).isEmpty)

        let firstRun = try #require(try await bundle.store.bankSync.bankSyncLastRun(budgetID: "group-1"))
        #expect(firstRun.trigger == .background)
        #expect(firstRun.summary == "1 account synced\n1 added · 1 opening balance added")

        try allowAnotherBackgroundSimpleFINDownload(bundle)
        let second = try await bundle.store.bankSync.backgroundBankSyncApply(budgetID: "group-1")
        #expect(try await bundle.store.bankSync.bankSyncLastRun(budgetID: "group-1")?.summary == "1 account synced\nNo changes")
        #expect(second.accountCount == 1)
        #expect(second.insertedTransactionIDsByAccount["savings"]?.isEmpty != false)
        // Once the account has local history, balance metadata is not needed
        // for opening-balance math and no second account-list request is made.
        #expect(await transport.accountsRequests == 1)
    }

    @Test func backgroundApplyWithAlertConsentCommitsDurableMarkers() async throws {
        let bundle = try await makeBankSyncStore(transport: backgroundTransport())
        try await bundle.store.bankSync.linkBankAccount("savings", to: SimpleFINRemoteAccount(
            accountID: "sfin-1",
            name: "Checking",
            balance: "100.00",
            currency: "USD",
            institution: nil,
            orgName: "Chase",
            orgDomain: "chase.example",
            orgID: "org-1"
        ), budgetID: "group-1")

        let result = try await bundle.store.bankSync.backgroundBankSyncApply(request: .init(
            budgetID: "group-1",
            notificationID: "opaque-bank-wake"
        ))
        let database = try #require(bundle.store.database)
        let pending = try await PendingNewTransactionSQL.pendingNewTransactionIDsByAccount(in: database)

        #expect(pending["savings"]?.count == result.insertedTransactionIDsByAccount["savings"]?.count)
        #expect(try await PendingNewTransactionSQL.pendingNewTransactionDelivery(in: database)?.notificationID == "opaque-bank-wake")
    }

    // The status oracle cannot see per-account transaction IDs or notification delivery.
    @Test(arguments: [false, true])
    func backgroundSavesOnlyTheReadableAccount(unreadableFirst: Bool) async throws {
        let saved = unreadableFirst ? "savings" : "credit"
        let blocked = unreadableFirst ? "credit" : "savings"
        let transport = StubSimpleFINTransport(response: SimpleFINTransactionsResponse(
            downloads: [
                "sfin-1": BankSyncAccountDownload(
                    transactions: [remoteTransaction(
                        id: "saved", amount: "-10.00", dayID: "20260701", payeeName: "Valid"
                    )], startingBalance: nil, errorType: nil, errorCode: nil
                ),
                "sfin-2": BankSyncAccountDownload(
                    transactions: [BankSyncRemoteTransaction(
                        id: "bad", dateUnixSeconds: 1_783_000_000, amount: nil,
                        payeeName: "Unreadable", notes: nil, booked: true, accountID: "sfin-2"
                    )], startingBalance: nil, errorType: nil, errorCode: nil
                )
            ], errorType: nil, errorCode: nil
        ))
        let bundle = try await makeBankSyncStore(transport: transport)
        let bank = bundle.store.bankSync
        try await bank.linkBankAccount(saved, to: remoteAccount(), budgetID: "group-1")
        try await bank.linkBankAccount(blocked, to: remoteAccount(id: "sfin-2"), budgetID: "group-1")

        let result = try await bank.backgroundBankSyncApply(request: .init(
            budgetID: "group-1", notificationID: "mixed-wake"
        ))
        let messages = try storedCRDTMessages(at: bundle.fileManager.databaseURL(fileID: "file-1"))
        let imported = messages.filter { $0.dataset == "transactions" && $0.column == "financial_id" }
        #expect(imported.map(\.serializedValue) == ["S:saved"])
        let blockedWrites = linkedMessages(messages, row: blocked).filter {
            ["bank_sync_status", "last_sync", "balance_current"].contains($0.column)
        }
        #expect(blockedWrites.map { "\($0.column) \($0.serializedValue)" } == ["bank_sync_status S:failed"])
        #expect(result.accountCount == 2)
        #expect(result.insertedTransactionIDsByAccount == [saved: imported.map(\.row)])
        let database = try #require(bundle.store.database)
        let pending = try await PendingNewTransactionSQL.pendingNewTransactionIDsByAccount(in: database)
        #expect(pending == result.insertedTransactionIDsByAccount)
        #expect(try await PendingNewTransactionSQL.pendingNewTransactionDelivery(in: database)?.notificationID == "mixed-wake")
        let request = try #require(await transport.transactionsRequests.first)
        #expect(request.accountIDs == (unreadableFirst ? ["sfin-2", "sfin-1"] : ["sfin-1", "sfin-2"]))
        let run = try await bank.bankSyncLastRun(budgetID: "group-1")
        #expect(run?.trigger == .background)
        #expect(run?.summary == "1 of 2 accounts synced\n1 added · 1 needs attention")

        try allowAnotherBackgroundSimpleFINDownload(bundle)
        let retry = try await bank.backgroundBankSyncApply(request: .init(
            budgetID: "group-1", notificationID: "retry"
        ))
        #expect(await transport.transactionsRequests.count == 2)
        #expect(retry.insertedTransactionIDsByAccount.isEmpty)
        #expect(try await PendingNewTransactionSQL.pendingNewTransactionIDsByAccount(in: database) == pending)
        #expect(try await PendingNewTransactionSQL.pendingNewTransactionDelivery(in: database)?.notificationID == "mixed-wake")
    }

    @Test func backgroundApplySkipsUnlinkedAccounts() async throws {
        let bundle = try await makeBankSyncStore(transport: backgroundTransport())
        let result = try await bundle.store.bankSync.backgroundBankSyncApply(budgetID: "group-1")
        #expect(result.accountCount == 0)
        #expect(result.insertedTransactionIDsByAccount.isEmpty)
    }

    // MARK: - Device key

    /// A raw bridge answer dated around today, so the direct conversion's start date keeps its rows.
    private func bridgeAnswer(now: Date = Date()) -> String {
        let today = Int(now.timeIntervalSince1970)
        let day = 86_400
        return """
            {"errors": [], "accounts": [{
                "org": {"domain": "bank.example.com", "name": "Example Bank", "id": "org-1"},
                "id": "sfin-1", "name": "Checking", "currency": "USD", "balance": "100.00", "balance-date": \(today),
                "transactions": [
                    {"id": "bg-posted", "posted": \(today - 2 * day), "amount": "-10.00", "description": "COFFEE #1", "payee": "Coffee Shop"},
                    {"id": "bg-pending", "posted": 0, "transacted_at": \(today - day), "pending": true, "amount": "-2.50", "description": "HELD", "payee": "Held Shop"}
                ]
            }]}
            """
    }

    private func bridgeClient(_ endpoint: StubHTTPEndpoint) -> SimpleFINBridgeClient {
        SimpleFINBridgeClient(
            baseURL: URL(string: "https://bridge.example.com/simplefin")!,
            username: "synthetic-user",
            password: "synthetic-pass",
            session: endpoint.makeSession()
        )
    }

    /// A store whose savings account is linked, on a server without SimpleFIN,
    /// with a device key and a stubbed bridge.
    private func deviceKeyStore(
        _ bridge: URLSession,
        keychainBackend: any KeychainBackend = FakeKeychainBackend()
    ) async throws -> OpenedWritableStoreBundle {
        let bundle = try await makeBankSyncStore(
            transport: StubSimpleFINTransport(support: .notConfigured),
            simpleFINBridgeSession: bridge,
            keychainBackend: keychainBackend
        )
        try await bundle.store.bankSync.linkBankAccount("savings", to: remoteAccount(), budgetID: "group-1")
        try bundle.keychain.saveSimpleFINAccessURL("https://user:secret@bridge.example.com/simplefin")
        return bundle
    }

    private func importedCells(_ bundle: OpenedWritableStoreBundle) throws -> [String] {
        let queue = try DatabaseQueue(path: bundle.fileManager.databaseURL(fileID: "file-1").path)
        return try queue.readSync { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT t.financial_id, t.date, t.amount, p.name AS payee, t.imported_description, t.notes, t.cleared
                FROM transactions t LEFT JOIN payees p ON p.id = t.description
                WHERE t.acct = 'savings' AND IFNULL(t.tombstone, 0) = 0
                ORDER BY t.date, t.amount
                """)
            let account = try Row.fetchOne(db, sql: """
                SELECT bank_sync_status, balance_current, last_sync IS NOT NULL AS stamped FROM accounts WHERE id = 'savings'
                """)
            return rows.map { row in row.map { "\($0.0)=\($0.1)" }.joined(separator: " ") }
                + [account.map { row in row.map { "\($0.0)=\($0.1)" }.joined(separator: " ") } ?? "no account"]
        }
    }

    @Test func backgroundApplyWithADeviceKeyWritesWhatTheServerPathWrites() async throws {
        let answer = bridgeAnswer()
        let download = StubHTTPEndpoint(statusCode: 200, body: answer)
        let direct = bridgeClient(download)
        let startDate = BankSyncAmounts.lookbackStartDate(oldestLiveTransactionDayID: nil)
        let response = try await direct.transactions(accountIDs: ["sfin-1"], startDates: [startDate])
        let remotes = try await direct.remoteAccounts()
        let server = try await makeBankSyncStore(
            transport: StubSimpleFINTransport(remoteAccounts: remotes, response: response)
        )
        try await server.store.bankSync.linkBankAccount("savings", to: remoteAccount(), budgetID: "group-1")

        let bridge = StubHTTPEndpoint(statusCode: 200, body: answer)
        let device = try await deviceKeyStore(bridge.makeSession())

        let viaServer = try await server.store.bankSync.backgroundBankSyncApply(budgetID: "group-1")
        let viaDevice = try await device.store.bankSync.backgroundBankSyncApply(budgetID: "group-1")

        #expect(viaDevice.accountCount == viaServer.accountCount)
        #expect(try importedCells(device) == importedCells(server))
        #expect(try importedCells(device).count == 4)
        #expect(try await device.store.bankSync.bankSyncLastRun(budgetID: "group-1")?.summary
            == server.store.bankSync.bankSyncLastRun(budgetID: "group-1")?.summary)
    }

    @Test func backgroundApplyWithoutServerSimpleFINOrADeviceKeyRefuses() async throws {
        let bundle = try await makeBankSyncStore(transport: backgroundTransport(support: .notConfigured))
        try await bundle.store.bankSync.linkBankAccount("savings", to: remoteAccount(), budgetID: "group-1")

        await #expect(throws: BankSyncWorkflows.BankSyncStoreError.serverCannotBankSync) {
            try await bundle.store.bankSync.backgroundBankSyncApply(budgetID: "group-1")
        }
        #expect(try importedCells(bundle).last?.contains("bank_sync_status=NULL") == true)
        #expect(try await bundle.store.bankSync.bankSyncLastRun(budgetID: "group-1")?.summary
            == "Sync did not finish\nNothing was saved.")
    }

    @Test func backgroundApplyWithOnlyADeviceKeyAndNoLinksIsNotARefusal() async throws {
        let bundle = try await makeBankSyncStore(transport: backgroundTransport(support: .notConfigured))
        try bundle.keychain.saveSimpleFINAccessURL("https://user:secret@bridge.example.com/simplefin")
        let result = try await bundle.store.bankSync.backgroundBankSyncApply(budgetID: "group-1")
        #expect(result.accountCount == 0)
    }

    @Test func backgroundApplyWithAnUnreadableDeviceKeyWritesNoStatus() async throws {
        let backend = FakeKeychainBackend()
        let bridge = StubHTTPEndpoint(statusCode: 200, body: bridgeAnswer())
        let bundle = try await deviceKeyStore(bridge.makeSession(), keychainBackend: backend)
        backend.copyFailureAccountStatuses[bundle.keychain.simplefinAccessKeyAccount] = errSecInteractionNotAllowed

        await #expect(throws: KeychainReadError.unavailable(errSecInteractionNotAllowed)) {
            try await bundle.store.bankSync.backgroundBankSyncApply(budgetID: "group-1")
        }
        #expect(bridge.lastRequest == nil)
        #expect(try importedCells(bundle).last?.contains("bank_sync_status=NULL") == true)
        #expect(try await bundle.store.bankSync.bankSyncLastRun(budgetID: "group-1")?.summary
            == "Sync did not finish\nNothing was saved.")
    }

    @Test func backgroundApplyRecordsADeviceKeyTheBridgeRefuses() async throws {
        let bridge = StubHTTPEndpoint(statusCode: 403, body: "Forbidden")
        let bundle = try await deviceKeyStore(bridge.makeSession())

        _ = try await bundle.store.bankSync.backgroundBankSyncApply(budgetID: "group-1")

        #expect(try importedCells(bundle).last?.contains("bank_sync_status=\"reauth-required\"") == true)
        let run = try #require(try await bundle.store.bankSync.bankSyncLastRun(budgetID: "group-1"))
        #expect(run.trigger == .background)
        #expect(run.failure == .accessRejected)
        #expect(run.summary == "No accounts synced\n" + BankSyncWholeRequestFailure.accessRejected.summary(on: .device))
    }

    /// The workflow's deadline cancels a step whose bridge never answers.
    @Test func cancellingABackgroundApplyWithAStalledBridgeWritesNothing() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StalledBridgeURLProtocol.self]
        let bundle = try await deviceKeyStore(URLSession(configuration: configuration))
        let before = try importedCells(bundle)

        let store = bundle.store
        let run = Task { try await store.bankSync.backgroundBankSyncApply(budgetID: "group-1") }
        #expect(await StalledBridgeURLProtocol.started.wait(timeout: TestWait.defaultTimeout))
        run.cancel()
        await #expect(throws: CancellationError.self) { _ = try await run.value }

        #expect(try importedCells(bundle) == before)
        #expect(try await bundle.store.bankSync.bankSyncLastRun(budgetID: "group-1") == nil)
    }

    // MARK: - Pacing

    private func write(_ bundle: OpenedWritableStoreBundle, _ sql: String) throws {
        let url = try bundle.fileManager.databaseURL(fileID: "file-1")
        try DatabaseQueue(path: url.path).write { db in try db.execute(sql: sql) }
    }

    private func linkedServerStore(
        _ transport: StubSimpleFINTransport,
        lastSyncHoursAgo: Double?,
        additionalFixtureSQL: String = ""
    ) async throws -> OpenedWritableStoreBundle {
        let bundle = try await makeBankSyncStore(transport: transport, additionalFixtureSQL: additionalFixtureSQL)
        try await bundle.store.bankSync.linkBankAccount("savings", to: remoteAccount(), budgetID: "group-1")
        if let lastSyncHoursAgo {
            let milliseconds = Int64((Date().timeIntervalSince1970 - lastSyncHoursAgo * 3_600) * 1_000)
            try write(bundle, "UPDATE accounts SET last_sync = '\(milliseconds)' WHERE id = 'savings'")
        }
        return bundle
    }

    @Test(arguments: [(1.0, false), (5.0, true)])
    func backgroundApplyAsksSimpleFINOnlyFourHoursAfterTheLastSync(hoursAgo: Double, asks: Bool) async throws {
        let transport = backgroundTransport()
        let bundle = try await linkedServerStore(transport, lastSyncHoursAgo: hoursAgo)

        let result = try await bundle.store.bankSync.backgroundBankSyncApply(budgetID: "group-1")

        #expect(await transport.transactionsRequests.count == (asks ? 1 : 0))
        #expect(result.accountCount == (asks ? 1 : 0))
        let recorded = try await bundle.store.bankSync.bankSyncLastRun(budgetID: "group-1") != nil
        #expect(recorded == asks)
    }

    @Test func aLongerSyncIntervalPreferenceDelaysTheBackgroundDownload() async throws {
        let transport = backgroundTransport()
        let bundle = try await linkedServerStore(transport, lastSyncHoursAgo: 5, additionalFixtureSQL: """
            CREATE TABLE preferences (id TEXT PRIMARY KEY, value TEXT, tombstone INTEGER);
            INSERT INTO preferences VALUES ('bank-sync-interval', '1440', 0);
            """)

        _ = try await bundle.store.bankSync.backgroundBankSyncApply(budgetID: "group-1")

        #expect(await transport.transactionsRequests.isEmpty)
    }

    /// A failed download never stamps `last_sync`, so the device remembers that it asked.
    @Test func aFailedBackgroundDownloadIsNotRetriedWithinTheInterval() async throws {
        let transport = StubSimpleFINTransport(response: nil)
        let bundle = try await linkedServerStore(transport, lastSyncHoursAgo: nil)

        await #expect(throws: BankSyncWorkflows.BankSyncStoreError.notConfigured) {
            try await bundle.store.bankSync.backgroundBankSyncApply(budgetID: "group-1")
        }
        let second = try await bundle.store.bankSync.backgroundBankSyncApply(budgetID: "group-1")

        #expect(second.accountCount == 0)
        #expect(await transport.transactionsRequests.count == 1)
    }

    /// Sync All is never paced.
    @Test func syncAllDownloadsInsideTheBackgroundInterval() async throws {
        let transport = backgroundTransport()
        let bundle = try await linkedServerStore(transport, lastSyncHoursAgo: 0.1)
        let store = bundle.store
        _ = try await store.downloadBankSyncPlan(accountID: "savings", budgetID: "group-1")
        #expect(await transport.transactionsRequests.count == 1)

        try write(bundle, "UPDATE accounts SET last_sync = NULL WHERE id = 'savings'")
        let superseded = try await parkedRead(.simpleFINPreparation, on: store, read: {
            try await store.bankSync.backgroundBankSyncApply(budgetID: "group-1")
        }) {
            _ = try await store.downloadBankSyncPlan(accountID: "savings", budgetID: "group-1")
        }
        #expect(throws: BankSyncWorkflows.BankSyncStoreError.staleGeneration) { try superseded.get() }
        let database = try #require(store.database)
        #expect(try await BankSyncRunSQL.simpleFINBackgroundAttempt(in: database) == nil)
        #expect(await transport.transactionsRequests.count == 2)
        _ = try await store.bankSync.backgroundBankSyncApply(budgetID: "group-1")
        #expect(await transport.transactionsRequests.count == 3)
    }
}

/// A bridge that accepts the request and never answers.
private final class StalledBridgeURLProtocol: URLProtocol {
    static let started = TestLatch()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Self.started.trip() }
    override func stopLoading() {}
}
