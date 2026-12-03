import AppIntents
import Foundation
import GRDB
@testable import Actualist

/// Replays the overspent categories contract: the set Actual's `useOverspentCategories` derives for
/// a month (a category whose balance is below zero, without carryover, not income, and not hidden in
/// a tracking budget). Each case seeds the fixture's `world` (Actual's own database rows) into a
/// starter-schema budget, then reads every asked month through each Actualist producer of an
/// overspent list or count, comparing the ids, amounts and total with the hook's. Sources, cases and
/// the producers covered: `scripts/overspent-parity/README.md`.
@MainActor
enum OverspentCategoriesOracleReplay {
    static let domain = "Overspent"
    static let fileName = "overspent-contract.json"
    static let manifestName = "overspent-manifest.json"
    private static let budgetID = "budget"

    /// Tables the world seeds, parents before children.
    private static let seedTables = [
        "accounts", "category_groups", "categories", "category_mapping",
        "zero_budgets", "reflect_budgets", "zero_budget_months", "transactions", "preferences",
    ]
    /// Cleared before seeding, children before parents; `preferences` returns the budget to its envelope default.
    private static let clearedTables = [
        "transactions", "schedules_next_date", "schedules", "rules", "payee_mapping", "payees",
        "zero_budgets", "reflect_budgets", "zero_budget_months", "reflect_budget_months",
        "category_mapping", "categories", "category_groups", "accounts", "preferences",
    ]

    /// One producer's answer for one month, in the shape the hook's result is compared in.
    enum Producer: String, CaseIterable {
        case balances, storeAlert, widget, shortcuts, options, uiCount, cover
    }

    static func cases() throws -> OracleFixtureCases {
        try OracleFixtureCases(domain: domain, fileName: fileName, outputKey: "steps")
    }

    // MARK: Expected

    /// The hook's result per asked month: the listed ids in order, each amount and their total.
    /// `balances` are the sheet's `leftover` cells of the expense categories that have one.
    static func expected(_ entry: [String: Any]) throws -> OracleValue {
        let budgetType = try OracleJSON.string(entry, "budgetType")
        return .array(try OracleJSON.objects(entry["steps"], "steps").map { step in
            let ids = try strings(step["categories"], "categories")
            let amounts = try amountPairs(step["amounts"])
            let total = OracleValue.number(Double(OracleJSON.int(step["total"]) ?? 0))
            let list = listShape(ids: ids, amounts: amounts, total: total)
            var fields: [String: OracleValue] = [
                "month": .string(try OracleJSON.string(step, "month")),
                Producer.balances.rawValue: try balances(step, entry: entry),
                Producer.storeAlert.rawValue: countShape(ids.count),
                Producer.widget.rawValue: .object(["categories": list.field("categories") ?? .null]),
                Producer.shortcuts.rawValue: list,
                Producer.options.rawValue: list,
                Producer.uiCount.rawValue: countShape(ids.count),
            ]
            if budgetType == "envelope" {
                fields[Producer.cover.rawValue] = .object([
                    "categories": list.field("categories") ?? .null,
                    "amounts": list.field("amounts") ?? .null,
                ])
            }
            return .object(fields)
        })
    }

    /// The `leftover` of every expense category the sheet has a number for, which the month read
    /// must reproduce for the seeded world to stand for the oracle's.
    private static func balances(_ step: [String: Any], entry: [String: Any]) throws -> OracleValue {
        let incomeIDs = try incomeCategoryIDs(entry)
        let cells = try OracleJSON.object(step["cells"], "cells")
        var result: [String: OracleValue] = [:]
        for (id, value) in cells where !incomeIDs.contains(id) {
            let cell = try OracleJSON.object(value, "cells.\(id)")
            if let leftover = OracleJSON.int(cell["leftover"]), cell["leftover"] is NSNumber {
                result[id] = .number(Double(leftover))
            }
        }
        return .object(result)
    }

    private static func incomeCategoryIDs(_ entry: [String: Any]) throws -> Set<String> {
        let world = try OracleJSON.object(entry["world"], "world")
        let categories = try OracleJSON.objects(world["categories"], "world.categories")
        return Set(categories.filter { OracleJSON.int($0["is_income"]) == 1 }.compactMap { $0["id"] as? String })
    }

    private static func strings(_ value: Any?, _ name: String) throws -> [String] {
        guard let list = value as? [String] else { throw OracleReplayError.malformedFixture("\(name) is not a string list") }
        return list
    }

    private static func amountPairs(_ value: Any?) throws -> [(id: String, amount: Int)] {
        guard let list = value as? [[Any]] else { throw OracleReplayError.malformedFixture("amounts is not a pair list") }
        return try list.map { pair in
            guard pair.count == 2, let id = pair[0] as? String, let amount = OracleJSON.int(pair[1]) else {
                throw OracleReplayError.malformedFixture("amounts holds a malformed pair")
            }
            return (id, amount)
        }
    }

    // MARK: Shapes

    private static func countShape(_ count: Int) -> OracleValue {
        .object(["count": .number(Double(count))])
    }

    static func listShape(ids: [String], amounts: [(id: String, amount: Int)], total: OracleValue) -> OracleValue {
        .object([
            "categories": .array(ids.map(OracleValue.string)),
            "amounts": .array(amounts.map { .object(["id": .string($0.id), "amount": .number(Double($0.amount))]) }),
            "total": total,
        ])
    }

    private static func listShape(_ rows: [(id: String, balance: Int)]) -> OracleValue {
        listShape(
            ids: rows.map(\.id),
            amounts: rows.map { ($0.id, $0.balance) },
            total: .number(Double(rows.reduce(0) { $0 + $1.balance }))
        )
    }

