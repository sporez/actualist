import Foundation
import GRDB
import Testing
@testable import Actualist

/// The transactions a SimpleFIN key saved on this device has imported, and what the next sync of the
/// same bank answer does to them. Each answer goes through the production `SimpleFINBridgeClient`;
/// the download it builds goes through the store's planner and writer.
@MainActor
struct SimpleFINDirectPathTransitionTests {
    private let support = LocalFirstActualStoreTests()

    /// A posted row without a `pending` key, a row with `extra.payee` and `extra.notes`, one ID twice
    /// and a row only in a separate `pending` array.
    private static let mixedAnswer = answer(
        transactions: """
            {"id": "t-plain", "posted": 1790942400, "amount": "-4.50", "description": "COFFEE SHOP #12", "payee": "Coffee Shop"},
            {"id": "t-extra", "posted": 1791028800, "amount": "-8.00", "description": "MARKET 0042", "payee": "MKT 0042", "pending": false,
             "extra": {"payee": "Corner Market", "notes": "from extra"}},
            {"id": "t-dup", "posted": 1791115200, "amount": "-3.00", "description": "FIRST", "payee": "Bakery", "pending": false},
            {"id": "t-dup", "posted": 1791201600, "amount": "-3.00", "description": "SECOND", "payee": "Bakery", "pending": false}
            """,
        pending: """
            {"id": "t-held", "posted": 0, "transacted_at": 1791288000, "amount": "-2.00", "description": "HELD", "payee": "Held Shop", "pending": true}
            """
    )

    private static let rowWithoutPayeeAnswer = answer(
        transactions: """
            {"id": "t-parking", "posted": 1790942400, "amount": "-6.00", "description": "PARKING", "pending": false}
            """
    )

    private static func answer(transactions: String, pending: String? = nil) -> String {
        """
        {"errors": [], "accounts": [{
            "org": {"domain": "bank.example.com", "name": "Example Bank", "id": "org-1"},
            "id": "sfin-1", "name": "Checking", "currency": "USD", "balance": "100.00", "balance-date": 1791374400,
            "transactions": [\(transactions)]\(pending.map { ", \"pending\": [\($0)]" } ?? "")
        }]}
        """
    }

    private struct StoredRow: Equatable, CustomStringConvertible {
        let importedID: String?
        let dayID: Int
        let amount: Int
        let payee: String?
        let importedPayee: String?
        let notes: String?
        let cleared: Bool

        var description: String {
            "\(importedID ?? "-") \(dayID) \(amount) payee=\(payee ?? "-") imported=\(importedPayee ?? "-") notes=\(notes ?? "-") cleared=\(cleared)"
        }
    }

    private func directResponse(_ bridgeAnswer: String) async throws -> SimpleFINTransactionsResponse {
        let endpoint = StubHTTPEndpoint(statusCode: 200, body: bridgeAnswer)
        let client = SimpleFINBridgeClient(
            baseURL: URL(string: "https://bridge.example.com/simplefin")!,
            username: "synthetic-user",
            password: "synthetic-pass",
            session: endpoint.makeSession()
        )
        return try await client.transactions(accountIDs: ["sfin-1"], startDates: ["2026-09-01"])
    }

    /// A store whose savings account is linked to `sfin-1`, answering with the direct client's
    /// download of `bridgeAnswer`.
    private func linkedStore(
        _ bridgeAnswer: String,
        additionalFixtureSQL: String = ""
    ) async throws -> LocalFirstActualStoreTests.OpenedWritableStoreBundle {
        let transport = LocalFirstActualStoreTests.StubSimpleFINTransport(
            remoteAccounts: [],
            response: try await directResponse(bridgeAnswer)
        )
        let bundle = try await support.makeBankSyncStore(transport: transport, additionalFixtureSQL: additionalFixtureSQL)
        try await bundle.store.bankSync.linkBankAccount("savings", to: support.remoteAccount(), budgetID: "group-1")
        return bundle
    }

    private func sync(_ bundle: LocalFirstActualStoreTests.OpenedWritableStoreBundle) async throws -> BankSyncReview.AccountPlan {
        let plan = try await bundle.store.downloadBankSyncPlan(accountID: "savings", budgetID: "group-1")
        _ = try await bundle.store.bankSync.applyBankSyncPlan(plan, budgetID: "group-1")
        return plan
    }

