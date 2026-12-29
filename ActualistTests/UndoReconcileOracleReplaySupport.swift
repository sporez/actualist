import Foundation
import GRDB
@testable import Actualist

/// Replays the Undo contract's reconcile cases. Each performs the recorded steps (adjust, Done, unlock,
/// edit) through the production writes, then undoes from History as often as Actual's `undo()` was
/// called. Every undo is compared in full: whether it applied, every transaction, the accounts'
/// reconciliation dates, the balances and the cells it changed, read back from the outbox.
@MainActor
enum UndoReconcileOracleReplay {
    private static let budgetID = UndoOracleReplay.budgetID
    private typealias Cells = [String: [String: OracleValue]]

    // MARK: Expected

    static func expected(_ entry: [String: Any]) throws -> OracleValue {
        let stateAfterAction = try OracleJSON.object(entry["stateAfterAction"], "stateAfterAction")
        let rowsAfterAction = try OracleJSON.object(entry["rowsAfterAction"], "rowsAfterAction")
        var before = try cells(transactions: rowsAfterAction["transactions"], accounts: stateAfterAction["accounts"])
        var steps: [OracleValue] = []
        for step in try OracleJSON.objects(entry["undoSteps"], "undoSteps") {
            let writes = try OracleValue(json: step["writes"] ?? NSNull())
            let wroteNothing = writes == .array([])
            steps.append(.object([
                "outcome": .string(step["error"] is NSNull ? (wroteNothing ? "nothing" : "applied") : "error"),
                "writes": OracleWriteReplay.sortedWrites(writes),
                "changedCells": changedCells(writes, before: before),
                "transactions": try transactions(step["transactions"]),
                "accounts": try OracleValue(json: step["accounts"] ?? NSNull()).sortedByID,
                "balances": try OracleValue(json: step["balances"] ?? NSNull()).sortedByID,
            ]))
            before = try cells(transactions: step["transactions"], accounts: step["accounts"])
        }
        return .object([
            "rowsBefore": try UndoOracleReplay.comparableRows(OracleValue(json: entry["rowsBefore"] ?? NSNull())),
            "stateBefore": try state(OracleJSON.object(entry["stateBefore"], "stateBefore")),
            "rowsAfterAction": try UndoOracleReplay.comparableRows(OracleValue(json: rowsAfterAction)),
            "stateAfterAction": try state(stateAfterAction),
            "undoSteps": .array(steps),
        ])
    }

    private static func state(_ json: [String: Any]) throws -> OracleValue {
        .object([
            "accounts": try OracleValue(json: json["accounts"] ?? NSNull()).sortedByID,
            "balances": try OracleValue(json: json["balances"] ?? NSNull()).sortedByID,
        ])
    }

    private static func transactions(_ json: Any?) throws -> OracleValue {
        let rows = UndoOracleReplay.comparableRows(.object(["transactions": try OracleValue(json: json ?? NSNull())]))
        return rows.field("transactions") ?? .null
    }

    // MARK: Replay

