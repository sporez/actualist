import Foundation
import GRDB
@testable import Actualist

/// Replays the split editor contract: what Actual's mobile transaction page shows after each split
/// action and what it stores, and what its register's batch delete stores. Each case seeds the
/// fixture's rows into a starter-schema budget, drives `TransactionEditorViewModel` through the
/// intents the split editor calls, saves through the real store (a delete of the whole transaction
/// goes through `deleteTransactionAndRefresh`), and compares each state and the stored rows. The
/// compared and excluded parts are documented in `scripts/split-editor-parity/README.md`.
@MainActor
enum SplitEditorOracleReplay {
    static let domain = "SplitEditor"
    static let fileName = "split-editor-contract.json"
    static let manifestName = "split-editor-manifest.json"
    private static let budgetID = "budget"
    private static let targetID = "txn"
    /// The state fields both clients have; `op` and the page's footer label are not compared.
    private static let stateKeys = ["closed", "split", "splits", "payee", "category", "account", "remaining", "offersSplit"]
    private static let seededColumns = [
        "id", "acct", "date", "amount", "description", "category", "notes", "cleared", "reconciled",
        "starting_balance_flag", "isParent", "isChild", "parent_id", "transferred_id", "sort_order",
        "error", "tombstone",
    ]

    static func cases() throws -> OracleFixtureCases {
        try OracleFixtureCases(domain: domain, fileName: fileName, outputKey: "expected")
    }

    // MARK: Expected

    static func expected(_ entry: [String: Any]) throws -> OracleValue {
        let expected = try OracleJSON.object(entry["expected"], "expected")
        var fields: [String: OracleValue] = ["unavailable": .array([])]
        if try OracleJSON.string(entry, "client") == "mobile" {
            let states = try OracleJSON.objects(expected["states"], "states")
            fields["unavailable"] = .array(states.compactMap { state in
                guard state["op"] as? String == "save",
                      let offer = state["offers"] as? String, offer != "save" else { return nil }
                return .string("save")
            })
            fields["states"] = .array(try states.map { state in
                var kept: [String: OracleValue] = [:]
                for key in stateKeys {
                    guard let value = state[key] else { continue }
                    kept[key] = try comparable(value)
                }
                return .object(kept)
            })
        }
        if let rows = expected["rows"] as? [String: Any] {
            let confirmations = expected["confirmations"] as? [String] ?? []
            fields["saved"] = flag((expected["sent"] as? Bool) ?? false)
            fields["reconciledWarning"] = flag(confirmations.contains { $0.contains("Reconciled") })
            fields["rows"] = .object(try rows.mapValues { row in
                .object(try OracleJSON.object(row, "row").mapValues(comparable))
            })
        }
        return .object(fields)
    }

    // MARK: Replay

    /// One case's editor, store and what the steps did.
    private struct Session {
        let store: LocalFirstActualStore
        let appState: AppState
        var model: TransactionEditorViewModel
        var closed = false
        var saved = false
        var reconciledWarning = false
        var unavailable: [OracleValue] = []
    }

    static func replay(_ entry: [String: Any], world: [String: Any]) async throws -> OracleValue {
        let permit = await TestFixtureGate.shared.acquire()
        defer { permit.release() }
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "SplitEditorReplay-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try await OracleReplayDatabase.starter(
            at: directory.appending(path: "db.sqlite"), localNodeID: "node1"
        )
        let seededRows = try OracleJSON.objects(entry["seeded"], "seeded")
        try await seed(database, world: world, rows: seededRows)

        let keychain = KeychainStore(service: UUID().uuidString, account: "token", backend: FakeKeychainBackend())
        let store = LocalFirstActualStore(keychain: keychain)
        store.installTestSession(database: database, budgetID: budgetID)
        let defaults = try require(UserDefaults(suiteName: "ActualistTests.SplitEditor.\(UUID().uuidString)"), "defaults")
        let settings = AppSettingsStore(defaults: defaults)
        settings.save(AppSettings(selectedBudgetID: budgetID))
        let appState = AppState(settingsStore: settings, keychain: keychain, localFirstStore: store)

