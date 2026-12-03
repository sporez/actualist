import Foundation
import GRDB
import Testing
@testable import Actualist

/// What the first Bank Sync does to the transactions a SimpleFIN key saved on this device imported
/// when the direct path had its own conversion. Those rows are seeded as it wrote them; each raw
/// bridge answer then goes through the production `SimpleFINBridgeClient`, and its download through
/// the store's planner and writer.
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

    /// A row the old direct conversion left in the savings account.
    private struct SeededRow {
        let id: String
        let importedID: String?
        let dayID: Int
        let amount: Int
        let payeeID: String
        let importedPayee: String?
        var notes: String?
        let cleared: Bool

        var insert: String {
            func quoted(_ text: String?) -> String { text.map { "'\($0)'" } ?? "NULL" }
            return """
                INSERT INTO transactions
                    (id, acct, date, amount, tombstone, is_parent, isChild, description, notes, cleared,
                     financial_id, imported_description, reconciled, starting_balance_flag)
                VALUES ('\(id)', 'savings', \(dayID), \(amount), 0, 0, 0, '\(payeeID)', \(quoted(notes)), \(cleared ? 1 : 0),
                    \(quoted(importedID)), \(quoted(importedPayee)), 0, \(importedID == nil ? 1 : 0));
                """
        }
    }

    private static let payeesSQL = """
        INSERT INTO payees VALUES ('p-corner', 'Corner Market', NULL, 0);
        INSERT INTO payees VALUES ('p-bakery', 'Bakery', NULL, 0);
        INSERT INTO payees VALUES ('p-held', 'Held Shop', NULL, 0);
        INSERT INTO payees VALUES ('p-parking', 'PARKING', NULL, 0);
        INSERT INTO payee_mapping VALUES ('p-corner', 'p-corner'), ('p-bakery', 'p-bakery'),
            ('p-held', 'p-held'), ('p-parking', 'p-parking');
        """

    private static func opening(_ amount: Int, dayID: Int) -> SeededRow {
        SeededRow(id: "opening", importedID: nil, dayID: dayID, amount: amount, payeeID: "sb", importedPayee: nil, cleared: true)
    }
    private static let plain = SeededRow(id: "plain", importedID: "t-plain", dayID: 20261002, amount: -450, payeeID: "coffee", importedPayee: "Coffee Shop", cleared: false)
    private static let extra = SeededRow(id: "extra", importedID: "t-extra", dayID: 20261003, amount: -800, payeeID: "p-corner", importedPayee: "Corner Market", notes: "from extra", cleared: true)
    private static let duplicate = SeededRow(id: "dup", importedID: "t-dup", dayID: 20261004, amount: -300, payeeID: "p-bakery", importedPayee: "Bakery", cleared: true)
    private static let held = SeededRow(id: "held", importedID: "t-held", dayID: 20261006, amount: -200, payeeID: "p-held", importedPayee: "Held Shop", cleared: false)
    private static let parking = SeededRow(id: "parking", importedID: "t-parking", dayID: 20261002, amount: -600, payeeID: "p-parking", importedPayee: "PARKING", cleared: true)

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

    /// A store whose savings account holds `rows` and is linked to `sfin-1`, answering with the
    /// direct client's download of `bridgeAnswer`.
    private func linkedStore(
        _ bridgeAnswer: String,
        rows: [SeededRow],
        additionalFixtureSQL: String = ""
    ) async throws -> LocalFirstActualStoreTests.OpenedWritableStoreBundle {
        let transport = LocalFirstActualStoreTests.StubSimpleFINTransport(
            remoteAccounts: [],
            response: try await directResponse(bridgeAnswer)
        )
        let bundle = try await support.makeBankSyncStore(
            transport: transport,
            additionalFixtureSQL: additionalFixtureSQL,
            seededRowsSQL: Self.payeesSQL + rows.map(\.insert).joined(separator: "\n")
        )
        try await bundle.store.bankSync.linkBankAccount("savings", to: support.remoteAccount(), budgetID: "group-1")
        return bundle
    }

    private func plan(_ bundle: LocalFirstActualStoreTests.OpenedWritableStoreBundle) async throws -> BankSyncReview.AccountPlan {
        try await bundle.store.downloadBankSyncPlan(accountID: "savings", budgetID: "group-1")
    }

    private func sync(_ bundle: LocalFirstActualStoreTests.OpenedWritableStoreBundle) async throws -> BankSyncReview.AccountPlan {
        let plan = try await plan(bundle)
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

    private static let openingRow = StoredRow(importedID: nil, dayID: 20261002, amount: 11750, payee: "Starting Balance", importedPayee: nil, notes: nil, cleared: true)
    private static let heldRow = StoredRow(importedID: "t-held", dayID: 20261006, amount: -200, payee: "Held Shop", importedPayee: "Held Shop", notes: nil, cleared: false)

    /// The next sync fills empty notes with the bank's description (`#` escaped), books the row
    /// imported without a `pending` key, takes the bank's `payee` as the imported payee while
    /// keeping the stored payee and notes, matches both rows of one ID to the one stored row, and
    /// leaves the row from the separate `pending` array as it was. Nothing is added or removed.
    @Test func theFirstSyncUpdatesImportedRowsAsActualWouldAndAddsNothing() async throws {
        let bundle = try await linkedStore(Self.mixedAnswer, rows: [
            Self.opening(11750, dayID: 20261002), Self.plain, Self.extra, Self.duplicate, Self.held,
        ])

        let first = try await sync(bundle)
        #expect(first.problems.isEmpty)
        #expect(first.inserts.isEmpty)
        #expect(first.openingBalance == nil)
        let expected: [StoredRow] = [
            Self.openingRow,
            StoredRow(importedID: "t-plain", dayID: 20261002, amount: -450, payee: "Coffee Shop", importedPayee: "Coffee Shop", notes: "COFFEE SHOP ##12", cleared: true),
            StoredRow(importedID: "t-extra", dayID: 20261003, amount: -800, payee: "Corner Market", importedPayee: "MKT 0042", notes: "from extra", cleared: true),
            StoredRow(importedID: "t-dup", dayID: 20261004, amount: -300, payee: "Bakery", importedPayee: "Bakery", notes: "FIRST", cleared: true),
            Self.heldRow,
        ]
        #expect(try storedRows(bundle) == expected)

        let second = try await sync(bundle)
        #expect(second.inserts.isEmpty)
        #expect(second.updates.isEmpty)
        #expect(try storedRows(bundle) == expected)
    }

    /// With pending transactions not imported, the row the old conversion skipped (no `pending` key)
    /// is now booked and imported.
    @Test func aRowWithoutAPendingKeyIsImportedWhenPendingRowsAreNot() async throws {
        let bundle = try await linkedStore(
            Self.mixedAnswer,
            rows: [Self.opening(11100, dayID: 20261003), Self.extra, Self.duplicate],
            additionalFixtureSQL: """
                CREATE TABLE preferences (id TEXT PRIMARY KEY, value TEXT, tombstone INTEGER);
                INSERT INTO preferences VALUES ('sync-import-pending-savings', 'false', 0);
                """
        )

        let first = try await sync(bundle)
        #expect(first.inserts.map(\.financialID) == ["t-plain"])
        #expect(try storedRows(bundle).compactMap(\.importedID) == ["t-plain", "t-extra", "t-dup"])
        #expect(try storedRows(bundle).first { $0.importedID == "t-plain" }?.cleared == true)

        let second = try await sync(bundle)
        #expect(second.inserts.isEmpty)
        #expect(try storedRows(bundle).compactMap(\.importedID) == ["t-plain", "t-extra", "t-dup"])
    }

    /// A row without a `payee` was imported with its description as payee; the download is now
    /// unreadable, so nothing in it is saved and the stored row stays.
    @Test func aRowWithoutAPayeeBlocksTheSyncAndKeepsTheStoredRow() async throws {
        let bundle = try await linkedStore(Self.rowWithoutPayeeAnswer, rows: [Self.opening(10600, dayID: 20261002), Self.parking])
        let before = try storedRows(bundle)
        #expect(before.contains(
            StoredRow(importedID: "t-parking", dayID: 20261002, amount: -600, payee: "PARKING", importedPayee: "PARKING", notes: nil, cleared: true)
        ))

        let plan = try await plan(bundle)
        #expect(plan.problems.map(\.message) == ["Missing payee"])
        await #expect(throws: BankSyncWorkflows.BankSyncStoreError.unresolvedProblems) {
            try await bundle.store.bankSync.applyBankSyncPlan(plan, budgetID: "group-1")
        }
        #expect(try storedRows(bundle) == before)
    }
}