    private func storedRows(_ bundle: LocalFirstActualStoreTests.OpenedWritableStoreBundle) throws -> [StoredRow] {
        let queue = try DatabaseQueue(path: bundle.fileManager.databaseURL(fileID: "file-1").path)
        return try queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT t.financial_id, t.date, t.amount, p.name AS payee, t.imported_description, t.notes, t.cleared
                FROM transactions t LEFT JOIN payees p ON p.id = t.description
                WHERE t.acct = 'savings' AND COALESCE(t.tombstone, 0) = 0
                ORDER BY t.date, t.financial_id
                """).map { row in
                StoredRow(
                    importedID: row["financial_id"],
                    dayID: row["date"],
                    amount: row["amount"],
                    payee: row["payee"],
                    importedPayee: row["imported_description"],
                    notes: row["notes"],
                    cleared: row["cleared"] ?? false
                )
            }
        }
    }

    /// The first sync of `mixedAnswer`: no notes except `extra.notes`, the row without a `pending`
    /// key left uncleared, the payee from `extra.payee`, one of the two rows with one ID, and the
    /// separate pending row imported uncleared.
    private static let firstSyncRows: [StoredRow] = [
        StoredRow(importedID: nil, dayID: 20261002, amount: 11750, payee: "Starting Balance", importedPayee: nil, notes: nil, cleared: true),
        StoredRow(importedID: "t-plain", dayID: 20261002, amount: -450, payee: "Coffee Shop", importedPayee: "Coffee Shop", notes: nil, cleared: false),
        StoredRow(importedID: "t-extra", dayID: 20261003, amount: -800, payee: "Corner Market", importedPayee: "Corner Market", notes: "from extra", cleared: true),
        StoredRow(importedID: "t-dup", dayID: 20261004, amount: -300, payee: "Bakery", importedPayee: "Bakery", notes: nil, cleared: true),
        StoredRow(importedID: "t-held", dayID: 20261006, amount: -200, payee: "Held Shop", importedPayee: "Held Shop", notes: nil, cleared: false),
    ]

    @Test func theNextSyncOfTheSameAnswerLeavesImportedRowsAsTheyAre() async throws {
        let bundle = try await linkedStore(Self.mixedAnswer)
        _ = try await sync(bundle)
        #expect(try storedRows(bundle) == Self.firstSyncRows)

        let second = try await sync(bundle)
        #expect(second.problems.isEmpty)
        #expect(second.inserts.isEmpty)
        #expect(second.updates.isEmpty)
        #expect(try storedRows(bundle) == Self.firstSyncRows)
    }

    /// With pending transactions not imported, the row without a `pending` key is skipped today.
    @Test func aRowWithoutAPendingKeyIsSkippedWhenPendingRowsAreNotImported() async throws {
        let bundle = try await linkedStore(Self.mixedAnswer, additionalFixtureSQL: """
            CREATE TABLE preferences (id TEXT PRIMARY KEY, value TEXT, tombstone INTEGER);
            INSERT INTO preferences VALUES ('sync-import-pending-savings', 'false', 0);
            """)
        _ = try await sync(bundle)
        #expect(try storedRows(bundle).compactMap(\.importedID) == ["t-extra", "t-dup"])

        let second = try await sync(bundle)
        #expect(second.inserts.isEmpty)
        #expect(try storedRows(bundle).compactMap(\.importedID) == ["t-extra", "t-dup"])
    }

    @Test func aRowWithoutAPayeeImportsWithTheDescriptionAsPayee() async throws {
        let bundle = try await linkedStore(Self.rowWithoutPayeeAnswer)
        _ = try await sync(bundle)
        let rows = try storedRows(bundle)
        #expect(rows.contains(
            StoredRow(importedID: "t-parking", dayID: 20261002, amount: -600, payee: "PARKING", importedPayee: "PARKING", notes: nil, cleared: true)
        ))

        let second = try await sync(bundle)
        #expect(second.problems.isEmpty)
        #expect(second.inserts.isEmpty)
        #expect(second.updates.isEmpty)
        #expect(try storedRows(bundle) == rows)
    }
}
