import Foundation
import GRDB
@testable import Actualist

/// Replays the Transactions edit contract through the production store paths: the editor view model
/// for a single edit, `deleteTransactionAndRefresh`, `categorizeTransactionsAndRefresh` and the
/// selection batch review and commit. Each case seeds a starter budget with the creation world plus
/// the rows Actual held before the call, and compares the stored transactions and payees afterwards
/// and the effective writes: the net cell writes whose value differs from the seeded cell (a row the
/// call creates starts with every cell null). The compared and excluded parts are documented in
/// `scripts/transactions-parity/README.md`.
@MainActor
enum TransactionEditOracleReplay {
    private static let budgetID = "budget"
    private static let sortOrderToken = "<sort-order>"
    private static let ruleJSONColumns: Set<String> = ["conditions", "actions"]
    private static let mintedRoles = [
        "transactions": "txn-paired", "payees": "payee-new", "payee_mapping": "payee-new", "rules": "rule-new",
    ]

    private struct Cell {
        let dataset: String
        let row: String
        let column: String
        let value: OracleValue
    }

    /// Seeded rows by table and id; each row maps column to value.
    private typealias Tables = [String: [String: [String: OracleValue]]]

    // MARK: Expected

    static func expected(_ entry: [String: Any]) throws -> OracleValue {
        let cells = try OracleJSON.objects(entry["expected"], "expected").map { message in
            Cell(
                dataset: try OracleJSON.string(message, "dataset"),
                row: try OracleJSON.string(message, "row"),
                column: try OracleJSON.string(message, "column"),
                value: try OracleValue(json: message["value"] ?? NSNull())
            )
        }
        return .object([
            "outcome": .string("ok"),
            "rows": .object(try tables(entry["rows"]).mapValues { rows in .object(rows.mapValues(OracleValue.object)) }),
            "writes": effectiveWrites(cells, seeded: try tables(entry["seeded"])),
        ])
    }

    // MARK: Replay

    static func replay(_ entry: [String: Any]) async throws -> OracleValue {
        let permit = await TestFixtureGate.shared.acquire()
        defer { permit.release() }
        let input = try OracleJSON.object(entry["input"], "input")
        let seededJSON = try OracleJSON.object(entry["seeded"], "seeded")
        let seeded = try tables(entry["seeded"])

        let directory = FileManager.default.temporaryDirectory
            .appending(path: "TransactionEditReplay-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try await OracleReplayDatabase.starter(
            at: directory.appending(path: "db.sqlite"), localNodeID: "node1"
        )
        try await seed(database, rows: seededJSON)

        let keychain = KeychainStore(service: UUID().uuidString, account: "token", backend: FakeKeychainBackend())
        let store = LocalFirstActualStore(keychain: keychain)
        store.installTestSession(database: database, budgetID: budgetID)

        var outcome = "ok"
        do {
            switch try OracleJSON.string(entry, "kind") {
            case "update":
                try await update(input, store: store, keychain: keychain)
            case "delete":
                try await delete(input, store: store)
            case "batch":
                try await batch(input, store: store)
            default:
                throw OracleReplayError.malformedFixture("unknown kind in \(try OracleJSON.string(entry, "id"))")
            }
        } catch let error as OracleReplayError {
            throw error
        } catch {
            outcome = "refused: \(error)"
        }

        let messages = try await database.pendingLocalSyncMessages(limit: 100_000).map(\.message)
        let aliases = mintedAliases(messages, seeded: seeded)
        let cells = messages.map { message in
            Cell(
                dataset: message.dataset,
                row: aliases[message.row] ?? message.row,
                column: message.column,
                value: OracleWriteReplay.aliased(ReplayNormalizer.parse(message.serializedValue), aliases)
            )
        }
        return .object([
            "outcome": .string(outcome),
            "rows": OracleWriteReplay.aliased(try await storedRows(database), aliases).rekeyed(aliases),
            "writes": effectiveWrites(cells, seeded: seeded),
        ])
    }

    // MARK: Actions

