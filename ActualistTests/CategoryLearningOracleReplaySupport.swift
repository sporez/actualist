import Foundation
import GRDB
@testable import Actualist

/// Replays the category learning contract through the production paths that learn a payee's category
/// rule: the transaction editor view model, the store's categorize and delete commands, the
/// reconciliation adjustment and the schedule post. Each case seeds a starter budget with exactly the
/// rows and rules Actual held before the call, then compares the stored rules, the effective rule
/// writes and the transaction rows. The compared and excluded parts are documented in
/// `scripts/category-learning-parity/README.md`.
@MainActor
enum CategoryLearningOracleReplay {
    private static let budgetID = "budget"
    private static let oracleToday = "2017-01-01"
    private static let ruleColumns = ["stage", "conditions_op", "conditions", "actions", "tombstone"]
    private static let jsonColumns: Set<String> = ["conditions", "actions"]
    /// Seeded tables, as the generator records them.
    private static let seededTables = [
        "accounts", "category_groups", "categories", "category_mapping", "payees", "payee_mapping",
        "transactions", "rules", "preferences", "schedules", "schedules_next_date", "schedules_json_paths",
    ]

    private struct Cell {
        let row: String
        let column: String
        let value: OracleValue
    }

    /// Rules by id; each rule maps column to its comparison value.
    private typealias Rules = [String: [String: OracleValue]]

    // MARK: Expected

    static func expected(_ entry: [String: Any]) throws -> OracleValue {
        let rows = try OracleJSON.object(entry["rows"], "rows")
        let seeded = try rules(OracleJSON.object(entry["seeded"], "seeded")["rules"])
        let cells = try OracleJSON.objects(entry["expected"], "expected").map { message in
            Cell(
                row: try OracleJSON.string(message, "row"),
                column: try OracleJSON.string(message, "column"),
                value: try comparable(
                    try OracleValue(json: message["value"] ?? NSNull()),
                    column: try OracleJSON.string(message, "column")
                )
            )
        }
        var transactions: [String: OracleValue] = [:]
        for row in try OracleJSON.objects(rows["transactions"], "rows.transactions") {
            transactions[try OracleJSON.string(row, "id")] = .object(try row.mapValues { try OracleValue(json: $0) })
        }
        return .object([
            "outcome": .string("ok"),
            "rules": .object(try rules(rows["rules"]).mapValues(OracleValue.object)),
            "ruleWrites": effectiveWrites(cells, seeded: seeded),
            "transactions": .object(transactions),
        ])
    }

    // MARK: Replay

    static func replay(_ entry: [String: Any]) async throws -> OracleValue {
        let permit = await OracleReplayGate.shared.acquire()
        defer { permit.release() }
        let input = try OracleJSON.object(entry["input"], "input")
        let call = try OracleJSON.object(input["call"], "call")
        let seededJSON = try OracleJSON.object(entry["seeded"], "seeded")
        // A today-relative case moves every transaction day with the replay's clock, because the
        // window's upper bound and the reconciliation adjustment are dated from today.
        let offset: Int = input["todayRelative"] as? Bool == true
            ? try require(ActualDateOnly.dayDistance(from: oracleToday, to: ActualDateOnly.today()), "day offset")
            : 0

        let directory = FileManager.default.temporaryDirectory
            .appending(path: "CategoryLearningReplay-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try await OracleReplayDatabase.starter(
            at: directory.appending(path: "db.sqlite"), localNodeID: "node1"
        )
        let insertionOrder = try OracleJSON.objects(
            OracleJSON.object(input["seed"], "input.seed")["rows"], "input.seed.rows"
        ).map { try OracleJSON.string($0, "id") }
        try await seed(database, tables: seededJSON, insertionOrder: insertionOrder, offset: offset)

        let store = LocalFirstActualStore(
            keychain: KeychainStore(service: UUID().uuidString, account: "token", backend: FakeKeychainBackend())
        )
        store.openedBudgetID = budgetID
        store.database = database

        var outcome = "ok"
        do {
            try await perform(call, offset: offset, store: store, database: database)
        } catch let error as OracleReplayError {
            throw error
        } catch {
            outcome = "refused: \(error)"
        }

        let seededRules = try rules(seededJSON["rules"])
        var storedRules = try await readRules(database)
        let ruleAliases = mintedRuleAliases(storedRules, seeded: seededRules)
        storedRules = Dictionary(uniqueKeysWithValues: storedRules.map { (ruleAliases[$0.key] ?? $0.key, $0.value) })
        let cells = try await database.pendingLocalSyncMessages(limit: 100_000).map(\.message)
            .filter { $0.dataset == "rules" }
            .map { message in
                Cell(
                    row: ruleAliases[message.row] ?? message.row,
                    column: message.column,
                    value: try comparable(ReplayNormalizer.parse(message.serializedValue), column: message.column)
                )
            }
        let seededTransactions = Set(try OracleJSON.objects(seededJSON["transactions"], "transactions").map {
            try OracleJSON.string($0, "id")
        })
        let transactions = try await readTransactions(database, offset: offset)
        return .object([
            "outcome": .string(outcome),
            "rules": .object(storedRules.mapValues(OracleValue.object)),
            "ruleWrites": effectiveWrites(cells, seeded: seededRules),
            "transactions": .object(aliasedTransactions(transactions, seeded: seededTransactions, call: call)),
        ])
    }

