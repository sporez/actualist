import Foundation
import GRDB
@testable import Actualist

/// Replays the CSV export contract: the file Actual's `transactions-export-query` writes for an account,
/// against the file Actualist's Export CSV sheet writes. Each case seeds the stored rows and the shared
/// world (accounts, categories, payees and their mappings) into a starter-schema budget, runs the
/// sheet's `TransactionCSVExportWorkflow` against the store, and compares the byte order mark, header,
/// every row's cells, which cells are quoted, and the record separators. Exports Actual offers that
/// Actualist cannot make (all accounts, search, filters, sorting, the API) are oracle-only. What is
/// compared and left out: `scripts/csv-export-parity/README.md`.
@MainActor
enum CSVExportOracleReplay {
    static let domain = "CSVExport"
    static let fileName = "csv-export-contract.json"
    static let manifestName = "csv-export-manifest.json"
    private static let budgetID = "budget"
    private static let worldTables = [
        "accounts", "category_groups", "categories", "category_mapping", "payees", "payee_mapping",
    ]
    /// Cleared before seeding, children first.
    private static let clearedTables = [
        "transactions", "rules", "payee_mapping", "payees", "category_mapping", "categories", "category_groups",
        "accounts", "preferences",
    ]

    static func cases() throws -> OracleFixtureCases {
        try OracleFixtureCases(domain: domain, fileName: fileName, outputKey: "expected")
    }

    // MARK: Comparison form

    nonisolated private static func flag(_ value: Bool) -> OracleValue {
        .number(value ? 1 : 0)
    }

    /// The comparison form of a file: `rows` carries the cells, the rest its structure.
    private static func comparison(_ file: CSVExportOracleText, rows: OracleValue) -> OracleValue {
        .object([
            "byteOrderMark": flag(file.hasByteOrderMark),
            "header": .array(file.header.map(OracleValue.string)),
            "rows": rows,
            "quotedColumns": .array(file.quotedColumns.map { .array($0.map(OracleValue.string)) }),
            "recordSeparator": .string(file.recordSeparator),
            "endsWithNewline": flag(file.endsWithNewline),
        ])
    }

    /// What Actual wrote. The rows are what Actual's own csv-parse read from the file; the structure
    /// is read from the file text by `CSVExportOracleText`.
    static func expected(_ entry: [String: Any]) throws -> OracleValue {
        let expected = try OracleJSON.object(entry["expected"], "expected")
        let file = try expectedText(expected)
        let records = try OracleJSON.objects(expected["records"], "records")
        return comparison(file, rows: .array(try records.map { try OracleValue(json: $0) }))
    }

    /// The text parser's reading of Actual's file, in the form of its csv-parse rows, so the parser
    /// the replay uses on Actualist's file is itself held to Actual's reader.
    static func parserRows(_ entry: [String: Any]) throws -> OracleValue {
        try expectedText(OracleJSON.object(entry["expected"], "expected")).rowObjects
    }

    private static func expectedText(_ expected: [String: Any]) throws -> CSVExportOracleText {
        guard let bom = expected["bom"] as? Bool else {
            throw OracleReplayError.malformedFixture("expected.bom is not a Boolean")
        }
        return CSVExportOracleText(text: try OracleJSON.string(expected, "csv"), hasByteOrderMark: bom)
    }

    // MARK: Replay

    /// Actualist's file in comparison form, and its rows without their order.
    struct Replayed {
        let value: OracleValue
        let unorderedRows: [String]
    }

    /// Each row with the columns it quotes, in a stable text form, sorted: what a file holds
    /// whatever order its rows come in.
    private static func unordered(_ file: CSVExportOracleText) -> [String] {
        zip(file.rowValues, file.quotedColumns)
            .map { "\($0.canonical) quoted \($1.joined(separator: ","))" }
            .sorted()
    }

    static func expectedUnorderedRows(_ entry: [String: Any]) throws -> [String] {
        unordered(try expectedText(OracleJSON.object(entry["expected"], "expected")))
    }

    static func replay(_ entry: [String: Any], world: [String: Any]) async throws -> Replayed {
        let permit = await OracleReplayGate.shared.acquire()
        defer { permit.release() }
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "CSVExportReplay-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try await OracleReplayDatabase.starter(
            at: directory.appending(path: "db.sqlite"), localNodeID: "node1"
        )
        let seeded = try OracleJSON.object(entry["seeded"], "seeded")
        try await seed(
            database,
            tables: try OracleJSON.object(world["tables"], "tables"),
            transactions: try OracleJSON.objects(seeded["transactions"], "transactions"),
            preferences: try OracleJSON.objects(seeded["preferences"], "preferences")
        )

        let keychain = KeychainStore(service: UUID().uuidString, account: "token", backend: FakeKeychainBackend())
        let store = LocalFirstActualStore(keychain: keychain)
        store.openedBudgetID = budgetID
        store.database = database

        let exportSpec = try OracleJSON.object(entry["export"], "export")
        let workflow = TransactionCSVExportWorkflow()
        await workflow.export(
            budgetID: budgetID,
            accountID: try OracleJSON.string(exportSpec, "account"),
            repository: store.transactionCSV
        )
        guard case .ready(let export) = workflow.state else {
            throw LocalFirstError.refusedChange("the export did not finish: \(workflow.state)")
        }
        let file = CSVExportOracleText(data: export.data)
        return Replayed(value: comparison(file, rows: file.rowObjects), unorderedRows: unordered(file))
    }

    // MARK: Database

    private struct SeedRow: Sendable {
        let table: String
        let values: [String: DatabaseValue]
    }

    /// The world's tables and the case's rows exactly as Actual stored them, in place of the starter
    /// budget's; a column the starter schema lacks is left out.
    private static func seed(
        _ database: BudgetDatabase,
        tables: [String: Any],
        transactions: [[String: Any]],
        preferences: [[String: Any]]
    ) async throws {
        var rows: [SeedRow] = []
        func add(_ table: String, _ stored: [[String: Any]]) throws {
            for values in stored {
                var converted: [String: DatabaseValue] = [:]
                for (column, value) in values {
                    converted[column] = try OracleWriteReplay.seedValue(value, column: "\(table).\(column)")
                }
                rows.append(SeedRow(table: table, values: converted))
            }
        }
        for table in worldTables {
            try add(table, try OracleJSON.objects(tables[table], table))
        }
        try add("transactions", transactions)
        try add("preferences", preferences)

        let seedRows = rows
        let cleared = clearedTables
        let queue = await database.queue
        try await queue.write { db in
            for table in cleared {
                try db.execute(sql: "DELETE FROM \(table)")
            }
            var known: [String: Set<String>] = [:]
            for row in seedRows {
                if known[row.table] == nil {
                    known[row.table] = Set(try db.columns(in: row.table).map(\.name))
                }
                let columns = row.values.keys.filter { known[row.table]?.contains($0) == true }.sorted()
                let placeholders = Array(repeating: "?", count: columns.count).joined(separator: ", ")
                let values: [DatabaseValue] = columns.map { row.values[$0] ?? DatabaseValue.null }
                try db.execute(
                    sql: "INSERT INTO \(row.table) (\(columns.joined(separator: ", "))) VALUES (\(placeholders))",
                    arguments: StatementArguments(values as [any DatabaseValueConvertible])
                )
            }
        }
    }
}