    /// Drives the editor as its screen does: load the stored row, apply each changed field through
    /// the view model (a payee pick also runs the rule preview), save, and confirm the reconciled
    /// warning when the save asks for it.
    private static func update(
        _ input: [String: Any],
        store: LocalFirstActualStore,
        keychain: KeychainStore
    ) async throws {
        let target = try OracleJSON.string(input, "target")
        let changes = try OracleJSON.object(input["changes"], "changes")
        let repository = store.transactions
        guard let baseline = try await repository.fetchTransaction(budgetID: budgetID, id: target) else {
            throw OracleReplayError.malformedFixture("no seeded row \(target)")
        }
        let model = TransactionEditorViewModel(editing: baseline, payeeName: baseline.payeeName ?? baseline.importedPayee)
        let month = YearMonth(date: model.date).rawValue
        model.apply(try await repository.editorOptions(budgetID: budgetID, month: month), loadedMonth: month)

        if let accountID = changes["account"] as? String {
            model.selectAccount(try require(model.accounts.first { $0.id == accountID }, accountID))
        }
        if let name = input["newPayeeName"] as? String {
            model.useCustomPayee(name)
            await model.previewRules(budgetID: budgetID, repository: repository)
        } else if let payee = changes["payee"] {
            if let payeeID = payee as? String {
                model.selectPayee(try require(model.payees.first { $0.id == payeeID }, payeeID))
            } else {
                model.useCustomPayee("")
            }
            await model.previewRules(budgetID: budgetID, repository: repository)
        }
        if let amount = OracleJSON.int(changes["amount"]) {
            model.kind = amount < 0 ? .spend : .inflow
            model.setAmountInput(String(abs(amount)))
        }
        if let day = changes["date"] as? String {
            model.date = try require(ActualDateOnly.noonDate(fromDayID: day, timeZone: .autoupdatingCurrent), day)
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
        if let cleared = changes["cleared"] as? Bool {
            model.isCleared = cleared
        }

        if await model.submit(budgetID: budgetID, repository: repository) { return }
        guard model.mutationCoordinator.presentation != nil else {
            throw LocalFirstError.refusedChange(model.errorMessage ?? "the editor did not save")
        }
        let defaults = try require(UserDefaults(suiteName: "ActualistTests.TransactionEdit.\(UUID().uuidString)"), "defaults")
        let settings = AppSettingsStore(defaults: defaults)
        settings.save(AppSettings(selectedBudgetID: budgetID))
        let appState = AppState(settingsStore: settings, keychain: keychain, localFirstStore: store)
        guard await model.confirmReconciledMutation(using: appState) == .saved else {
            throw LocalFirstError.refusedChange(model.errorMessage ?? "the reconciled edit did not save")
        }
    }

    private static func delete(_ input: [String: Any], store: LocalFirstActualStore) async throws {
        for target in try strings(input, "targets") {
            let transaction = try await storedTransaction(target, store: store)
            let review = try await store.reconciliation.reconciledMutationReview(budgetID: budgetID, transactionID: target)
            _ = try await store.transactions.deleteTransactionAndRefresh(
                transaction,
                budgetID: budgetID,
                reconciliationAuthorization: review?.authorization,
                didDelete: {}
            )
        }
    }

    /// `path` picks the screen: the Uncategorized list categorizes through
    /// `categorizeTransactionsAndRefresh`; a selection in a register or Spending reviews and
    /// commits a batch.
    private static func batch(_ input: [String: Any], store: LocalFirstActualStore) async throws {
        let ids = try strings(input, "select")
        let operation = try OracleJSON.string(input, "operation")
        if input["path"] as? String == "uncategorized" {
            var transactions: [ActualTransaction] = []
            var authorizations: [String: ReconciledTransactionMutationAuthorization] = [:]
            for id in ids {
                transactions.append(try await storedTransaction(id, store: store))
                authorizations[id] = try await store.reconciliation
                    .reconciledMutationReview(budgetID: budgetID, transactionID: id)?.authorization
            }
            _ = try await store.transactions.categorizeTransactionsAndRefresh(
                transactions,
                categoryID: try OracleJSON.string(input, "category"),
                budgetID: budgetID,
                reconciliationAuthorizations: authorizations,
                didUpdate: {}
            )
            return
        }
        var selected: [TransferSelectionRow] = []
        if operation == "make-transfer" {
            for id in ids { selected.append(TransferSelectionRow(try await storedTransaction(id, store: store))) }
        }
        let intent: TransactionBatchIntent = switch operation {
        case "categorize": .categorize(categoryID: input["category"] as? String)
        case "clear": .clear
        case "delete": .delete
        case "make-transfer": .makeTransfer(selected: selected)
        default: throw OracleReplayError.malformedFixture("unknown batch operation \(operation)")
        }
        let review = try await store.transactionCommands.reviewTransactionBatch(
            context: TransactionSelectionContext(
                budgetID: budgetID,
                sessionGeneration: store.budgetSessionGeneration,
                scope: .spending,
                querySignature: TransactionFeedQuery().signature
            ),
            intent: intent,
            selections: try ids.map { id in
                try require(TransactionSelectionIdentity(transactionID: id, familyRootID: id, role: .root), id)
            }
        )
        _ = try await store.transactionCommands.commitTransactionBatch(
            review: review, authorization: review.authorization
        )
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

    // MARK: Comparison form

    private static func tables(_ value: Any?) throws -> Tables {
        var result: Tables = [:]
        for (table, rows) in try OracleJSON.object(value, "rows") {
            var byID: [String: [String: OracleValue]] = [:]
            for row in try OracleJSON.objects(rows, table) {
                byID[try OracleJSON.string(row, "id")] = try row.mapValues { try OracleValue(json: $0) }
            }
            result[table] = byID
        }
        return result
    }

    /// The last value per cell, kept only where it differs from the seeded cell, keyed
    /// `dataset.row.column`. `sort_order` compares by presence (Actual's is its frozen clock), and a
    /// rule's stored JSON compares as parsed values, not as text.
    private static func effectiveWrites(_ cells: [Cell], seeded: Tables) -> OracleValue {
        var last: [String: Cell] = [:]
        for cell in cells {
            last["\(cell.dataset).\(cell.row).\(cell.column)"] = cell
        }
        return .object(last.compactMapValues { cell in
            guard cell.value != (seeded[cell.dataset]?[cell.row]?[cell.column] ?? .null) else { return nil }
            if cell.column == "sort_order" { return .string(sortOrderToken) }
            if cell.dataset == "rules", ruleJSONColumns.contains(cell.column),
               case .string(let text) = cell.value,
               let json = try? JSONSerialization.jsonObject(with: Data(text.utf8)),
               let parsed = try? OracleValue(json: json) {
                return parsed
            }
            return cell.value
        })
    }

    /// Names each minted id by the table it lands in, as the generator does.
    private static func mintedAliases(_ messages: [ActualSyncDecodedMessage], seeded: Tables) -> [String: String] {
        let known = Set(seeded.values.flatMap(\.keys))
        var aliases: [String: String] = [:]
        for message in messages where !known.contains(message.row) && aliases[message.row] == nil {
            guard let role = mintedRoles[message.dataset] else { continue }
            let taken = aliases.values.filter { $0 == role || $0.hasPrefix("\(role)-") }.count
            aliases[message.row] = taken == 0 ? role : "\(role)-\(taken + 1)"
        }
        return aliases
    }

    // MARK: Database

    private static func storedRows(_ database: BudgetDatabase) async throws -> OracleValue {
        let queue = await database.queue
        return try await queue.read { db -> OracleValue in
            func table(_ sql: String) throws -> OracleValue {
                var rows: [String: OracleValue] = [:]
                for row in try Row.fetchAll(db, sql: sql) {
                    rows[row["id"]] = .object(Dictionary(uniqueKeysWithValues: row.columnNames.map { name in
                        (name, OracleValue.databaseValue(row[name]))
                    }))
                }
                return .object(rows)
            }
            return .object([
                "transactions": try table("""
                    SELECT id, acct, date, amount, description, category, notes, cleared, reconciled,
                           transferred_id, schedule, tombstone, isParent, isChild, starting_balance_flag, imported_description
                    FROM transactions
                    """),
                "payees": try table("SELECT id, name, transfer_acct, tombstone FROM payees"),
            ])
        }
    }

    private struct SeedRow: Sendable {
        let sql: String
        let values: [DatabaseValue]
    }

    /// The creation world plus the edit cases' extra category, with payees, rules and transactions exactly
    /// as Actual held them before the call.
    private static func seed(_ database: BudgetDatabase, rows: [String: Any]) async throws {
        var insertions: [SeedRow] = []
        for table in ["payees", "transactions", "rules", "categories", "category_mapping", "schedules"] {
            if !["payees", "transactions"].contains(table), rows[table] == nil { continue }
            for row in try OracleJSON.objects(rows[table], table) {
                let columns = row.keys.sorted()
                let placeholders = Array(repeating: "?", count: columns.count).joined(separator: ", ")
                insertions.append(SeedRow(
                    sql: "INSERT OR REPLACE INTO \(table) (\(columns.joined(separator: ", "))) VALUES (\(placeholders))",
                    values: try columns.map { try OracleWriteReplay.seedValue(row[$0] ?? NSNull(), column: "\(table).\($0)") }
                ))
            }
        }
        let seedRows = insertions
        let world = TransactionCreateOracleReplay.worldSQL
        let queue = await database.queue
        try await queue.write { db in
            try db.execute(sql: world)
            try db.execute(sql: """
                INSERT INTO categories (id, name, is_income, cat_group, sort_order, tombstone)
                    VALUES ('category-fun', 'Fun', 0, 'group-oracle', 32768, 0);
                INSERT INTO category_mapping (id, transferId) VALUES ('category-fun', 'category-fun');
                DELETE FROM payee_mapping; DELETE FROM payees;
                """)
            for row in seedRows {
                try db.execute(sql: row.sql, arguments: StatementArguments(row.values as [any DatabaseValueConvertible]))
            }
            try db.execute(sql: "INSERT INTO payee_mapping (id, targetId) SELECT id, id FROM payees")
        }
    }
}

private extension OracleValue {
    /// A rows object keyed by table then row id, with minted row ids renamed in the keys too.
    func rekeyed(_ aliases: [String: String]) -> OracleValue {
        guard case .object(let tables) = self else { return self }
        return .object(tables.mapValues { table in
            guard case .object(let rows) = table else { return table }
            return .object(Dictionary(uniqueKeysWithValues: rows.map { (aliases[$0.key] ?? $0.key, $0.value) }))
        })
    }
}