    /// `reopensBetweenUndos` closes the budget file and opens it again before every undo.
    static func replay(
        entry: [String: Any],
        world: [String: Any],
        reopensBetweenUndos: Bool
    ) async throws -> OracleValue {
        let permit = await TestFixtureGate.shared.acquire()
        defer { permit.release() }
        let input = try OracleJSON.object(entry["input"], "input")
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "UndoReconcileReplay-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "db.sqlite")
        var database = try await OracleReplayDatabase.starter(at: url, localNodeID: "node1")
        try await UndoOracleReplay.seed(database, world: world)
        try await seedPrior(try OracleJSON.objects(input["prior"], "prior"), database: database)
        var store = openStore(database)

        let rowsBefore = try await UndoOracleReplay.readRows(database)
        let stateBefore = try await readState(store, database: database)
        var dates: [String: String] = [:]
        let firstDay = PackedDate.packed(fromISO: TestLocalDay.today())
        for step in try OracleJSON.objects(input["steps"], "steps") {
            try await perform(step, store: store, dates: &dates)
        }
        let actionDays: Set<Int> = [firstDay, PackedDate.packed(fromISO: TestLocalDay.today())]
        let rowsAfterAction = try await UndoOracleReplay.readRows(database)
        let stateAfterAction = try await readState(store, database: database)
        var messages = try await database.pendingLocalSyncMessages(limit: 100_000).map(\.message)

        struct Undone {
            let outcome: String
            let writes: OracleValue
            let rows: OracleValue
            let state: OracleValue
        }
        var undone: [Undone] = []
        for _ in try OracleJSON.objects(entry["undoSteps"], "undoSteps") {
            if reopensBetweenUndos {
                database = try await OracleReplayDatabase.open(at: url, localNodeID: "node1")
                store = openStore(database)
            }
            let outcome = await undoNewest(store)
            let pending = try await database.pendingLocalSyncMessages(limit: 100_000).map(\.message)
            undone.append(Undone(
                outcome: outcome,
                writes: OracleWriteReplay.netWrites(Array(pending.dropFirst(messages.count))),
                rows: try await UndoOracleReplay.readRows(database),
                state: try await readState(store, database: database)
            ))
            messages = pending
        }

        let aliases = UndoOracleReplay.newIDAliases(
            messages: messages, rows: [rowsBefore, rowsAfterAction] + undone.map(\.rows),
            seeded: UndoOracleReplay.seededIDs(world)
        ).merging(dates) { id, _ in id }
        let fixtureDay = try OracleJSON.string(try OracleJSON.objects(input["steps"], "steps")[0], "at").prefix(10)
        /// An adjustment is dated today: checked here, then given the fixture's day.
        func aliased(_ value: OracleValue) -> OracleValue {
            guard case .object(var tables) = OracleWriteReplay.aliased(value, aliases),
                  case .array(let items)? = tables["transactions"] else {
                return OracleWriteReplay.aliased(value, aliases)
            }
            tables["transactions"] = .array(items.map { item in
                guard case .object(var fields) = item, case .string(let id)? = fields["id"], id.hasPrefix("uuid-"),
                      case .number(let day)? = fields["date"], actionDays.contains(Int(day)) else { return item }
                fields["date"] = .number(Double(PackedDate.packed(fromISO: String(fixtureDay))))
                return .object(fields)
            })
            return .object(tables)
        }
        func rows(_ value: OracleValue) -> OracleValue {
            UndoOracleReplay.comparableRows(aliased(value))
        }
        var before = cells(transactions: aliased(rowsAfterAction), accounts: aliased(stateAfterAction))
        var steps: [OracleValue] = []
        for step in undone {
            steps.append(.object([
                "outcome": .string(step.outcome),
                "writes": OracleWriteReplay.sortedWrites(OracleWriteReplay.aliased(step.writes, aliases)),
                "changedCells": changedCells(OracleWriteReplay.aliased(step.writes, aliases), before: before),
                "transactions": rows(step.rows).field("transactions") ?? .null,
                "accounts": aliased(step.state).field("accounts") ?? .null,
                "balances": step.state.field("balances") ?? .null,
            ]))
            before = cells(transactions: aliased(step.rows), accounts: aliased(step.state))
        }
        return .object([
            "rowsBefore": rows(rowsBefore),
            "stateBefore": stateBefore,
            "rowsAfterAction": rows(rowsAfterAction),
            "stateAfterAction": aliased(stateAfterAction),
            "undoSteps": .array(steps),
        ])
    }

    private static func openStore(_ database: BudgetDatabase) -> LocalFirstActualStore {
        let store = LocalFirstActualStore(
            keychain: KeychainStore(service: UUID().uuidString, account: "token", backend: FakeKeychainBackend())
        )
        store.installTestSession(database: database, budgetID: budgetID)
        return store
    }

    /// What tapping Undo on History's one undoable row does: `applied`, `blocked` when the review
    /// refuses, `failed` when only the commit does, or `nothing` when no row offers Undo.
    private static func undoNewest(_ store: LocalFirstActualStore) async -> String {
        do {
            let records = try await store.history.recentBudgetActions(budgetID: budgetID)
            guard let record = BudgetActionUndoOrder.undoCandidate(in: records) else { return "nothing" }
            let preview = try await store.history.budgetActionUndoPreview(actionID: record.id, budgetID: budgetID)
            guard preview.isUndoable else { return "blocked" }
            try await store.history.undoBudgetActionAndRefresh(actionID: record.id, budgetID: budgetID)
            return "applied"
        } catch {
            return "failed: \(error)"
        }
    }

