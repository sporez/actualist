import Foundation
import GRDB
@testable import Actualist

/// Replays the budget goal status sequences. Each case seeds the fixture's `world` into a
/// starter-schema budget, runs every step through the production store write the Budget screen uses
/// (Apply Templates in Overwrite or Fill Empty mode, or a budgeted amount), and after each step reads
/// every recorded month back: the budgeted amount, the stored `goal` and `long_goal`, and the value
/// the row's pill shows (the balance, or the amount received for a tracking income category) with the
/// state `BudgetGoalFundingStatus` gives it, plus To Budget or total saved. Sources and cases:
/// `scripts/budget-goal-status-parity/README.md`.
@MainActor
enum BudgetGoalStatusOracleReplay {
    static let domain = "BudgetGoalStatus"
    static let fileName = "budget-goal-status-contract.json"
    private static let budgetID = "budget"

    /// Tables the world seeds, parents before children.
    private static let seedTables = [
        "accounts", "category_groups", "categories", "category_mapping", "payees", "payee_mapping",
        "zero_budgets", "reflect_budgets", "zero_budget_months", "transactions", "preferences",
    ]
    /// Cleared before seeding, children before parents; `preferences` returns the budget to its envelope default.
    private static let clearedTables = [
        "transactions", "schedules_next_date", "schedules", "rules", "payee_mapping", "payees",
        "zero_budgets", "reflect_budgets", "zero_budget_months", "reflect_budget_months",
        "category_mapping", "categories", "category_groups", "accounts", "preferences",
    ]

