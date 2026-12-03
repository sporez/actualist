import Foundation
import Testing
@testable import Actualist

/// Phase 6 store tests: the background SimpleFIN step applies linked
/// accounts through the server connection only and reports inserted IDs.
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
        #expect(firstRun.summary == "Added 1 transaction · Added 1 opening balance")

        let second = try await bundle.store.bankSync.backgroundBankSyncApply(budgetID: "group-1")
        #expect(try await bundle.store.bankSync.bankSyncLastRun(budgetID: "group-1")?.summary == "Everything already matches.")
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

    @Test func backgroundPreflightsEveryBatchedPlanBeforeFirstApply() async throws {
        let firstRemote = SimpleFINRemoteAccount(
            accountID: "sfin-1",
            name: "Savings",
            balance: "0.00",
            currency: "USD",
            institution: nil,
            orgName: "Bank",
            orgDomain: "bank.example",
            orgID: nil
        )
        let secondRemote = SimpleFINRemoteAccount(
            accountID: "sfin-2",
            name: "Credit",
            balance: "0.00",
            currency: "USD",
            institution: nil,
            orgName: "Bank",
            orgDomain: "bank.example",
            orgID: nil
        )
        let transport = StubSimpleFINTransport(
            remoteAccounts: [firstRemote, secondRemote],
            response: SimpleFINTransactionsResponse(
                downloads: [
                    "sfin-1": BankSyncAccountDownload(
                        transactions: [BankSyncRemoteTransaction(
                            id: "would-apply",
                            dateUnixSeconds: 1_783_000_000,
                            amount: "-10.00",
                            currency: "USD",
                            payeeName: "Valid",
                            notes: nil,
                            booked: true,
                            accountID: "sfin-1"
                        )],
                        startingBalance: nil,
                        errorType: nil,
                        errorCode: nil
                    ),
                    "sfin-2": BankSyncAccountDownload(
                        transactions: [BankSyncRemoteTransaction(
                            id: "bad",
                            dateUnixSeconds: 1_783_000_000,
                            amount: nil,
                            currency: "USD",
                            payeeName: "Unreadable",
                            notes: nil,
                            booked: true,
                            accountID: "sfin-2"
                        )],
                        startingBalance: nil,
                        errorType: nil,
                        errorCode: nil
                    )
                ],
                errorType: nil,
                errorCode: nil
            )
        )
        let bundle = try await makeBankSyncStore(transport: transport)
        try await bundle.store.bankSync.linkBankAccount("savings", to: firstRemote, budgetID: "group-1")
        try await bundle.store.bankSync.linkBankAccount("credit", to: secondRemote, budgetID: "group-1")

        await #expect(throws: BankSyncWorkflows.BankSyncStoreError.unresolvedProblems) {
            try await bundle.store.bankSync.backgroundBankSyncApply(budgetID: "group-1")
        }

        let messages = try storedCRDTMessages(at: bundle.fileManager.databaseURL(fileID: "file-1"))
        #expect(!messages.contains {
            $0.dataset == "transactions" && $0.column == "financial_id"
        })
        // Only the account that could not be read is marked failed; neither is stamped as synced.
        let syncWrites = messages.filter {
            $0.dataset == "accounts" && ($0.column == "bank_sync_status" || $0.column == "last_sync")
        }
        #expect(syncWrites.map { "\($0.row) \($0.column) \($0.serializedValue)" } == ["credit bank_sync_status S:failed"])
        #expect((await transport.transactionsRequests).count == 1)
        let run = try await bundle.store.bankSync.bankSyncLastRun(budgetID: "group-1")
        #expect(run?.trigger == .background)
        #expect(run?.summary == BankSyncRunTally.nothingSavedSummary)
    }

    @Test func backgroundApplySkipsUnlinkedAccounts() async throws {
        let bundle = try await makeBankSyncStore(transport: backgroundTransport())
        let result = try await bundle.store.bankSync.backgroundBankSyncApply(budgetID: "group-1")
        #expect(result.accountCount == 0)
        #expect(result.insertedTransactionIDsByAccount.isEmpty)
    }

    @Test func backgroundApplyRefusesWhenServerCannotServeAndNeverReadsDeviceKey() async throws {
        let bundle = try await makeBankSyncStore(
            transport: backgroundTransport(support: .notConfigured)
        )
        // A stored Phase 5 device key must NOT be promoted to background use.
        try bundle.keychain.saveSimpleFINAccessURL("https://user:secret@bridge.example/user")
        #expect(try bundle.store.simpleFIN.hasDeviceKey())

        await #expect(throws: BankSyncWorkflows.BankSyncStoreError.serverCannotBankSync) {
            try await bundle.store.bankSync.backgroundBankSyncApply(budgetID: "group-1")
        }
    }
}
