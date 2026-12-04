import Foundation
import GRDB
@testable import Actualist

/// A starter-schema budget seeded from a fixture's recorded table dump, opened as a store, for the
/// oracle replays that compare reads and writes against rows Actual's own handlers left. The dump is
/// the contract's `world`: table name to rows, columns as Actual stores them.
@MainActor
struct OracleWorldStore {
    static let budgetID = "budget"
    /// Cleared before seeding, children before parents; `preferences` returns the budget to its envelope default.
    private static let clearedTables = [
        "transactions", "schedules_next_date", "schedules", "rules", "payee_mapping", "payees",
        "zero_budgets", "reflect_budgets", "zero_budget_months", "reflect_budget_months",
        "category_mapping", "categories", "category_groups", "accounts", "notes", "cleanup_groups", "preferences",
    ]

    let store: LocalFirstActualStore
    let database: BudgetDatabase
    private let directory: URL

    /// Seeds every table of `world` (in `tables` order) after clearing the starter rows.
    init(world: [String: Any], tables: [String]) async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "OracleWorld-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let database = try await OracleReplayDatabase.starter(at: directory.appending(path: "db.sqlite"), localNodeID: "node1")
        var statements: [(sql: String, values: [DatabaseValue])] = []
        for table in tables {
            for row in try OracleJSON.objects(world[table] ?? [], table) {
                let columns = row.keys.sorted()
                let placeholders = Array(repeating: "?", count: columns.count).joined(separator: ", ")
                statements.append((
                    "INSERT INTO \(table) (\(columns.joined(separator: ", "))) VALUES (\(placeholders))",
                    try columns.map { try OracleWriteReplay.seedValue(row[$0] ?? NSNull(), column: "\(table).\($0)") }
                ))
            }
        }
        let seeded = statements
        let cleared = Self.clearedTables
        let queue = await database.queue
        try await queue.write { db in
            for table in cleared {
                guard try db.tableExists(table) else { continue }
                try db.execute(sql: "DELETE FROM \(table)")
            }
            for statement in seeded {
                try db.execute(sql: statement.sql, arguments: StatementArguments(statement.values as [any DatabaseValueConvertible]))
            }
        }
        let store = LocalFirstActualStore(
            keychain: KeychainStore(service: UUID().uuidString, account: "token", backend: FakeKeychainBackend())
        )
        store.openedBudgetID = Self.budgetID
        store.database = database
        self.directory = directory
        self.database = database
        self.store = store
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// The fixture's top-level `world` object.
    static func world(domain: String, fileName: String) throws -> [String: Any] {
        let url = try ParityOraclePin.fixtureURL(domain).appending(path: fileName)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw OracleReplayError.missingFixture(url.path)
        }
        let root = try OracleJSON.object(OracleJSONFileCache.jsonObject(at: url), fileName)
        return try OracleJSON.object(root["world"], "world")
    }
}