    // MARK: Steps

    /// The store writes the reconcile bar, the row's Unlock and the editor call. They stamp the real
    /// time, so `dates` maps each stored reconciliation date to the fixture's clock for that step.
    private static func perform(
        _ step: [String: Any],
        store: LocalFirstActualStore,
        dates: inout [String: String]
    ) async throws {
        let reconciliation = store.reconciliation
        switch try OracleJSON.string(step, "op") {
        case "adjust":
            _ = try await reconciliation.createReconciliationAdjustmentAndRefresh(
                budgetID: budgetID, accountID: try OracleJSON.string(step, "accountID"), targetBalance: try target(step)
            )
        case "finish":
            // With a difference left, Actual's Done only stamps the date, which is Exit here.
            let accountID = try OracleJSON.string(step, "accountID")
            let snapshot = try await reconciliation.accountReconciliationSnapshot(budgetID: budgetID, accountID: accountID)
            let result = if snapshot.clearedBalance == (try target(step)) {
                try await reconciliation.finishReconciliationAndRefresh(
                    budgetID: budgetID, accountID: accountID, targetBalance: try target(step)
                )
            } else {
                try await reconciliation.exitReconciliationAndRefresh(budgetID: budgetID, accountID: accountID)
            }
            let clock = try Date(
                try OracleJSON.string(step, "at"), strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)
            )
            guard let stored = result.snapshot.lastReconciledMilliseconds, dates[String(stored)] == nil else {
                throw OracleReplayError.malformedFixture("the step stored no new reconciliation date")
            }
            dates[String(stored)] = String(Int64(clock.timeIntervalSince1970 * 1_000))
        case "unlock":
            _ = try await reconciliation.unlockReconciledTransactionAndRefresh(
                budgetID: budgetID, accountID: try OracleJSON.string(step, "accountID"),
                transactionID: try OracleJSON.string(step, "transactionID")
            )
        case "edit":
            let id = try OracleJSON.string(step, "transactionID")
            guard let row = try await store.transactions.fetchTransaction(budgetID: budgetID, id: id),
                  let amount = OracleJSON.int(step["amount"]) else {
                throw OracleReplayError.malformedFixture("no seeded row \(id)")
            }
            let review = try await reconciliation.reconciledMutationReview(budgetID: budgetID, transactionID: id)
            var draft = TransactionDraft(
                accountID: row.account, date: try UndoOracleReplay.date(row.date), amountMinorUnits: amount,
                payeeID: row.payee, payeeName: row.payeeName ?? "", categoryID: row.category, notes: row.notes,
                cleared: row.cleared ?? false, isTransfer: false
            )
            draft.reconciled = row.reconciled
            _ = try await store.transactions.updateTransactionAndRefresh(
                id, with: draft, budgetID: budgetID, originalAccountID: row.account,
                originalMonth: String(row.date.prefix(7)),
                reconciliationAuthorization: review?.authorization, baseline: row
            ) {}
        case let operation:
            throw OracleReplayError.malformedFixture("unknown reconcile step \(operation)")
        }
    }

    private static func target(_ step: [String: Any]) throws -> Int {
        guard let value = OracleJSON.int(step["targetBalance"]) else {
            throw OracleReplayError.malformedFixture("no target balance")
        }
        return value
    }

    // MARK: State

    private static func seedPrior(_ prior: [[String: Any]], database: BudgetDatabase) async throws {
        let queue = await database.queue
        for entry in prior {
            let accountID = try OracleJSON.string(entry, "accountID")
            let date = try OracleJSON.string(entry, "lastReconciled")
            let locked = entry["locked"] as? [String] ?? []
            try await queue.write { db in
                try db.execute(sql: "UPDATE accounts SET last_reconciled = ? WHERE id = ?", arguments: [date, accountID])
                for id in locked {
                    try db.execute(sql: "UPDATE transactions SET reconciled = 1 WHERE id = ?", arguments: [id])
                }
            }
        }
    }

    private static func readState(_ store: LocalFirstActualStore, database: BudgetDatabase) async throws -> OracleValue {
        let queue = await database.queue
        let accounts = try await queue.read { db in
            try Row.fetchAll(db, sql: "SELECT id, name, account_group_id, last_reconciled FROM accounts ORDER BY id").map { row in
                Dictionary(uniqueKeysWithValues: row.columnNames.map { ($0, OracleValue.databaseValue(row[$0])) })
            }
        }
        var balances: [OracleValue] = []
        for account in accounts {
            guard case .string(let id)? = account["id"] else { continue }
            let snapshot = try await store.reconciliation.accountReconciliationSnapshot(budgetID: budgetID, accountID: id)
            balances.append(.object([
                "id": .string(id),
                "balance": .number(Double(snapshot.workingBalance)),
                "cleared": .number(Double(snapshot.clearedBalance)),
            ]))
        }
        return .object(["accounts": .array(accounts.map(OracleValue.object)), "balances": .array(balances)])
    }

    // MARK: Writes and changed cells

    /// A result without the full writes of each undo, which `undoWrites` gives. A difference in those
    /// writes cannot hide one in the state.
    static func withoutWrites(_ value: OracleValue) -> OracleValue {
        guard case .object(var fields) = value, case .array(let steps)? = fields["undoSteps"] else { return value }
        fields["undoSteps"] = .array(steps.map { step in
            guard case .object(var parts) = step else { return step }
            parts["writes"] = nil
            return .object(parts)
        })
        return .object(fields)
    }

    struct Write: Equatable, CustomStringConvertible {
        /// `dataset.row.column`.
        let cell: String
        let value: OracleValue

        var description: String { "\(cell) = \(value.canonical)" }
    }

    /// Each undo's net writes in cell order, unfiltered, and those among them that repeat the value the
    /// cell held just before that undo.
    static func undoWrites(_ value: OracleValue) throws -> [(all: [Write], unchanged: [Write])] {
        guard case .array(let steps)? = value.field("undoSteps") else {
            throw OracleReplayError.malformedFixture("no undo steps")
        }
        return try steps.map { step in
            let all = try writes(step.field("writes"))
            let changed = Set(try writes(step.field("changedCells")).map(\.cell))
            return (all, all.filter { !changed.contains($0.cell) })
        }
    }

    private static func writes(_ value: OracleValue?) throws -> [Write] {
        guard case .array(let items)? = value else { throw OracleReplayError.malformedFixture("an undo without writes") }
        return try items.map { item in
            guard case .string(let dataset)? = item.field("dataset"), case .string(let row)? = item.field("row"),
                  case .string(let column)? = item.field("column"), let value = item.field("value") else {
                throw OracleReplayError.malformedFixture("an incomplete write")
            }
            return Write(cell: "\(dataset).\(row).\(column)", value: value)
        }
    }

    /// The writes that changed a stored cell. This is part of the state comparison and says nothing
    /// about write parity, which `undoWrites` compares without any filter.
    private static func changedCells(_ writes: OracleValue, before: Cells) -> OracleValue {
        guard case .array(let items) = OracleWriteReplay.sortedWrites(writes) else { return writes }
        return .array(items.filter { item in
            guard case .string(let dataset)? = item.field("dataset"), case .string(let row)? = item.field("row"),
                  case .string(let column)? = item.field("column"),
                  let stored = before["\(dataset).\(row)"]?[column] else { return true }
            return stored != item.field("value")
        })
    }

    private static func cells(transactions: Any?, accounts: Any?) throws -> Cells {
        cells(
            transactions: .object(["transactions": try OracleValue(json: transactions ?? NSNull())]),
            accounts: .object(["accounts": try OracleValue(json: accounts ?? NSNull())])
        )
    }

    /// Stored cells by `dataset.row`, under the column names the messages use.
    private static func cells(transactions: OracleValue, accounts: OracleValue) -> Cells {
        var result: Cells = [:]
        func add(_ table: OracleValue?, dataset: String, column: (String) -> String) {
            guard case .array(let rows)? = table else { return }
            for case .object(let fields) in rows {
                guard case .string(let id)? = fields["id"] else { continue }
                result["\(dataset).\(id)"] = Dictionary(uniqueKeysWithValues: fields.map { (column($0.key), $0.value) })
            }
        }
        let columns = Dictionary(uniqueKeysWithValues: TransactionCommandOracleReplay.transactionColumns.map { ($0.key, $0.column) })
        add(transactions.field("transactions"), dataset: "transactions") { columns[$0] ?? $0 }
        add(accounts.field("accounts"), dataset: "accounts") { $0 }
        return result
    }
}