    // MARK: Calls

    private static func perform(
        _ call: [String: Any],
        offset: Int,
        store: LocalFirstActualStore,
        database: BudgetDatabase
    ) async throws {
        let repository = store.transactions
        switch try OracleJSON.string(call, "kind") {
        case "add":
            try await add(OracleJSON.object(call["add"], "add"), offset: offset, store: store)
        case "split-add":
            try await addSplit(call, offset: offset, store: store)
        case "update":
            try await update(
                try OracleJSON.string(call, "target"),
                changes: OracleJSON.object(call["changes"], "changes"),
                store: store
            )
        case "split-child":
            try await categorizeSplitChild(call, store: store)
        case "split-edit":
            try await editSplit(call, store: store)
        case "categorize":
            _ = try await repository.categorizeTransactionAndRefresh(
                try await storedTransaction(try OracleJSON.string(call, "target"), store: store),
                categoryID: try OracleJSON.string(call, "category"),
                budgetID: budgetID,
                didUpdate: {}
            )
        case "categorize-many":
            try await categorizeManyLearning(call, store: store, database: database)
        case "delete":
            for id in try strings(call, "targets") {
                _ = try await repository.deleteTransactionAndRefresh(
                    try await storedTransaction(id, store: store), budgetID: budgetID, didDelete: {}
                )
            }
        case "reconcile-adjustment":
            // The seeded account has no cleared rows, so the statement balance is the difference.
            _ = try await store.reconciliation.createReconciliationAdjustmentAndRefresh(
                budgetID: budgetID,
                accountID: try OracleJSON.string(call, "account"),
                targetBalance: try require(OracleJSON.int(call["difference"]), "difference")
            )
        case "schedule-post":
            try await postSchedule(
                try OracleJSON.string(call, "schedule"), automatic: call["automatic"] as? Bool == true, database: database
            )
        case let kind:
            throw OracleReplayError.malformedFixture("unknown call \(kind)")
        }
    }

    /// Several rows learned from in one call, as the API and the importers send them. No screen does
    /// (Actual's batch edit learns nothing), so the rows are named to the write core every learning
    /// write goes through, which is what a split's lines reach it as.
    private static func categorizeManyLearning(
        _ call: [String: Any],
        store: LocalFirstActualStore,
        database: BudgetDatabase
    ) async throws {
        var selected: [ActualTransaction] = []
        for id in try strings(call, "targets") {
            selected.append(try await storedTransaction(id, store: store))
        }
        let categoryID = try OracleJSON.string(call, "category")
        let selection = try CategorizeSelection(selected, categoryID: categoryID)
        _ = try await database.commitUserActionPlan(source: .ui) { database, db in
            var builder = LocalFirstSyncMessageBuilder()
            var messages: [ActualSyncDecodedMessage] = []
            for id in selection.transactionIDs {
                messages += try TransactionEditSQL.categorizeTransactionMessages(
                    transactionID: id, categoryID: categoryID, builder: &builder, in: database, db: db
                )
            }
            return UserActionPlan(
                drafts: messages,
                descriptor: selection.descriptor,
                learningTransactionIDs: Set(selection.transactionIDs),
                outcome: ()
            )
        }
    }