    // MARK: Replay

    /// Every producer's answer for every asked month of the case.
    static func replay(_ entry: [String: Any]) async throws -> OracleValue {
        let permit = await OracleReplayGate.shared.acquire()
        defer { permit.release() }
        let world = try OracleJSON.object(entry["world"], "world")
        let steps = try OracleJSON.objects(entry["steps"], "steps")
        let budgetType = try OracleJSON.string(entry, "budgetType")
        let income = try incomeCategoryIDs(entry)

        let directory = FileManager.default.temporaryDirectory
            .appending(path: "OverspentOracleReplay-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try await OracleReplayDatabase.starter(at: directory.appending(path: "db.sqlite"), localNodeID: "node1")
        try await seed(database, world: world)

        let store = LocalFirstActualStore(
            keychain: KeychainStore(service: UUID().uuidString, account: "token", backend: FakeKeychainBackend())
        )
        store.openedBudgetID = budgetID
        store.database = database
        let session = try makeSession(store: store)

        var results: [OracleValue] = []
        for step in steps {
            let month = try OracleJSON.string(step, "month")
            let cells = try OracleJSON.object(step["cells"], "cells")
            let sheetIDs = Set(cells.filter { (try? OracleJSON.object($0.value, "cell"))?["leftover"] is NSNumber }.keys)
            results.append(try await read(
                month: month, balanceIDs: sheetIDs.subtracting(income),
                isEnvelope: budgetType == "envelope", store: store, session: session
            ))
        }
        return .array(results)
    }

    private static func read(
        month: String, balanceIDs: Set<String>, isEnvelope: Bool,
        store: LocalFirstActualStore, session: ShortcutsBudgetSession
    ) async throws -> OracleValue {
        let loaded = try await store.readBudgetMonth(budgetID: budgetID, month: month)
        var fields: [String: OracleValue] = ["month": .string(month)]

        var balances: [String: OracleValue] = [:]
        for group in loaded.month.categoryGroups where !group.isIncome {
            for category in group.categories where balanceIDs.contains(category.id) {
                balances[category.id] = .number(Double(category.balance))
            }
        }
        fields[Producer.balances.rawValue] = .object(balances)

        // The store's alert: its count is what Shortcuts' Get Budget Alerts and the first Budget screen read.
        let storeAlert = loaded.alerts.first { $0.kind == "overspending" }
        fields[Producer.storeAlert.rawValue] = countShape(storeAlert?.count ?? 0)

        // The widget's needs-attention source: its ids for the current month.
        let source = try await store.widgetSource.fetchWidgetSource(budgetID: budgetID, now: noon(of: month))
        fields[Producer.widget.rawValue] = .object([
            "categories": .array((source.attention?.overspentCategoryIDs ?? []).map(OracleValue.string)),
        ])

        // Get Overspent Categories.
        let entities = try await session.overspentCategories(month: month)
        fields[Producer.shortcuts.rawValue] = listShape(entities.map { entity in
            (entity.id, minorUnits(entity.available ?? entity.balance))
        })

        // The Budget screen's alert count and Cover list (the setting that includes rollover categories is off).
        let options = BudgetOverspendingPresentation.options(
            in: loaded.month, isTrackingBudget: loaded.isTrackingBudget, includeCarryover: false)
        fields[Producer.options.rawValue] = listShape(options.map { ($0.id, $0.category.balance) })
        fields[Producer.uiCount.rawValue] = countShape(BudgetMonthSummaryPresentation.overspentCount(
            in: loaded.month, includeCarryover: false, isTrackingBudget: loaded.isTrackingBudget))

        if isEnvelope {
            let workflow = OverspentCoverSelectionWorkflow()
            workflow.beginSelection(eligibleIDs: options.map(\.id))
            for option in options { workflow.toggleSelection(option.id, isEligible: true) }
            let commands = workflow.coverCommands(options: options, source: .toBudget)
            fields[Producer.cover.rawValue] = .object([
                "categories": .array(commands.map { .string($0.toCategoryID ?? "") }),
                "amounts": .array(commands.map { .object([
                    "id": .string($0.toCategoryID ?? ""),
                    "amount": .number(Double(-$0.amount)),
                ]) }),
            ])
        }
        return .object(fields)
    }

    /// Noon UTC on the 15th, in the same month in every zone.
    private static func noon(of month: String) -> Date {
        ISO8601DateFormatter().date(from: "\(month)-15T12:00:00Z") ?? Date()
    }

    private static func minorUnits(_ amount: IntentCurrencyAmount?) -> Int {
        guard let amount else { return 0 }
        return NSDecimalNumber(decimal: amount.amount * 100).intValue
    }

    private static func makeSession(store: LocalFirstActualStore) throws -> ShortcutsBudgetSession {
        guard let defaults = UserDefaults(suiteName: "ActualistTests.\(UUID().uuidString)") else {
            throw OracleReplayError.malformedFixture("no defaults suite")
        }
        let settingsStore = AppSettingsStore(defaults: defaults)
        settingsStore.save(AppSettings(
            localFirstServerURLString: "https://sync.example",
            selectedBudgetID: budgetID,
            selectedBudgetName: "Budget",
            selectedLocalFirstFileID: "file-1",
            selectedLocalFirstGroupID: budgetID
        ))
        let appState = AppState(
            settingsStore: settingsStore,
            keychain: KeychainStore(service: UUID().uuidString, account: "token", backend: FakeKeychainBackend()),
            localFirstStore: store
        )
        return ShortcutsBudgetSession(appState: appState)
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
