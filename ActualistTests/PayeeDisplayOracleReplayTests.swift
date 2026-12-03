import Foundation
import Testing
@testable import Actualist

/// Replays the payee display contract: the readers that name a payee, run on the fixture's budget,
/// against the names Actual's `payees-get` gave its screens and the payee text its transaction
/// table and mobile row showed. Sources and cases: `scripts/payee-display-parity/README.md`.
@MainActor
struct PayeeDisplayOracleReplayTests {
    nonisolated private static let payeeIDs = [
        "grocer", "padded", "nameless", "spaces", "null-name",
        "xfer-savings", "xfer-savings-named", "xfer-savings-spaces", "xfer-vacation",
        "xfer-gone", "xfer-gone-named", "xfer-missing", "xfer-blank-link",
        "deleted", "merged", "no-such-payee",
    ]
    nonisolated private static let splits: [(id: String, children: Int)] = [
        ("s-no-payee", 2), ("s-parent-payee-only", 2), ("s-one-payee", 2), ("s-two-payees", 3),
        ("s-tie", 2), ("s-gone-most", 3), ("s-gone-fewest", 3), ("s-deleted-only", 2),
        ("s-nameless-only", 2), ("s-nameless-most", 3), ("s-transfer-most", 3),
    ]
    /// Read by the `@Test(arguments:)` macro outside the suite's main-actor isolation.
    nonisolated private static let transactionIDs: [String] = payeeIDs.dropLast().map { "t-\($0)" }
        + ["t-none", "t-none-imported", "t-unknown", "t-gone-imported"]
        + [
            "s-no-payee", "s-parent-payee-only", "s-one-payee", "s-two-payees", "s-tie", "s-gone-most",
            "s-gone-fewest", "s-deleted-only", "s-nameless-only", "s-nameless-most", "s-transfer-most",
        ]
    nonisolated private static let childIDs = splits.flatMap { split in (1...split.children).map { "\(split.id).\($0)" } }

    private static let fileName = "payee-display-contract.json"

    @Test(arguments: payeeIDs)
    func readersNameThePayeeAsActualListsIt(payeeID: String) async throws {
        let record = try Self.record("payees", id: payeeID)
        let listed = try #require(record["listed"] as? Bool)
        let expected = listed ? (record["name"] as? String ?? "") : nil
        try await Self.withBudget { database in
            let feed = try await TransactionReadSQL.nameMaps(database).payeeNames[payeeID]
            #expect(feed == expected, "name maps")
            let shared = try await PayeeSQL.listedPayeeNames(in: database)[payeeID]
            #expect(shared == expected, "listed names")
            let choice = try await RuleSQL.fetchRuleEditorOptions(in: database).payees.first { $0.id == payeeID }
            #expect(choice?.name == expected, "rule editor choice")
            // Actual's rules list says the payee is deleted exactly when it is not listed.
            #expect((choice == nil) == (record["ruleValue"] as? String == "(deleted)"), "rules list")
            let managed = try await PayeeManagementSQL.fetchPayeeManagementSnapshot(in: database)
                .payees.first { $0.id == payeeID }
            #expect(managed?.displayName == expected?.trimmingCharacters(in: .whitespacesAndNewlines), "payee list")
            let accounts = try await AccountSQL.fetchAccounts(in: database)
            let payees = try await PayeeSQL.fetchPayees(in: database)
            if let payee = payees.first(where: { $0.id == payeeID }) {
                let editor = TransactionEditorPayeeOptions(accounts: accounts, payees: payees).displayName(for: payee)
                #expect(editor == expected ?? "", "editor")
            } else {
                #expect(expected == nil, "a listed payee is missing from the editor's payees")
            }
        }
    }

    @Test(arguments: transactionIDs)
    func rowShowsThePayeeActualShows(transactionID: String) async throws {
        let record = try Self.record("transactions", id: transactionID)
        let mobile = try #require(record["mobileRow"] as? String)
        try await Self.withBudget { database in
            let loaded = try await Self.load(database)
            let transaction = try #require(loaded.transactions[transactionID])
            let text = TransactionRowSemantics.project(transaction, lookup: loaded.lookup).payeeText
            if transactionID == "t-none-imported" {
                withKnownIssue("OP-168: a row with no payee shows its imported payee text") {
                    #expect(Self.rendered(text) == Self.rendered(mobile))
                }
            } else {
                #expect(Self.rendered(text) == Self.rendered(mobile), "Actual \(mobile), Actualist \(text)")
            }
            if !transaction.isParent {
                try await Self.expectStoredNames(record, transaction: transaction, database: database)
            }
        }
    }

