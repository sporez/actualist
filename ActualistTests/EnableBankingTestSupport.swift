import Foundation
import GRDB
@testable import Actualist

/// Shared Enable Banking test fixtures: a stub of the server's routes, the
/// recorded server responses of the `EnableBankingServer` fixture decoded by
/// the production client, and an account linked the way the Actual web app
/// links one.
@MainActor
enum EnableBankingTestSupport {
    /// Thread-safe stub of the server's Enable Banking routes, keyed by the
    /// remote account ID. An unlisted account answers like a server without
    /// the routes.
    actor StubTransport: EnableBankingServerTransport {
        struct Request: Equatable {
            let accountID: String
            let startDate: String
            let aspspName: String?
            let importPending: Bool
        }

        private var answers: [String: Result<BankSyncAccountDownload?, ActualAPIError>]
        private var support: Result<BankSyncServerSupport, ActualAPIError>
        private(set) var requests: [Request] = []
        private(set) var statusRequests = 0
        private var gate: TestLatch?
        nonisolated let entered = TestLatch()

        init(
            _ answers: [String: Result<BankSyncAccountDownload?, ActualAPIError>] = [:],
            support: Result<BankSyncServerSupport, ActualAPIError> = .success(.configured)
        ) {
            self.answers = answers
            self.support = support
        }

        func setAnswer(_ answer: Result<BankSyncAccountDownload?, ActualAPIError>, for accountID: String) {
            answers[accountID] = answer
        }

        func setGate(_ gate: TestLatch?) {
            self.gate = gate
        }

        func status(token: String) async throws -> BankSyncServerSupport {
            statusRequests += 1
            return try support.get()
        }

        func transactions(
            token: String,
            accountID: String,
            startDate: String,
            aspspName: String?,
            importPending: Bool
        ) async throws -> BankSyncAccountDownload? {
            requests.append(Request(
                accountID: accountID, startDate: startDate, aspspName: aspspName, importPending: importPending
            ))
            if let gate {
                entered.trip()
                await gate.wait()
            }
            return try (answers[accountID] ?? .success(nil)).get()
        }
    }

    /// The server's response to one fixture scenario, decoded by the production client.
    static func download(_ scenarioID: String) throws -> BankSyncAccountDownload {
        try decode(EnableBankingServerFixture.load().scenario(scenarioID).bodyText)
    }

    /// The same response as a server before Actual 26.12.0 sends it: a blank ID where the
    /// pinned server derives one.
    static func downloadWithoutDerivedIDs(_ scenarioID: String) throws -> BankSyncAccountDownload {
        let body = try EnableBankingServerFixture.load().scenario(scenarioID).bodyText
        return try decode(body.replacingOccurrences(
            of: #""transactionId":"derived-[^"]*""#,
            with: #""transactionId":"""#,
            options: .regularExpression
        ))
    }

    private static func decode(_ body: String) throws -> BankSyncAccountDownload {
        try ActualServerEnableBankingClient.decodeTransactionsResponse(from: Data(body.utf8))
    }

    static func makeStore(
        support: LocalFirstActualStoreTests,
        simpleFIN: LocalFirstActualStoreTests.StubSimpleFINTransport = .init(),
        enableBanking: StubTransport,
        additionalFixtureSQL: String = ""
    ) async throws -> LocalFirstActualStoreTests.OpenedWritableStoreBundle {
        try await support.makeBankSyncStore(
            transport: simpleFIN,
            enableBankingTransportFactory: { _ in enableBanking },
            additionalFixtureSQL: additionalFixtureSQL
        )
    }

    /// Links an account the way the Actual web app's `linkEnableBankingAccount` leaves it.
    static func link(
        _ store: LocalFirstActualStore,
        accountID: String,
        remoteAccountID: String,
        bankName: String?,
        status: String? = nil
    ) async throws {
        let database = try store.requireDatabase(for: "group-1")
        let queue = await database.queue
        try await queue.write { db in
            let bankID = "bank-\(accountID)"
            try db.execute(sql: "INSERT INTO banks (id, bank_id, name) VALUES (?, ?, ?)",
                           arguments: [bankID, remoteAccountID, bankName])
            try db.execute(
                sql: "UPDATE accounts SET account_id = ?, account_sync_source = 'enableBanking', bank = ? WHERE id = ?",
                arguments: [remoteAccountID, bankID, accountID]
            )
            if let status {
                if try !SQLiteSchema.columns(of: "accounts", in: db).contains("bank_sync_status") {
                    try db.execute(sql: "ALTER TABLE accounts ADD COLUMN bank_sync_status TEXT")
                }
                try db.execute(sql: "UPDATE accounts SET bank_sync_status = ? WHERE id = ?", arguments: [status, accountID])
            }
        }
    }

    static func storedStatus(_ store: LocalFirstActualStore, accountID: String) async throws -> String? {
        let database = try store.requireDatabase(for: "group-1")
        return try await BankSyncLinkSQL.bankSyncLinkedAccounts(in: database)
            .first { $0.id == accountID }?.bankSyncStatus
    }
}