    /// The Add Transaction sheet: pick the account and payee (which previews the rules), then the
    /// amount, date and category, and save.
    private static func add(_ input: [String: Any], offset: Int, store: LocalFirstActualStore) async throws {
        let day = try shifted(try OracleJSON.string(input, "date"), by: offset)
        let model = try await editor(TransactionEditorViewModel(), day: day, store: store)
        let accountID = try OracleJSON.string(input, "account")
        model.selectAccount(try require(model.accounts.first { $0.id == accountID }, accountID))
        if let payeeID = input["payee"] as? String {
            model.selectPayee(try require(model.payees.first { $0.id == payeeID }, payeeID))
            await model.previewRules(budgetID: budgetID, repository: store.transactions)
        }
        let amount = try require(OracleJSON.int(input["amount"]), "amount")
        model.kind = amount < 0 ? .spend : .inflow
        model.setAmountInput(String(abs(amount)))
        model.date = try noon(day)
        if let categoryID = input["category"] as? String {
            // The sheet offers no category on an off-budget account; the view model ignores the pick.
            model.selectCategory(try require(model.categories.first { $0.id == categoryID }, categoryID))
        } else {
            model.clearCategory()
        }
        try await submit(model, store: store)
    }

    private static func addSplit(_ call: [String: Any], offset: Int, store: LocalFirstActualStore) async throws {
        let day = try shifted(try OracleJSON.string(call, "date"), by: offset)
        let model = try await editor(TransactionEditorViewModel(), day: day, store: store)
        let accountID = try OracleJSON.string(call, "account")
        model.selectAccount(try require(model.accounts.first { $0.id == accountID }, accountID))
        let children = try OracleJSON.objects(call["children"], "children")
        let total = try children.reduce(0) { $0 + (try require(OracleJSON.int($1["amount"]), "child amount")) }
        model.kind = total < 0 ? .spend : .inflow
        model.setAmountInput(String(abs(total)))
        model.date = try noon(day)
        model.beginSplit()
        let payeeID = try OracleJSON.string(call, "payee")
        model.selectPayee(try require(model.payees.first { $0.id == payeeID }, payeeID))
        let rows = model.splitRows
        guard rows.count == children.count else {
            throw OracleReplayError.malformedFixture("the split editor has \(rows.count) rows")
        }
        for (row, child) in zip(rows, children) {
            let amount = try require(OracleJSON.int(child["amount"]), "child amount")
            let categoryID = try OracleJSON.string(child, "category")
            model.setSplitAmount(rowID: row.id, value: String(abs(amount)))
            model.setSplitCategory(rowID: row.id, categoryID: categoryID, name: categoryID)
            model.selectSplitPayee(rowID: row.id, payeeID: payeeID)
        }
        try await submit(model, store: store)
    }

    /// The edit sheet on a stored row: apply each changed field through the view model and save.
    private static func update(_ target: String, changes: [String: Any], store: LocalFirstActualStore) async throws {
        let baseline = try await storedTransaction(target, store: store)
        let model = try await editor(
            TransactionEditorViewModel(editing: baseline, payeeName: baseline.payeeName ?? baseline.importedPayee),
            day: nil,
            store: store
        )
        if let payeeID = changes["payee"] as? String {
            model.selectPayee(try require(model.payees.first { $0.id == payeeID }, payeeID))
            await model.previewRules(budgetID: budgetID, repository: store.transactions)
        }
        if let category = changes["category"] {
            if let categoryID = category as? String {
                model.selectCategory(try require(model.categories.first { $0.id == categoryID }, categoryID))
            } else {
                model.clearCategory()
            }
        }
        if let notes = changes["notes"] as? String {
            model.notes = notes
        }
        try await submit(model, store: store)
    }