    @Test(arguments: childIDs)
    func splitRowShowsThePayeeActualShows(transactionID: String) async throws {
        let record = try Self.record("transactions", id: transactionID)
        let table = try #require(record["table"] as? String)
        try await Self.withBudget { database in
            let loaded = try await Self.load(database)
            let transaction = try #require(loaded.transactions[transactionID])
            let text = TransactionRowSemantics.project(transaction, lookup: loaded.lookup).payeeText
            // The table leaves an unnamed split blank where the mobile row says so.
            let expected = table.isEmpty ? TransactionRowSemantics.noPayeeText : table
            #expect(Self.rendered(text) == Self.rendered(expected), "Actual \(table), Actualist \(text)")
            try await Self.expectStoredNames(record, transaction: transaction, database: database)
        }
    }

    @Test func partitionsEveryFixtureCase() throws {
        let payees = try Self.records("payees").compactMap { $0["id"] as? String }
        #expect(payees == Self.payeeIDs)
        let transactions = try Self.records("transactions").compactMap { $0["id"] as? String }
        #expect(Set(transactions) == Set(Self.transactionIDs + Self.childIDs))
        #expect(transactions.count == Self.transactionIDs.count + Self.childIDs.count)
    }

    // MARK: Replay

    /// The row's read name and the review name carry the table's text, or nothing.
    private static func expectStoredNames(
        _ record: [String: Any],
        transaction: ActualTransaction,
        database: BudgetDatabase
    ) async throws {
        let table = try #require(record["table"] as? String)
        let expected = table.isEmpty ? nil : table
        #expect(transaction.payeeName == expected, "read name")
        let stored = try Self.storedPayeeID(transaction.rowID)
        let review = try await Self.reviewName(stored, in: database)
        #expect(review == expected, "review name")
    }

    private static func reviewName(_ payeeID: String?, in database: isolated BudgetDatabase) throws -> String? {
        guard let payeeID else { return nil }
        return try database.queue.read { db in
            try PayeeSQL.reviewPayeeNames(payeeIDs: [payeeID], in: database, db: db)[payeeID]
        }
    }

    private static func load(
        _ database: BudgetDatabase
    ) async throws -> (transactions: [String: ActualTransaction], lookup: TransactionRowLookup) {
        let maps = try await TransactionReadSQL.nameMaps(database)
        let rows = try await TransactionReadSQL.fetchTransactions(in: database)
        let all = rows + rows.flatMap(\.subtransactions)
        return (
            Dictionary(all.compactMap { row in row.id.map { ($0, row) } }, uniquingKeysWith: { first, _ in first }),
            TransactionRowLookup(
                payeeNames: maps.payeeNames,
                categoryNames: maps.categoryNames,
                transferPayeeIDs: maps.transferPayeeIDs,
                transferAccountIDsByPayeeID: maps.transferAccountIDsByPayeeID,
                offBudgetAccountIDs: maps.offBudgetAccountIDs
            )
        )
    }

    private static func withBudget(_ body: (BudgetDatabase) async throws -> Void) async throws {
        let permit = await OracleReplayGate.shared.acquire()
        defer { permit.release() }
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "PayeeDisplayOracleReplay-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try await OracleReplayDatabase.starter(
            at: directory.appending(path: "db.sqlite"), localNodeID: "node1"
        )
        try await PayeeOracleReplay.seed(database, world: try Self.world(), preferences: [])
        try await body(database)
    }

    /// Text as a one-line label renders it: runs of whitespace collapse and the ends drop.
    private static func rendered(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // MARK: Fixture

    private static func contract() throws -> [String: Any] {
        let url = try ParityOraclePin.fixtureURL("PayeeDisplay").appending(path: fileName)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw OracleReplayError.missingFixture(url.path)
        }
        return try OracleJSON.object(OracleJSONFileCache.jsonObject(at: url), fileName)
    }

    private static func world() throws -> [String: Any] {
        try OracleJSON.object(contract()["world"], "world")
    }

    private static func records(_ key: String) throws -> [[String: Any]] {
        try OracleJSON.objects(contract()[key], key)
    }

    private static func record(_ key: String, id: String) throws -> [String: Any] {
        guard let record = try records(key).first(where: { $0["id"] as? String == id }) else {
            throw OracleReplayError.unknownCase(id)
        }
        return record
    }

    private static func storedPayeeID(_ transactionID: String) throws -> String? {
        let rows = try OracleJSON.objects(world()["transactions"], "transactions")
        return rows.first { $0["id"] as? String == transactionID }?["description"] as? String
    }
}
