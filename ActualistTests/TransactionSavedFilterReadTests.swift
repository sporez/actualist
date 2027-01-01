import Foundation
import GRDB
import Testing
@testable import Actualist

struct TransactionSavedFilterReadTests {
    @Test func supportedRowsRetainRawJSONAndProjectMultiIDConditions() async throws {
        let raw = "[{\"field\":\"account\",\"op\":\"oneOf\",\"value\":[\"acct-b\",\"acct-a\"],\"type\":\"id\"}]"
        let database = try await database(rows: [
            ("filter-1", "  Accounts  ", raw, "and", 0),
            ("filter-deleted", "Deleted", raw, "and", 1),
        ])

        guard case .available(let filters) = try await SavedFilterSQL.fetchSavedTransactionFilters(in: database) else {
            Issue.record("Expected saved-filter capability")
            return
        }
        let filter = try #require(filters.first { $0.id == "filter-1" })
        #expect(filter.name == "  Accounts  ")
        #expect(filter.rawName == "  Accounts  ")
        #expect(filter.rawConditionsJSON == raw)
        #expect(filter.isSupported)
        #expect(filter.queryJoin == .and)
        #expect(filter.queryConditions == [
            .account(.oneOf(["acct-a", "acct-b" ])),
        ])
        #expect(filters.first { $0.id == "filter-deleted" }?.tombstone == true)
    }

    @Test func absentJoinDefaultsToAndAndDisplaySortDoesNotRewriteNames() async throws {
        let database = try await database(rows: [
            ("filter-z", "  Zebra", "[]", nil, 0),
            ("filter-a", "Alpha  ", "[]", nil, 0),
        ], includeJoinColumn: false)

        guard case .available(let filters) = try await SavedFilterSQL.fetchSavedTransactionFilters(in: database) else {
            Issue.record("Expected saved-filter capability")
            return
        }
        #expect(filters.map(\.id) == ["filter-a", "filter-z"])
        #expect(filters.map(\.name) == ["Alpha  ", "  Zebra"])
        #expect(filters.allSatisfy { $0.compatibility != .supported })
    }

    @Test func unsupportedRowsRemainLosslessAndNeverProduceAQuery() {
        let malformedRanges = [
            ("Month bound", #""date","value":{"num1":"2026-09","num2":"2026-09-30"}"#),
            ("Unreal day", #""date","value":{"num1":"2026-02-30","num2":"2026-03-01"}"#),
            ("Padded day", #""date","value":{"num1":" 2026-09-01","num2":"2026-09-30"}"#),
            ("Text amount", #""amount","value":{"num1":"100","num2":200}"#),
            ("Boolean amount", #""amount","value":{"num1":100,"num2":true}"#),
            ("Missing bound", #""amount","value":{"num1":100}"#),
            ("Scalar range", #""amount","value":100"#),
            ("Unknown option", #""amount","value":{"num1":1,"num2":2},"options":{"month":true}"#),
            ("Text direction", #""amount","value":{"num1":1,"num2":2},"options":{"inflow":"yes"}"#),
        ]
        var fixtures: [(String?, String?, String)] = [
            ("not json", "and", "Malformed"),
            ("[]", "xor", "Unknown join"),
            ("[{\"field\":\"future\",\"op\":\"is\",\"value\":\"x\",\"futureKey\":1}]", "and", "Unknown key"),
            ("[{\"field\":\"date\",\"op\":\"gt\",\"value\":\"2026-09\"}]", "and", "Month with a day operator"),
            ("[{\"field\":\"amount\",\"op\":\"gt\",\"value\":\"100\"}]", "and", "Text amount"),
            (#"[{"field":"notes","op":"hasTags","value":"trip","type":"string","customName":"Tag: trip","queryFilter":{"$and":[]}}]"#, "and", "Named query"),
            (#"[{"customName":"Selected","queryFilter":{"id":{"$oneof":["t"]}}}]"#, "and", "Raw query"),
        ]
        // Each is joined by `or` with a valid condition, and the whole filter stays unsupported.
        for (name, body) in malformedRanges {
            let raw = #"[{"field":"account","op":"is","value":"a"},{"op":"isbetween","field":\#(body)}]"#
            fixtures.append((raw, "or", name))
        }
        for (raw, join, name) in fixtures {
            let filter = SavedTransactionFilter.project(
                id: name,
                name: name,
                rawConditionsJSON: raw,
                conditionsOperation: join,
                tombstone: false
            )
            #expect(!filter.isSupported)
            // Only a condition Actual itself runs is one Actualist merely lacks.
            let isLacking = ["Named query", "Unknown option", "Text direction", "Raw query"].contains(name)
            if case .unsupported = filter.compatibility { #expect(isLacking) } else { #expect(!isLacking) }
            #expect(filter.rawConditionsJSON == raw)
            #expect(filter.rawName == name)
            #expect(filter.queryConditions == nil)
        }
    }

    @MainActor
    @Test func missingTableAndRequiredColumnsReportUnavailable() async throws {
        let missingTable = try await emptyDatabase()
        let store = LocalFirstActualStore(keychain: KeychainStore(
            service: "tests", account: "filters", backend: FakeKeychainBackend()
        ))
        store.installTestSession(database: missingTable, budgetID: "budget")
        guard case .unavailable(let message) = try await store.savedFilters.refreshSavedTransactionFilters(budgetID: "budget"),
              case .unavailable(let cached) = store.session?.savedFilters.result, cached == message else {
            Issue.record("Missing table must not appear as an empty supported list")
            return
        }
        let missingColumns = try await database(rows: [], schema: "CREATE TABLE transaction_filters (id TEXT)")
        guard case .unavailable = try await SavedFilterSQL.fetchSavedTransactionFilters(in: missingColumns) else {
            Issue.record("Missing required columns must be unavailable")
            return
        }
    }

    @Test func comparatorMatchesSourceDirectionalMultiplicityAndIgnoresType() throws {
        let a = try condition(#"{"field":"account","op":"is","value":"a","type":"id"}"#)
        let aOtherType = try condition(#"{"field":"account","op":"is","value":"a","type":"string"}"#)
        let b = try condition(#"{"field":"account","op":"is","value":"b","type":"id"}"#)
        let storedAB = try filter("ab", conditions: [a, b])
        let storedAA = try filter("aa", conditions: [a, a])

        #expect(SavedTransactionFilterComparator.hasDuplicateConditions(
            candidate: [aOtherType, a], join: .and, among: [storedAB]
        ))
        #expect(!SavedTransactionFilterComparator.hasDuplicateConditions(
            candidate: [a, b], join: .and, among: [storedAA]
        ))
    }

    @Test func comparatorNormalizesNullishOptionsAndKeepsCompoundOperandsSupported() throws {
        let absent = try condition(#"{"field":"account","op":"is","value":"a"}"#)
        let nullOptions = try condition(#"{"field":"account","op":"is","value":"a","options":null}"#)
        let emptyOptions = try condition(#"{"field":"account","op":"is","value":"a","options":{}}"#)
        let arrayValue = try condition(#"{"field":"account","op":"oneOf","value":["a","b"]}"#)
        let equalArray = try condition(#"{"field":"account","op":"oneOf","value":["a","b"]}"#)
        let absentFilter = try filter("absent", conditions: [absent], join: "and")

        for candidate in [nullOptions, emptyOptions] {
            #expect(SavedTransactionFilterComparator.hasDuplicateConditions(
                candidate: [candidate], join: .or,
                among: [absentFilter]
            ))
        }
        let arrayFilter = try filter("array", conditions: [arrayValue])
        #expect(arrayFilter.isSupported)
        #expect(!SavedTransactionFilterComparator.hasDuplicateConditions(
            candidate: [equalArray], join: .and, among: [arrayFilter]
        ))
    }

    private func filter(
        _ id: String,
        conditions: [RuleCondition],
        join: String = "and"
    ) throws -> SavedTransactionFilter {
        let data = try JSONEncoder().encode(conditions)
        let raw = String(decoding: data, as: UTF8.self)
        return SavedTransactionFilter.project(
            id: id, name: id, rawConditionsJSON: raw,
            conditionsOperation: join, tombstone: false
        )
    }

    private func condition(_ json: String) throws -> RuleCondition {
        try JSONDecoder().decode(RuleCondition.self, from: Data(json.utf8))
    }

    private func database(
        rows: [(String, String, String?, String?, Int)],
        includeJoinColumn: Bool = true,
        schema: String? = nil
    ) async throws -> BudgetDatabase {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "ActualistSavedFilters-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "db.sqlite")
        let queue = try DatabaseQueue(path: url.path)
        if let schema {
            try await queue.write { db in try db.execute(sql: schema) }
        } else {
            let joinColumn = includeJoinColumn ? ", conditions_op TEXT" : ""
            try await queue.write { db in
                try db.execute(sql: "CREATE TABLE transaction_filters (id TEXT, name TEXT, conditions TEXT\(joinColumn), tombstone INTEGER)")
                for (id, name, conditions, join, tombstone) in rows {
                    if includeJoinColumn {
                        try db.execute(
                            sql: "INSERT INTO transaction_filters (id, name, conditions, conditions_op, tombstone) VALUES (?, ?, ?, ?, ?)",
                            arguments: [id, name, conditions, join, tombstone]
                        )
                    } else {
                        try db.execute(
                            sql: "INSERT INTO transaction_filters (id, name, conditions, tombstone) VALUES (?, ?, ?, ?)",
                            arguments: [id, name, conditions, tombstone]
                        )
                    }
                }
            }
        }
        return try await TestDatabaseFixtures.openedDatabase(at: url)
    }

    private func emptyDatabase() async throws -> BudgetDatabase {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "ActualistSavedFiltersEmpty-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return try await TestDatabaseFixtures.openedDatabase(at: directory.appending(path: "db.sqlite"))
    }
}