    private static func categorizeSplitChild(_ call: [String: Any], store: LocalFirstActualStore) async throws {
        let parent = try await storedTransaction(try OracleJSON.string(call, "parent"), store: store)
        let model = try await editor(
            TransactionEditorViewModel(editing: parent, payeeName: parent.payeeName), day: nil, store: store
        )
        let target = try OracleJSON.string(call, "target")
        let categoryID = try OracleJSON.string(call, "category")
        let row = try require(model.splitRows.first { $0.transactionID == target }, target)
        model.setSplitCategory(rowID: row.id, categoryID: categoryID, name: categoryID)
        try await submit(model, store: store)
    }

    /// The edit sheet on a stored split: change line amounts, add a line or change the parent's
    /// payee, and save.
    private static func editSplit(_ call: [String: Any], store: LocalFirstActualStore) async throws {
        let parent = try await storedTransaction(try OracleJSON.string(call, "parent"), store: store)
        let model = try await editor(
            TransactionEditorViewModel(editing: parent, payeeName: parent.payeeName), day: nil, store: store
        )
        if let payeeID = call["payee"] as? String {
            model.selectPayee(try require(model.payees.first { $0.id == payeeID }, payeeID))
        }
        if let total = OracleJSON.int(call["total"]) {
            model.setAmountInput(String(abs(total)))
        }
        for (lineID, value) in call["amounts"] as? [String: Any] ?? [:] {
            let row = try require(model.splitRows.first { $0.transactionID == lineID }, lineID)
            model.setSplitAmount(rowID: row.id, value: String(abs(try require(OracleJSON.int(value), lineID))))
        }
        if let line = call["add"] as? [String: Any] {
            model.addSplit()
            let row = try require(model.splitRows.last, "added line")
            let categoryID = try OracleJSON.string(line, "category")
            model.selectSplitPayee(rowID: row.id, payeeID: try OracleJSON.string(line, "payee"))
            model.setSplitAmount(rowID: row.id, value: String(abs(try require(OracleJSON.int(line["amount"]), "amount"))))
            model.setSplitCategory(rowID: row.id, categoryID: categoryID, name: categoryID)
        }
        try await submit(model, store: store)
    }

    /// The post's database commit with the draft `ScheduleWorkflows` builds: a manual post from the
    /// schedule screen, or (`automatic`) the one the daily run makes. The manual workflow itself
    /// requires a sync with a server first.
    private static func postSchedule(_ scheduleID: String, automatic: Bool, database: BudgetDatabase) async throws {
        let review = try await ScheduleReviewSQL.scheduleMutationReview(
            budgetID: budgetID, scheduleID: scheduleID, in: database
        )
        let today = ActualDateOnly.today()
        let loaded = try await ScheduleSQL.fetchSchedules(budgetID: budgetID, today: today, in: database)
        let detail = try require(loaded.detail(id: scheduleID), scheduleID)
        let postedDay = try require(detail.effectiveNextDate, "next date")
        let draft = TransactionDraft(
            accountID: try require(detail.account.id, "schedule account"),
            date: try noon(postedDay),
            amountMinorUnits: try require(detail.amount.postingAmount, "schedule amount"),
            payeeID: detail.payee.postingPayeeID,
            payeeName: detail.payee.name ?? "",
            categoryID: nil,
            notes: nil,
            cleared: false,
            isTransfer: false,
            scheduleID: detail.id
        )
        _ = try await SchedulePostingSQL.postScheduleOccurrence(
            review: review, draft: draft, transactionID: "txn-new", postedDayID: postedDay, asOf: today,
            source: automatic ? .automatic : .ui, in: database
        )
    }

    private static func editor(
        _ model: TransactionEditorViewModel,
        day: String?,
        store: LocalFirstActualStore
    ) async throws -> TransactionEditorViewModel {
        let month = day.map { String($0.prefix(7)) } ?? YearMonth(date: model.date).rawValue
        model.apply(try await store.transactions.editorOptions(budgetID: budgetID, month: month), loadedMonth: month)
        return model
    }

    private static func submit(_ model: TransactionEditorViewModel, store: LocalFirstActualStore) async throws {
        guard await model.submit(budgetID: budgetID, repository: store.transactions) else {
            throw LocalFirstError.refusedChange(model.errorMessage ?? "the editor did not save")
        }
    }