        let client = try OracleJSON.string(entry, "client")
        let newTransaction = entry["newTransaction"] as? [String: Any]
        var session: Session
        if let newTransaction {
            session = Session(store: store, appState: appState, model: TransactionEditorViewModel())
            try await add(newTransaction, world: world, session: session)
        } else {
            session = Session(store: store, appState: appState, model: try await openFromSpending(appState: appState))
        }
        if let message = session.model.errorMessage {
            throw OracleReplayError.malformedFixture("the editor did not load: \(message)")
        }

        var states = [state(session, world: world)]
        let steps = try OracleJSON.objects(entry["steps"], "steps")
        for step in steps {
            if client == "desktop" {
                try await batchDelete(step, session: &session)
            } else {
                try await perform(step, session: &session)
                states.append(state(session, world: world))
            }
        }

        var fields: [String: OracleValue] = ["unavailable": .array(session.unavailable)]
        if client == "mobile" {
            fields["states"] = .array(states)
        }
        let expected = try OracleJSON.object(entry["expected"], "expected")
        if expected["rows"] is [String: Any] {
            fields["saved"] = flag(session.saved)
            fields["reconciledWarning"] = flag(session.reconciledWarning)
            fields["rows"] = try await storedRows(database, seededIDs: Set(seededRows.compactMap { $0["id"] as? String }))
        }
        return .object(fields)
    }

    // MARK: Actions

    /// Tapping the row in Spending: the feed's own projection names the payee and category, and the
    /// editor session loads the options.
    private static func openFromSpending(appState: AppState) async throws -> TransactionEditorViewModel {
        let repository = appState.transactionRepository
        let feed = AccountTransactionsViewModel(scope: .spending)
        await feed.loadLocal(budgetID: budgetID, repository: repository)
        let rows = feed.displayState(
            budgetID: budgetID, repository: repository, pendingNewTransactionIDs: [], privacyModeEnabled: false
        ).groups.flatMap(\.rows)
        let row = try require(rows.first { $0.transaction.id == targetID }, "\(targetID) in Spending")
        let presenter = RootTransactionEditorPresenter()
        feed.showEditor(for: row.transaction, using: appState, presenter: presenter)
        let editor = try require(presenter.presentation, "the editor")
        await editor.prepare(using: appState)
        return editor.model
    }

    /// The add screen as a user fills it: load, then amount, account, payee, category and note.
    private static func add(_ entry: [String: Any], world: [String: Any], session: Session) async throws {
        let model = session.model
        let day = try OracleJSON.string(world, "date")
        model.date = try require(ActualDateOnly.noonDate(fromDayID: day, timeZone: .autoupdatingCurrent), day)
        await model.load(using: session.appState, prefilledAccount: nil)
        let accountID = try OracleJSON.string(entry, "account")
        model.selectAccount(try require(model.accounts.first { $0.id == accountID }, accountID))
        let amount = try require(OracleJSON.int(entry["amount"]), "amount")
        model.kind = amount > 0 ? .inflow : .spend
        model.setAmountInput(String(abs(amount)))
        if let payeeID = entry["payee"] as? String {
            model.selectPayee(try require(model.payees.first { $0.id == payeeID }, payeeID))
            await model.previewRules(budgetID: budgetID, repository: session.store.transactions)
        }
        if let categoryID = entry["category"] as? String {
            model.selectCategory(try require(model.categories.first { $0.id == categoryID }, categoryID))
        }
        model.notes = try OracleJSON.string(entry, "notes")
    }

    /// Each step calls what the screen's control calls. A step whose control Actualist does not
    /// offer is recorded as unavailable instead.
    private static func perform(_ step: [String: Any], session: inout Session) async throws {
        let model = session.model
        let operation = try OracleJSON.string(step, "op")
        func unavailable(_ session: inout Session) {
            session.unavailable.append(.string(operation))
        }
        func row() -> TransactionSplitEditorRow? {
            guard let index = OracleJSON.int(step["index"]), model.splitRows.indices.contains(index) else { return nil }
            return model.splitRows[index]
        }

        switch operation {
        case "split":
            guard model.offersSplit else { return unavailable(&session) }
            model.beginSplit()
        case "addSplit":
            guard model.isSplit else { return unavailable(&session) }
            model.addSplit()
        case "childAmount":
            guard let target = row() else { return unavailable(&session) }
            let value = try require(OracleJSON.int(step["value"]), "value")
            model.setSplitAmount(rowID: target.id, value: String(abs(value)))
            if let current = model.splitRows.first(where: { $0.id == target.id }),
               value != 0, (current.amountMinorUnits < 0) != (value < 0) {
                model.toggleSplitSign(rowID: target.id)
            }
        case "childNotes":
            guard let target = row() else { return unavailable(&session) }
            model.setSplitNotes(rowID: target.id, notes: try OracleJSON.string(step, "value"))
        case "childCategory":
            guard let target = row(), model.splitCategoryLabel(for: target) == nil else { return unavailable(&session) }
            if let categoryID = step["value"] as? String {
                let category = try require(model.categories.first { $0.id == categoryID }, categoryID)
                model.setSplitCategory(rowID: target.id, categoryID: categoryID, name: category.name)
            } else {
                model.setSplitCategory(rowID: target.id, categoryID: nil, name: nil)
            }
        case "childPayee":
            guard let target = row() else { return unavailable(&session) }
            model.selectSplitPayee(rowID: target.id, payeeID: try OracleJSON.string(step, "value"))
        case "deleteChild":
            guard let target = row(), model.canRemoveSplitRow else { return unavailable(&session) }
            model.removeSplit(rowID: target.id)
        case "parentPayee":
            let payeeID = try OracleJSON.string(step, "value")
            model.selectPayee(try require(model.payees.first { $0.id == payeeID }, payeeID))
            await model.previewRules(budgetID: budgetID, repository: session.store.transactions)
        case "parentCategory":
            let categoryID = try OracleJSON.string(step, "value")
            model.selectCategory(try require(model.categories.first { $0.id == categoryID }, categoryID))
        case "account":
            let accountID = try OracleJSON.string(step, "value")
            model.selectAccount(try require(model.accounts.first { $0.id == accountID }, accountID))
        case "parentNotes":
            model.notes = try OracleJSON.string(step, "value")
        case "cleared":
            await model.requestClearedChange(try require(step["value"] as? Bool, "value"), using: session.appState)
        case "save":
            try await save(&session)
        case "deleteTransaction":
            try await delete(targetID, session: &session)
        default:
            throw OracleReplayError.malformedFixture("unknown step \(operation)")
        }
    }

    private static func save(_ session: inout Session) async throws {
        let model = session.model
        guard model.canSave else {
            session.unavailable.append(.string("save"))
            return
        }
        if await model.submit(budgetID: budgetID, repository: session.store.transactions) {
            session.saved = true
            session.closed = true
            return
        }
        guard model.mutationCoordinator.presentation != nil else {
            throw LocalFirstError.refusedChange(model.errorMessage ?? "the editor did not save")
        }
        session.reconciledWarning = true
        guard await model.confirmReconciledMutation(using: session.appState) == .saved else {
            throw LocalFirstError.refusedChange(model.errorMessage ?? "the reconciled edit did not save")
        }
        session.saved = true
        session.closed = true
    }

    private static func delete(_ id: String, session: inout Session) async throws {
        let repository = session.store.transactions
        let transaction = try require(try await repository.fetchTransaction(budgetID: budgetID, id: id), id)
        let review = try await session.store.reconciliation.reconciledMutationReview(budgetID: budgetID, transactionID: id)
        session.reconciledWarning = review != nil
        _ = try await repository.deleteTransactionAndRefresh(
            transaction,
            budgetID: budgetID,
            reconciliationAuthorization: review?.authorization,
            didDelete: {}
        )
        session.saved = true
        session.closed = true
    }

    /// Register deletion is a batch command: it can leave a family out of balance.
    private static func batchDelete(_ step: [String: Any], session: inout Session) async throws {
        let ids = try require(step["ids"] as? [String], "ids")
        var selections: [TransactionSelectionIdentity] = []
        for id in ids {
            let row = try require(try await session.store.transactions.fetchTransaction(budgetID: budgetID, id: id), id)
            selections.append(try require(TransactionSelectionIdentity(transaction: row), id))
        }
        let context = TransactionSelectionContext(
            budgetID: budgetID,
            sessionGeneration: session.store.budgetSessionGeneration,
            scope: .spending,
            querySignature: TransactionFeedQuery().signature
        )
        let commands = session.store.transactionCommands
        let review = try await commands.reviewTransactionBatch(context: context, intent: .delete, selections: selections)
        session.reconciledWarning = review.authorization != nil
        let outcome = try await commands.commitTransactionBatch(review: review, authorization: review.authorization)
        session.saved = !outcome.receipt.changedTransactionIDs.isEmpty
    }

    // MARK: Comparison form

    private static func state(_ session: Session, world: [String: Any]) -> OracleValue {
        guard !session.closed else { return .object(["closed": flag(true)]) }
        let model = session.model
        let account = model.accounts.first { $0.id == model.selectedAccountID }
        let offBudget = account?.offbudget ?? false
        let payee = model.payees.first { $0.id == model.selectedPayeeID }
        let split = model.isSplit
        let category: String? = if split {
            nil
        } else if payee?.transferAccount != nil, model.isCategoryReadOnly {
            "@transfer"
        } else if offBudget, model.isCategoryReadOnly {
            "@off-budget"
        } else {
            model.selectedCategoryID
        }
        // While split, Actual titles the transaction "Split" unless its payee is a transfer.
        let shownPayee = split && payee?.transferAccount == nil ? nil : model.selectedPayeeID
        let remaining = split
            ? SplitRemainingPresentation.displayedCents(
                remaining: model.splitRemainingCents, parentSignedAmount: model.signedAmountCents
            )
            : 0
        return .object([
            "closed": flag(false),
            "split": flag(split),
            "splits": .array(model.splitRows.map { row in
                .object([
                    "amount": .number(Double(row.amountMinorUnits)),
                    "payee": text(row.payeeID),
                    "category": text(shownCategory(row, model: model)),
                    "notes": .string(row.displayNotes),
                ])
            }),
            "payee": text(shownPayee),
            "category": text(category),
            "account": text(model.selectedAccountID),
            "remaining": .number(Double(remaining)),
            "offersSplit": flag(model.offersSplit),
        ])
    }

    private static func shownCategory(_ row: TransactionSplitEditorRow, model: TransactionEditorViewModel) -> String? {
        switch model.splitCategoryLabel(for: row) {
        case .accountTransfer?: "@transfer"
        case .offBudget?: "@off-budget"
        default: row.categoryID
        }
    }

    /// The stored rows in the generator's comparison form (`normalize.mjs`).
    private static func storedRows(_ database: BudgetDatabase, seededIDs: Set<String>) async throws -> OracleValue {
        let queue = await database.queue
        let columns = seededColumns.joined(separator: ", ")
        let rows = try await queue.read { db in
            try Row.fetchAll(db, sql: "SELECT \(columns) FROM transactions ORDER BY id").map(StoredRow.init)
        }
        let kept = rows.filter { !($0.tombstone && !seededIDs.contains($0.id)) }
        var names: [String: String] = [:]
        let minted = kept.filter { !seededIDs.contains($0.id) }
        let added = minted.filter { !$0.isChild && $0.transfer == nil }
        for (index, row) in added.enumerated() {
            names[row.id] = index == 0 ? "txn" : "txn-\(index + 1)"
        }
        let children = minted.filter(\.isChild).sorted {
            if $0.sortOrder != $1.sortOrder { return ($0.sortOrder ?? 0) > ($1.sortOrder ?? 0) }
            if $0.amount != $1.amount { return $0.amount < $1.amount }
            return ($0.payee ?? "null") < ($1.payee ?? "null")
        }
        for (index, row) in children.enumerated() {
            names[row.id] = "new-\(index + 1)"
        }
        for row in minted where !row.isChild {
            guard let linked = row.transfer else { continue }
            names[row.id] = "pair:\(names[linked] ?? linked)"
        }
        var result: [String: OracleValue] = [:]
        for row in kept {
            let name = names[row.id] ?? row.id
            result[name] = row.comparison(name: name, names: names)
        }
        return .object(result)
    }

    private struct StoredRow: Sendable {
        let id: String
        let tombstone: Bool
        let account: String?
        let date: Int?
        let amount: Int
        let payee: String?
        let category: String?
        let notes: String
        let cleared: Bool
        let reconciled: Bool
        let startingBalance: Bool
        let isParent: Bool
        let isChild: Bool
        let parent: String?
        let transfer: String?
        let sortOrder: Double?
        let error: Int?

        init(_ row: Row) {
            id = row["id"]
            tombstone = SQLiteValueCoercion.lenientBool(row["tombstone"])
            account = SQLiteValueCoercion.nonEmptyString(row, "acct")
            date = SQLiteValueCoercion.int(row, "date")
            amount = SQLiteValueCoercion.int(row, "amount") ?? 0
            payee = SQLiteValueCoercion.nonEmptyString(row, "description")
            category = SQLiteValueCoercion.nonEmptyString(row, "category")
            notes = SQLiteValueCoercion.nonEmptyString(row, "notes") ?? ""
            cleared = SQLiteValueCoercion.lenientBool(row["cleared"])
            reconciled = SQLiteValueCoercion.lenientBool(row["reconciled"])
            startingBalance = SQLiteValueCoercion.lenientBool(row["starting_balance_flag"])
            isParent = SQLiteValueCoercion.lenientBool(row["isParent"])
            isChild = SQLiteValueCoercion.lenientBool(row["isChild"])
            parent = SQLiteValueCoercion.nonEmptyString(row, "parent_id")
            transfer = SQLiteValueCoercion.nonEmptyString(row, "transferred_id")
            sortOrder = SQLiteValueCoercion.number(row, "sort_order")
            error = SplitTransactionError.parse(row["error"])?.difference
        }

        func comparison(name: String, names: [String: String]) -> OracleValue {
            guard !tombstone else {
                return .object(["id": .string(name), "tombstone": SplitEditorOracleReplay.flag(true)])
            }
            let flag = SplitEditorOracleReplay.flag
            let text = SplitEditorOracleReplay.text
            let newPair = !isChild && transfer != nil && names[id] != nil
            func number(_ value: Double?) -> OracleValue { value.map(OracleValue.number) ?? .null }
            func renamed(_ value: String?) -> OracleValue { text(value.map { names[$0] ?? $0 }) }
            return .object([
                "id": .string(name),
                "tombstone": flag(false),
                "account": text(account),
                "date": number(date.map(Double.init)),
                "amount": .number(Double(amount)),
                "payee": text(payee),
                "category": text(isParent ? nil : category),
                "notes": .string(notes),
                "cleared": flag(cleared),
                "reconciled": flag(reconciled),
                "startingBalance": flag(startingBalance),
                "isParent": flag(isParent),
                "isChild": flag(isChild),
                "parent": renamed(isChild ? parent : nil),
                "transfer": renamed(transfer),
                "sortOrder": newPair && sortOrder != nil ? .string("present") : number(isChild ? sortOrder : nil),
                "error": number(isParent ? error.map(Double.init) : nil),
            ])
        }
    }

    /// `OracleValue` has no boolean case; both sides spell one as text, so it never equals 0 or 1.
    nonisolated static func flag(_ value: Bool) -> OracleValue {
        .string(value ? "true" : "false")
    }

    nonisolated static func text(_ value: String?) -> OracleValue {
        value.map(OracleValue.string) ?? .null
    }

    /// A fixture value in comparison form. A JSON boolean is told apart from the numbers 0 and 1.
    private static func comparable(_ value: Any) throws -> OracleValue {
        if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() {
            return flag(number.boolValue)
        }
        return try OracleValue(json: value)
    }

    private static func require<Value>(_ value: Value?, _ name: String) throws -> Value {
        guard let value else { throw OracleReplayError.malformedFixture("missing \(name)") }
        return value
    }

    // MARK: Database

    private struct Insert: Sendable {
        let sql: String
        let values: [DatabaseValue]
    }

    /// The generator's world in place of the starter budget's, and the case's rows as Actual stored them.
    private static func seed(_ database: BudgetDatabase, world: [String: Any], rows: [[String: Any]]) async throws {
        let synthetic = try OracleJSON.object(world["world"], "world")
        var inserts: [Insert] = []
        func insert(_ table: String, _ values: [String: Any]) throws {
            let columns = values.keys.sorted()
            let placeholders = Array(repeating: "?", count: columns.count).joined(separator: ", ")
            inserts.append(Insert(
                sql: "INSERT INTO \(table) (\(columns.joined(separator: ", "))) VALUES (\(placeholders))",
                values: try columns.map { try OracleWriteReplay.seedValue(values[$0] ?? NSNull(), column: "\(table).\($0)") }
            ))
        }
        for (index, group) in try OracleJSON.objects(synthetic["categoryGroups"], "categoryGroups").enumerated() {
            try insert("category_groups", [
                "id": try OracleJSON.string(group, "id"), "name": try OracleJSON.string(group, "name"),
                "is_income": (group["isIncome"] as? Bool) == true ? 1 : 0, "sort_order": index, "tombstone": 0,
            ])
        }
        let income = Set(try OracleJSON.objects(synthetic["categoryGroups"], "categoryGroups")
            .filter { ($0["isIncome"] as? Bool) == true }
            .map { try OracleJSON.string($0, "id") })
        for (index, category) in try OracleJSON.objects(synthetic["categories"], "categories").enumerated() {
            let id = try OracleJSON.string(category, "id")
            let group = try OracleJSON.string(category, "group")
            try insert("categories", [
                "id": id, "name": try OracleJSON.string(category, "name"), "cat_group": group,
                "is_income": income.contains(group) ? 1 : 0, "sort_order": index, "tombstone": 0,
            ])
            try insert("category_mapping", ["id": id, "transferId": id])
        }
        for (index, account) in try OracleJSON.objects(synthetic["accounts"], "accounts").enumerated() {
            try insert("accounts", [
                "id": try OracleJSON.string(account, "id"), "name": try OracleJSON.string(account, "name"),
                "offbudget": (account["offbudget"] as? Bool) == true ? 1 : 0, "closed": 0,
                "sort_order": index, "tombstone": 0,
            ])
        }
        for payee in try OracleJSON.objects(synthetic["payees"], "payees") {
            let id = try OracleJSON.string(payee, "id")
            try insert("payees", [
                "id": id, "name": try OracleJSON.string(payee, "name"),
                "transfer_acct": payee["transferAccount"] ?? NSNull(), "tombstone": 0,
            ])
            try insert("payee_mapping", ["id": id, "targetId": id])
        }
        for row in rows {
            try insert("transactions", Dictionary(uniqueKeysWithValues: seededColumns.map { ($0, row[$0] ?? NSNull()) }))
        }
        let statements = inserts
        let queue = await database.queue
        try await queue.write { db in
            for table in [
                "transactions", "rules", "payee_mapping", "payees", "category_mapping", "categories",
                "category_groups", "accounts",
            ] {
                try db.execute(sql: "DELETE FROM \(table)")
            }
            for statement in statements {
                try db.execute(sql: statement.sql, arguments: StatementArguments(statement.values as [any DatabaseValueConvertible]))
            }
        }
    }
}