    /// The fixture's root object.
    static func contract() throws -> [String: Any] {
        let url = try ParityOraclePin.fixtureURL(domain).appending(path: fileName)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw OracleReplayError.missingFixture(url.path)
        }
        return try OracleJSON.object(OracleJSONFileCache.jsonObject(at: url), fileName)
    }

    static func sequenceCase(_ caseID: String) throws -> [String: Any] {
        let cases = try OracleJSON.objects(try contract()["sequenceCases"], "sequenceCases")
        guard let entry = cases.first(where: { $0["id"] as? String == caseID }) else {
            throw OracleReplayError.malformedFixture("no sequence case \(caseID)")
        }
        return entry
    }

    static func toneCases() throws -> [[String: Any]] {
        try OracleJSON.objects(try contract()["toneCases"], "toneCases")
    }

    /// The state for one tone case's values, on the case's currency and Hide decimal places. The
    /// number format is not an input: Actual's rounding gives the same amounts in every format.
    static func state(ofToneCase entry: [String: Any]) -> String {
        let goal = BudgetGoalCells(goal: OracleJSON.int(entry["goal"]), longGoal: OracleJSON.int(entry["longGoal"]))
        let currency = BudgetCurrency.catalog(
            code: entry["currency"] as? String ?? "USD",
            hideFraction: entry["hideFraction"] as? Bool ?? false
        )
        return name(BudgetGoalFundingStatus.state(
            displayed: OracleJSON.int(entry["balance"]) ?? 0,
            budgeted: OracleJSON.int(entry["budgeted"]) ?? 0,
            goal: goal.categoryGoal,
            currency: currency
        ))
    }

    /// The fixture's state names are the cases' names.
    static func name(_ state: BudgetGoalFundingStatus.State) -> String {
        String(describing: state)
    }

    static func sheetMonths() throws -> [String] {
        let synthetic = try OracleJSON.object(try contract()["syntheticData"], "syntheticData")
        return synthetic["sheetMonths"] as? [String] ?? []
    }

    // MARK: Expected

    /// The oracle's states without the tone, in the shape `replay` builds.
    static func expected(_ entry: [String: Any], months: [String]) throws -> OracleValue {
        let states = try OracleJSON.objects(entry["states"], "states")
        return .array(try states.map { state in
            .object(Dictionary(uniqueKeysWithValues: try months.map { month in
                let fields = try OracleJSON.object(state[month], "states.\(month)")
                let cells = try OracleJSON.objects(fields["categories"], "states.\(month).categories")
                return (month, OracleValue.object([
                    "available": try OracleValue(json: fields["available"] ?? NSNull()),
                    "categories": .array(try cells.map { cell in
                        .object([
                            "category": try OracleValue(json: cell["category"] ?? NSNull()),
                            "budget": try OracleValue(json: cell["budget"] ?? NSNull()),
                            "goal": try OracleValue(json: cell["goal"] ?? NSNull()),
                            "longGoal": try OracleValue(json: cell["longGoal"] ?? NSNull()),
                            "displayed": try OracleValue(json: cell["displayed"] ?? NSNull()),
                            "state": try OracleValue(json: cell["state"] ?? NSNull()),
                        ])
                    }),
                ]))
            }))
        })
    }

    // MARK: Replay

    static func replay(_ entry: [String: Any], months: [String]) async throws -> OracleValue {
        let permit = await OracleReplayGate.shared.acquire()
        defer { permit.release() }
        let world = try OracleJSON.object(entry["world"], "world")
        let steps = try OracleJSON.objects(entry["steps"], "steps")
        guard let firstMonth = months.first,
              let firstState = try OracleJSON.objects(entry["states"], "states").first else {
            throw OracleReplayError.malformedFixture("sequence case without months or states")
        }
        let recordedMonth = try OracleJSON.object(firstState[firstMonth], "states[0].\(firstMonth)")
        let categoryIDs = try OracleJSON.objects(recordedMonth["categories"], "categories")
            .compactMap { $0["category"] as? String }

        let directory = FileManager.default.temporaryDirectory
            .appending(path: "BudgetGoalStatusOracleReplay-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try await OracleReplayDatabase.starter(at: directory.appending(path: "db.sqlite"), localNodeID: "node1")
        try await seed(database, world: world)

        let store = LocalFirstActualStore(
            keychain: KeychainStore(service: UUID().uuidString, account: "token", backend: FakeKeychainBackend())
        )
        store.openedBudgetID = budgetID
        store.database = database

        var states = [try await state(database, months: months, categoryIDs: categoryIDs)]
        for step in steps {
            try await perform(step, store: store)
            states.append(try await state(database, months: months, categoryIDs: categoryIDs))
        }
        return .array(states)
    }

    private static func perform(_ step: [String: Any], store: LocalFirstActualStore) async throws {
        let month = try OracleJSON.string(step, "month")
        switch try OracleJSON.string(step, "op") {
        case "overwrite":
            _ = try await store.budget.applyBudgetTemplateAndRefresh(
                command: .overwrite, budgetID: budgetID, month: month, didApply: {}
            )
        case "fill-empty":
            _ = try await store.budget.applyBudgetTemplateAndRefresh(
                command: .fillEmpty, budgetID: budgetID, month: month, didApply: {}
            )
        case "budget":
            _ = try await store.budget.assignCategoryBudgetAndRefresh(
                categoryID: try OracleJSON.string(step, "category"),
                budgeted: OracleJSON.int(step["amount"]) ?? 0,
                budgetID: budgetID,
                month: month,
                didAssign: {}
            )
        case let op:
            throw OracleReplayError.malformedFixture("unknown step \(op)")
        }
    }

    /// Each month through the production month read, with the stored goal cells the read model does
    /// not carry yet. The pill value is the balance for an expense row and the amount received for a
    /// tracking income row (`BudgetModePresentation.secondValue`).
    private static func state(_ database: BudgetDatabase, months: [String], categoryIDs: [String]) async throws -> OracleValue {
        var byMonth: [String: OracleValue] = [:]
        for month in months {
            let snapshot = try await BudgetMonthSQL.fetchBudgetSnapshot(month: month, in: database)
            let budgetMonth = snapshot.month
            let currency = snapshot.currency
            let tracking = budgetMonth.trackingSummary != nil
            let table = tracking ? BudgetTable.tracking : .envelope
            let monthValue = try BudgetDatabase.actualMonthValue(month)
            let queue = await database.queue
            let goals: [String: (goal: DatabaseValue, longGoal: DatabaseValue)] = try await queue.read { db in
                var result: [String: (goal: DatabaseValue, longGoal: DatabaseValue)] = [:]
                for row in try Row.fetchAll(
                    db,
                    sql: "SELECT category, goal, long_goal FROM \(table.rawValue) WHERE month = ?",
                    arguments: [monthValue]
                ) {
                    if let category = row["category"] as String? {
                        result[category] = (row["goal"], row["long_goal"])
                    }
                }
                return result
            }
            let categories = budgetMonth.categoryGroups.flatMap(\.categories)
            byMonth[month] = .object([
                "available": .number(Double(budgetMonth.trackingSummary?.plannedSavings ?? budgetMonth.toBudget)),
                "categories": .array(try categoryIDs.map { id in
                    guard let category = categories.first(where: { $0.id == id }) else {
                        throw OracleReplayError.malformedFixture("category \(id) is not on the \(month) budget")
                    }
                    let displayed = category.isIncome ? category.spent : category.balance
                    let state = BudgetGoalFundingStatus.state(
                        displayed: displayed, budgeted: category.budgeted, goal: category.goal, currency: currency
                    )
                    return .object([
                        "category": .string(id),
                        "budget": .number(Double(category.budgeted)),
                        "goal": OracleValue.databaseValue(goals[id]?.goal ?? .null),
                        "longGoal": OracleValue.databaseValue(goals[id]?.longGoal ?? .null),
                        "displayed": .number(Double(displayed)),
                        "state": .string(name(state)),
                    ])
                }),
            ])
        }
        return .object(byMonth)
    }

    // MARK: Seeding

    private struct SeedRow: Sendable {
        let sql: String
        let values: [DatabaseValue]
    }

    private static func seed(_ database: BudgetDatabase, world: [String: Any]) async throws {
        var rows: [SeedRow] = []
        for table in seedTables {
            for row in try OracleJSON.objects(world[table] ?? [], table) {
                let columns = row.keys.sorted()
                let placeholders = Array(repeating: "?", count: columns.count).joined(separator: ", ")
                rows.append(SeedRow(
                    sql: "INSERT INTO \(table) (\(columns.joined(separator: ", "))) VALUES (\(placeholders))",
                    values: try columns.map { try OracleWriteReplay.seedValue(row[$0] ?? NSNull(), column: "\(table).\($0)") }
                ))
            }
        }
        let insertions = rows
        let cleared = clearedTables
        let queue = await database.queue
        try await queue.write { db in
            for table in cleared {
                guard try db.tableExists(table) else { continue }
                try db.execute(sql: "DELETE FROM \(table)")
            }
            for row in insertions {
                try db.execute(sql: row.sql, arguments: StatementArguments(row.values as [any DatabaseValueConvertible]))
            }
        }
    }
}