    private static func storedTransaction(_ id: String, store: LocalFirstActualStore) async throws -> ActualTransaction {
        try require(try await store.transactions.fetchTransaction(budgetID: budgetID, id: id), id)
    }

    private static func require<Value>(_ value: Value?, _ name: String) throws -> Value {
        guard let value else { throw OracleReplayError.malformedFixture("missing \(name)") }
        return value
    }

    private static func strings(_ object: [String: Any], _ key: String) throws -> [String] {
        guard let value = object[key] as? [String] else {
            throw OracleReplayError.malformedFixture("\(key) is not a list of strings")
        }
        return value
    }

    private static func shifted(_ day: String, by offset: Int) throws -> String {
        try require(ActualDateOnly.shiftedDayID(day, byDays: offset), day)
    }

    private static func noon(_ day: String) throws -> Date {
        try require(ActualDateOnly.noonDate(fromDayID: day, timeZone: .autoupdatingCurrent), day)
    }

    // MARK: Comparison form

    private static func rules(_ value: Any?) throws -> Rules {
        var result: Rules = [:]
        for row in try OracleJSON.objects(value, "rules") {
            var columns: [String: OracleValue] = [:]
            for column in ruleColumns {
                columns[column] = try comparable(try OracleValue(json: row[column] ?? NSNull()), column: column)
            }
            result[try OracleJSON.string(row, "id")] = columns
        }
        return result
    }

    /// A rule's stored conditions and actions compare as parsed values, not as text.
    private static func comparable(_ value: OracleValue, column: String) throws -> OracleValue {
        guard jsonColumns.contains(column), case .string(let text) = value else { return value }
        return try OracleValue(json: try JSONSerialization.jsonObject(with: Data(text.utf8)))
    }

    /// The last value per rule cell, kept only where it differs from the seeded cell, keyed
    /// `rule.column`. Every cell of a rule the call creates starts null.
    private static func effectiveWrites(_ cells: [Cell], seeded: Rules) -> OracleValue {
        var last: [String: Cell] = [:]
        for cell in cells {
            last["\(cell.row).\(cell.column)"] = cell
        }
        return .object(last.compactMapValues { cell in
            cell.value == (seeded[cell.row]?[cell.column] ?? .null) ? nil : cell.value
        })
    }

    /// Names a rule the call creates after the payee it is for, as the generator does.
    private static func mintedRuleAliases(_ stored: Rules, seeded: Rules) -> [String: String] {
        var aliases: [String: String] = [:]
        for (id, columns) in stored.sorted(by: { $0.key < $1.key }) where seeded[id] == nil {
            var payee = "unknown"
            if case .array(let conditions)? = columns["conditions"], case .string(let value)? = conditions.first?.field("value") {
                payee = value
            }
            let role = "rule-new-\(payee)"
            let taken = aliases.values.filter { $0 == role || $0.hasPrefix("\(role)#") }.count
            aliases[id] = taken == 0 ? role : "\(role)#\(taken + 1)"
        }
        return aliases
    }

    /// Names each transaction the call mints as the generator does: a split's rows by their
    /// amounts, and otherwise the row in the entered account `txn-new` and any other `txn-paired`.
    private static func aliasedTransactions(
        _ rows: [String: [String: OracleValue]],
        seeded: Set<String>,
        call: [String: Any]
    ) -> [String: OracleValue] {
        let entered = ((call["add"] as? [String: Any])?["account"] ?? call["account"]) as? String
        var result: [String: OracleValue] = [:]
        for (id, columns) in rows {
            var alias = id
            if !seeded.contains(id), id != "txn-new" {
                if columns["isChild"] == .number(1), case .number(let amount)? = columns["amount"] {
                    alias = "txn-new-child-\(Int(abs(amount)))"
                } else if case .string(let account)? = columns["acct"], account == entered {
                    alias = "txn-new"
                } else {
                    alias = "txn-paired"
                }
            }
            var renamed = columns
            renamed["id"] = .string(alias)
            result[result[alias] == nil ? alias : "\(alias)#\(id)"] = .object(renamed)
        }
        return result
    }

    // MARK: Database

    private static func readRules(_ database: BudgetDatabase) async throws -> Rules {
        let queue = await database.queue
        let raw = try await queue.read { db -> [[String: OracleValue]] in
            try Row.fetchAll(db, sql: "SELECT id, stage, conditions_op, conditions, actions, tombstone FROM rules")
                .map { row in
                    Dictionary(uniqueKeysWithValues: row.columnNames.map { ($0, OracleValue.databaseValue(row[$0])) })
                }
        }
        var result: Rules = [:]
        for var columns in raw {
            guard case .string(let id)? = columns.removeValue(forKey: "id") else {
                throw OracleReplayError.malformedFixture("a stored rule has no id")
            }
            for column in jsonColumns {
                columns[column] = try comparable(columns[column] ?? .null, column: column)
            }
            result[id] = columns
        }
        return result
    }

    private static func readTransactions(
        _ database: BudgetDatabase,
        offset: Int
    ) async throws -> [String: [String: OracleValue]] {
        let queue = await database.queue
        let rows = try await queue.read { db -> [[String: OracleValue]] in
            try Row.fetchAll(db, sql: """
                SELECT id, acct, date, amount, description, category,
                       COALESCE(tombstone, 0) AS tombstone, COALESCE(isParent, 0) AS isParent,
                       COALESCE(isChild, 0) AS isChild
                FROM transactions
                """).map { row in
                    Dictionary(uniqueKeysWithValues: row.columnNames.map { ($0, OracleValue.databaseValue(row[$0])) })
                }
        }
        var result: [String: [String: OracleValue]] = [:]
        for var columns in rows {
            guard case .string(let id)? = columns["id"] else {
                throw OracleReplayError.malformedFixture("a stored transaction has no id")
            }
            if offset != 0, case .number(let date)? = columns["date"] {
                let day = try shifted(PackedDate.iso(Int(date)), by: -offset)
                columns["date"] = .number(Double(PackedDate.packed(fromISO: day)))
            }
            result[id] = columns
        }
        return result
    }

    private struct SeedRow: Sendable {
        let sql: String
        let values: [DatabaseValue]
    }

    /// Exactly the rows Actual held before the call, replacing the starter budget's own. The fixture
    /// lists rows by id, so transactions are put back in the case's order, which Actual inserted them
    /// in: a read that left tied rows in scan order must not pass by meeting them already sorted.
    private static func seed(
        _ database: BudgetDatabase,
        tables: [String: Any],
        insertionOrder: [String],
        offset: Int
    ) async throws {
        var insertions: [SeedRow] = []
        for table in seededTables {
            var rows = try OracleJSON.objects(tables[table], table)
            if table == "transactions" {
                // A transfer's second leg is not in the case's rows and goes in last.
                let position = { (row: [String: Any]) in
                    (row["id"] as? String).flatMap(insertionOrder.firstIndex(of:)) ?? insertionOrder.count
                }
                rows.sort { position($0) < position($1) }
            }
            for var row in rows {
                if table == "transactions", offset != 0, let date = OracleJSON.int(row["date"]) {
                    row["date"] = PackedDate.packed(fromISO: try shifted(PackedDate.iso(date), by: offset))
                }
                let columns = row.keys.sorted()
                let names = columns.map { "\"\($0)\"" }.joined(separator: ", ")
                let placeholders = Array(repeating: "?", count: columns.count).joined(separator: ", ")
                insertions.append(SeedRow(
                    sql: "INSERT INTO \(table) (\(names)) VALUES (\(placeholders))",
                    values: try columns.map { try OracleWriteReplay.seedValue(row[$0] ?? NSNull(), column: "\(table).\($0)") }
                ))
            }
        }
        let seedRows = insertions
        let clearing = seededTables.map { "DELETE FROM \($0);" }.joined(separator: " ")
        let queue = await database.queue
        try await queue.write { db in
            try db.execute(sql: clearing)
            for row in seedRows {
                try db.execute(sql: row.sql, arguments: StatementArguments(row.values as [any DatabaseValueConvertible]))
            }
        }
    }
}
