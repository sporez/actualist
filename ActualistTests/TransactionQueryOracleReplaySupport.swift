import Foundation
import GRDB
@testable import Actualist

/// Replays the Transaction Query oracle (Q1 conditions, Q2 saved-filter creation, Q3 split families and
/// the split modes) through the production query and saved-filter paths on a starter-schema budget
/// seeded from the fixture world.
///
/// Conditions go the way a stored saved filter does: the fixture condition becomes the stored JSON,
/// `SavedTransactionFilter.project` turns it into structured query conditions, and
/// `fetchTransactionQueryPage` runs them over every account. Compared per condition or search case:
/// the individually matching ids (`splits: all` in Actual), the grouped roots, the displayed ids and the
/// attached context ids. Compared per condition case: the saved filter created from it (outcome, stored
/// row, the name, conditions and join cells written). Q2 cases compare the outcome class (created,
/// duplicate name, duplicate conditions), the stored rows and the cells written. Split-mode cases run
/// `fetchTransactionPage` in all, inline, none and grouped mode, with each family's children and
/// unmatched ids, and the account balance where the fixture records it.
///
/// Opened cases compare what a stored filter does when it is opened: whether Actual could build every
/// condition, and the rows its account page then listed, or that nothing was applied when the page
/// failed. Round-trip cases read the row Actual stored, save it unchanged, make the case's edit in the
/// filter editor and save that; the stored conditions and the rows on both sides are compared. Written
/// cases open the row Actual stored and enter each of the case's conditions in the filter editor; what
/// is stored and the rows are compared with what Actual read back. Update cases make the change Actual's
/// `filter-update` made and compare the row, the rows it lists and every message of both, then open the row
/// Actual left.
///
/// Not compared: Actual's compiled AQL filters (no Actualist counterpart), the refusal text, the order
/// of written cells and the clock, and the `tombstone` cell Actualist also writes on create (the stored
/// row is compared, including `tombstone`). Unmatched ids are compared to the attached context ids and,
/// in the split-mode cases, to the family rows that the `all` read did not match.
@MainActor
enum TransactionQueryOracleReplay {
    private struct Session {
        let database: BudgetDatabase
        let queue: DatabaseQueue
    }

    private static let worldTables = [
        "accounts", "payees", "payee_mapping", "category_groups", "categories", "category_mapping", "transactions",
        "account_groups", "rules", "schedules", "schedules_json_paths",
    ]

    private static let filterID = "uuid-1"

    // MARK: - Condition and family cases

    static func expectedQuery(_ entry: [String: Any]) throws -> OracleValue {
        let physical = try OracleJSON.object(entry["physical"], "physical")
        let grouped = try OracleJSON.object(entry["grouped"], "grouped")
        var fields = try queryFields(
            physical: strings(physical["ids"]),
            roots: strings(grouped["rootIDs"]),
            displayed: strings(grouped["displayedIDs"]),
            context: strings(grouped["contextIDs"]),
            unmatched: strings(grouped["unmatchedIDs"])
        )
        if let filter = entry["filter"] as? [String: Any] {
            fields["filter"] = try expectedFilter(filter)
        }
        return .object(fields)
    }

    static func replayQuery(_ entry: [String: Any], world: [String: Any], makeDirectory: () throws -> URL) async throws -> OracleValue {
        let permit = await TestFixtureGate.shared.acquire()
        defer { permit.release() }
        let session = try await open(world: world, filters: [], directory: makeDirectory())
        let query: TransactionFeedQuery
        var filterRun: (conditions: [SavedFilterCondition], join: TransactionQueryJoin)?
        if let search = entry["search"] as? String {
            query = TransactionFeedQuery(text: search)
        } else {
            let stored = try entry["conditions"].map { try OracleJSON.objects($0, "conditions") }
                ?? [OracleJSON.object(entry["condition"], "condition")]
            let joinName = try OracleJSON.string(entry, "conditionsOp")
            let raw = try rawConditions(stored)
            let projected = SavedTransactionFilter.project(
                id: "replay", name: "replay", rawConditionsJSON: raw, conditionsOperation: joinName, tombstone: false
            )
            guard projected.isSupported, let conditions = projected.filterConditions, let join = projected.queryJoin else {
                return .object(["unsupported": .string(String(describing: projected.compatibility))])
            }
            query = TransactionFeedQuery(conditionsJoin: join, conditions: conditions.map(\.query))
            filterRun = (conditions, join)
        }

        var fields = try await rows(of: query, in: session.database)
        if entry["filter"] != nil, let filterRun {
            let name = try OracleJSON.string(entry, "id")
            fields["filter"] = try await createFilter(
                name: name, conditions: filterRun.conditions, join: filterRun.join, seeded: [], makeDirectory: makeDirectory
            )
        }
        return .object(fields)
    }

    private static func rows(
        of query: TransactionFeedQuery, scope: TransactionQueryScope = .spending, in database: BudgetDatabase
    ) async throws -> [String: OracleValue] {
        let page = try await TransactionQuerySQL.fetchTransactionQueryPage(scope: scope, query: query, in: database)
        return queryFields(
            physical: Array(page.matchingTransactionIDs),
            roots: page.transactions.compactMap(\.id),
            displayed: page.transactions.flatMap { [$0] + $0.subtransactions }.compactMap(\.id),
            context: Array(page.attachedContextTransactionIDs),
            unmatched: Array(page.attachedContextTransactionIDs)
        )
    }

    // MARK: - Stored filters opened on a list

    /// What a filter that cannot be applied does. Never the same as an empty list.
    static let nothingApplied = OracleValue.string("nothing applied")

    static func expectedOpened(_ entry: [String: Any]) throws -> OracleValue {
        let errors = try strings(OracleJSON.object(entry["compiled"], "compiled")["errors"])
        let page = try OracleJSON.object(entry["page"], "page")
        return .object([
            "buildsEveryCondition": flag(errors.isEmpty),
            "result": page["queried"] as? Bool == true ? try expectedQuery(page) : nothingApplied,
        ])
    }

    /// `renaming` replaces the name of a condition's field first.
    static func replayOpened(
        _ entry: [String: Any], world: [String: Any], renaming: [String: String] = [:], makeDirectory: () throws -> URL
    ) async throws -> OracleValue {
        let permit = await TestFixtureGate.shared.acquire()
        defer { permit.release() }
        let conditions = try OracleJSON.objects(entry["conditions"], "conditions").map { stored -> [String: Any] in
            var condition = stored
            if let field = condition["field"] as? String, let name = renaming[field] { condition["field"] = name }
            return condition
        }
        let session = try await open(world: world, filters: [[
            "id": filterID, "name": "Opened", "conditions": conditions,
            "conditionsOp": try OracleJSON.string(entry, "conditionsOp"), "tombstone": 0,
        ]], directory: makeDirectory())
        let filter = try await storedFilter(in: session.database)
        let isUnreadable = if case .unreadable = filter.compatibility { true } else { false }
        let result: OracleValue = if let selection = selection(filter) {
            .object(try await rows(of: selection.query, in: session.database))
        } else {
            nothingApplied
        }
        return .object(["buildsEveryCondition": flag(!isUnreadable), "result": result])
    }

    static func categoryChoices(
        world: [String: Any], budgetType: String?, makeDirectory: () throws -> URL
    ) async throws -> CategoryChoices {
        let permit = await TestFixtureGate.shared.acquire()
        defer { permit.release() }
        let session = try await open(world: world, filters: [], directory: makeDirectory())
        if let budgetType {
            try await session.queue.write { db in
                try db.execute(sql: "INSERT OR REPLACE INTO preferences (id, value) VALUES ('budgetType', ?)", arguments: [budgetType])
            }
        }
        return try await CategoryGroupSQL.fetchCategoryChoices(in: session.database)
    }

    // MARK: - Text conditions

    /// What a list whose query fails shows. Never the same as an empty list.
    private static let queryFails = OracleValue.string("the query fails")

    static func expectedText(_ entry: [String: Any]) throws -> OracleValue {
        let fails = entry["queryError"] is String
        var rows = entry
        rows["filter"] = nil
        var fields: [String: OracleValue] = [
            "opened": fails ? nothingApplied : try expectedQuery(rows),
            "typed": fails ? queryFails : try expectedQuery(rows),
        ]
        if let filter = entry["filter"] as? [String: Any] { fields["filter"] = try expectedFilter(filter) }
        return .object(fields)
    }

    /// The conditions as a stored filter that is opened, and as conditions typed into More Filters.
    static func replayText(_ entry: [String: Any], world: [String: Any], makeDirectory: () throws -> URL) async throws -> OracleValue {
        let permit = await TestFixtureGate.shared.acquire()
        defer { permit.release() }
        let join = try OracleJSON.string(entry, "conditionsOp")
        let stored = try OracleJSON.objects(entry["conditions"], "conditions")
        let session = try await open(world: world, filters: [[
            "id": filterID, "name": "Opened", "conditions": stored, "conditionsOp": join, "tombstone": 0,
        ]], directory: makeDirectory())
        var opened = nothingApplied
        if let selection = selection(try await storedFilter(in: session.database)) {
            opened = .object(try await rows(of: selection.query, in: session.database))
        }
        let readings = try jsonConditions(stored).map(SavedFilterConditionReading.init)
        let conditions = readings.compactMap { reading -> SavedFilterCondition? in
            if case .supported(let condition) = reading { condition } else { nil }
        }
        guard conditions.count == stored.count, let queryJoin = TransactionQueryJoin(rawValue: join) else {
            return .object(["opened": opened, "typed": .string("not supported")])
        }
        var typed = queryFails
        do {
            let query = TransactionFeedQuery(conditionsJoin: queryJoin, conditions: conditions.map(\.query))
            typed = .object(try await rows(of: query, in: session.database))
        } catch is ActualTextOperandError {}
        var fields = ["opened": opened, "typed": typed]
        if entry["filter"] != nil {
            fields["filter"] = try await createFilter(
                name: OracleJSON.string(entry, "id"), conditions: conditions, join: queryJoin, seeded: [], makeDirectory: makeDirectory
            )
        }
        return .object(fields)
    }

    private static func storedFilter(in database: BudgetDatabase) async throws -> SavedTransactionFilter {
        guard case .available(let filters) = try await SavedFilterSQL.fetchSavedTransactionFilters(in: database),
              let filter = filters.first, filters.count == 1 else {
            throw OracleReplayError.malformedFixture("expected one stored filter")
        }
        return filter
    }

    // MARK: - Round trips

    static func expectedRoundTrip(_ entry: [String: Any]) throws -> OracleValue {
        let from = try OracleJSON.object(entry["from"], "from")
        let stored = try OracleJSON.object(entry["stored"], "stored")
        return .object([
            "opened": try expectedQuery(from),
            "unchangedSaveWrites": flag(false),
            "storedConditions": try OracleValue(json: stored["conditions"] ?? NSNull()),
            "storedJoin": try OracleValue(json: stored["conditionsOp"] ?? NSNull()),
            "savedAndReopened": try expectedQuery(stored),
        ])
    }

    static func replayRoundTrip(
        _ entry: [String: Any], world: [String: Any],
        edit: @MainActor (TransactionFilterWorkflow) throws -> Void, makeDirectory: () throws -> URL
    ) async throws -> OracleValue {
        let permit = await TestFixtureGate.shared.acquire()
        defer { permit.release() }
        let row = try OracleJSON.object(OracleJSON.object(entry["from"], "from")["row"], "row")
        let session = try await open(world: world, filters: [row], directory: makeDirectory())
        let filter = try await storedFilter(in: session.database)
        let selection = try requireSelection(filter)
        let workflow = TransactionFilterWorkflow(selection.draft)
        let opened = try await rows(of: selection.query, in: session.database)
        let unchanged = try await save(workflow, over: filter, in: session.database)
        try edit(workflow)
        _ = try await save(workflow, over: filter, in: session.database)
        let reopened = try requireSelection(await storedFilter(in: session.database))
        let written = try storedRow(in: session.queue)
        return .object([
            "opened": .object(opened),
            "unchangedSaveWrites": flag(unchanged),
            "storedConditions": written.field("conditions") ?? .null,
            "storedJoin": written.field("conditionsOp") ?? .null,
            "savedAndReopened": .object(try await rows(of: reopened.query, in: session.database)),
        ])
    }

    // MARK: - Conditions written here

    static func expectedWritten(_ entry: [String: Any]) throws -> OracleValue {
        let writes = try OracleJSON.objects(entry["writes"], "writes").map {
            (try OracleJSON.string($0, "id"), try expectedStored($0))
        }
        return .object([
            "opened": try expectedStored(OracleJSON.object(entry["from"], "from")),
            "writes": .object(Dictionary(uniqueKeysWithValues: writes)),
        ])
    }

    /// Enters the conditions of every write in an editor that opened the stored filter.
    static func replayWritten(
        _ entry: [String: Any], world: [String: Any], makeDirectory: () throws -> URL
    ) async throws -> OracleValue {
        let permit = await TestFixtureGate.shared.acquire()
        defer { permit.release() }
        let row = try OracleJSON.object(OracleJSON.object(entry["from"], "from")["row"], "row")
        let session = try await open(world: world, filters: [row], directory: makeDirectory())
        let filter = try await storedFilter(in: session.database)
        let selection = try requireSelection(filter)
        let opened = try await stored(in: session)
        var writes: [String: OracleValue] = [:]
        for write in try OracleJSON.objects(entry["writes"], "writes") {
            let workflow = TransactionFilterWorkflow(selection.draft)
            try workflow.enter(jsonConditions(write["conditions"]))
            _ = try await save(workflow, over: filter, in: session.database)
            writes[try OracleJSON.string(write, "id")] = try await stored(in: session)
        }
        return .object(["opened": opened, "writes": .object(writes)])
    }

    /// The conditions and join a filter stores, and the rows it lists.
    private static func expectedStored(_ stored: [String: Any]) throws -> OracleValue {
        .object([
            "conditions": try OracleValue(json: stored["conditions"] ?? NSNull()),
            "join": try OracleValue(json: stored["conditionsOp"] ?? NSNull()),
            "rows": try expectedQuery(stored),
        ])
    }

    /// The one stored filter, read from its table and opened again.
    private static func stored(in session: Session) async throws -> OracleValue {
        let row = try storedRow(in: session.queue)
        let selection = try requireSelection(await storedFilter(in: session.database))
        return .object([
            "conditions": row.field("conditions") ?? .null,
            "join": row.field("conditionsOp") ?? .null,
            "rows": .object(try await rows(of: selection.query, in: session.database)),
        ])
    }

    // MARK: - Filters updated on both sides

    /// What an update left, here and after opening the row Actual's own update left. Its messages apart.
    static func expectedUpdate(_ entry: [String: Any]) throws -> OracleValue {
        let from = try OracleJSON.object(entry["from"], "from")
        let updated = try OracleJSON.object(entry["updated"], "updated")
        return .object([
            "createdHere": try isCreatedHere(entry) ? cells(of: updatedRow(entry, "from")) : .null,
            "opened": try expectedStored(from),
            "row": try cells(of: updatedRow(entry, "updated")),
            "updatedHere": try expectedStored(OracleJSON.object(entry["stored"], "stored")),
            "updatedByActual": try expectedStored(updated),
        ])
    }

    static func replayUpdate(
        _ entry: [String: Any], world: [String: Any], makeDirectory: () throws -> URL
    ) async throws -> (stored: OracleValue, messages: [OracleValue]) {
        let from = try OracleJSON.object(OracleJSON.object(entry["from"], "from")["row"], "row")
        let updated = try OracleJSON.object(OracleJSON.object(entry["updated"], "updated")["row"], "row")
        let change = try OracleJSON.object(entry["to"], "to")
        let (oldName, newName) = (try OracleJSON.string(from, "name"), try OracleJSON.string(change, "name"))
        let permit = await TestFixtureGate.shared.acquire()
        defer { permit.release() }
        let created: OracleValue = if try isCreatedHere(entry) {
            try await createdHere(from, makeDirectory: makeDirectory)
        } else {
            .null
        }

        let session = try await open(world: world, filters: [from], directory: makeDirectory())
        let filter = try await storedFilter(in: session.database)
        let opened = try await stored(in: session)
        let sentBefore = Set(try await session.database.pendingLocalSyncMessages().map(\.message.timestamp))
        if newName == oldName {
            let workflow = TransactionFilterWorkflow(try requireSelection(filter).draft)
            try workflow.enter(jsonConditions(change["conditions"]))
            workflow.conditionsJoin = try join(change)
            _ = try await save(workflow, over: filter, in: session.database)
        } else {
            var builder = LocalFirstSyncMessageBuilder()
            _ = try await SavedFilterSQL.updateSavedTransactionFilter(
                SavedTransactionFilterUpdate(filterID: filter.id, name: newName, conditions: nil, join: nil),
                builder: &builder, in: session.database
            )
        }
        let sent = try await messages(in: session.database, notIn: sentBefore)
        let row = try storedRow(in: session.queue)
        let updatedHere = try await stored(in: session)
        try replaceFilters(with: updated, in: session.queue)
        let result = OracleValue.object([
            "createdHere": created,
            "opened": opened,
            "row": cells(of: row),
            "updatedHere": updatedHere,
            "updatedByActual": try await stored(in: session),
        ])
        return (result, sent.sorted { $0.canonical < $1.canonical })
    }

    /// Every message Actual's update wrote, by column.
    static func messagesOfActual(_ entry: [String: Any]) throws -> [OracleValue] {
        try expectedMessages(entry["messages"]).sorted { $0.canonical < $1.canonical }
    }

    /// The messages that write these columns of a filter's row, with the values it holds.
    static func messages(writing columns: [String], of row: OracleValue) -> [OracleValue] {
        columns.map { column in
            .object([
                "dataset": .string("transaction_filters"),
                "row": row.field("id") ?? .null,
                "column": .string(column),
                "value": row.field(column == "conditions_op" ? "conditionsOp" : column) ?? .null,
            ])
        }
    }

    /// The filter's row before or after Actual's update.
    static func updatedRow(_ entry: [String: Any], _ side: String) throws -> OracleValue {
        try OracleValue(json: OracleJSON.object(OracleJSON.object(entry[side], side)["row"], "row"))
    }

    private static func isCreatedHere(_ entry: [String: Any]) throws -> Bool {
        try OracleJSON.string(entry, "startedBy") == "here"
    }

    /// The row Actualist stores for a filter made from nothing in the editor.
    private static func createdHere(_ row: [String: Any], makeDirectory: () throws -> URL) async throws -> OracleValue {
        let workflow = TransactionFilterWorkflow()
        try workflow.enter(jsonConditions(row["conditions"]))
        guard let conditions = workflow.validatedConditions() else {
            throw OracleReplayError.malformedFixture("the editor refused the conditions")
        }
        let created = try await createFilter(
            name: OracleJSON.string(row, "name"), conditions: conditions, join: join(row), seeded: [], makeDirectory: makeDirectory
        )
        guard case .array(let rows)? = created.field("rows"), rows.count == 1 else { return created }
        return cells(of: rows[0])
    }

    private static func join(_ filter: [String: Any]) throws -> TransactionQueryJoin {
        guard let join = TransactionQueryJoin(rawValue: try OracleJSON.string(filter, "conditionsOp")) else {
            throw OracleReplayError.malformedFixture("unknown join")
        }
        return join
    }

    /// A filter's row without its ID.
    private static func cells(of row: OracleValue) -> OracleValue {
        .object(Dictionary(uniqueKeysWithValues: ["name", "conditions", "conditionsOp", "tombstone"].map { ($0, row.field($0) ?? .null) }))
    }

    /// Nil for a filter that cannot be applied.
    private static func selection(_ filter: SavedTransactionFilter) -> TransactionFilterSelection? {
        var selection = TransactionFilterSelection()
        selection.replace(with: .saved(filter))
        return selection.isEmpty ? nil : selection
    }

    private static func requireSelection(_ filter: SavedTransactionFilter) throws -> TransactionFilterSelection {
        guard let selection = selection(filter) else {
            throw OracleReplayError.malformedFixture("the stored filter is not supported")
        }
        return selection
    }

    // MARK: - Picking and deleting filters

    struct SelectionStep {
        let action: String
        /// The list while a question waits. Nil when the step went through at once.
        let beforeAnswer: OracleValue?
        let state: OracleValue
    }

    static func expectedSelection(_ entry: [String: Any]) throws -> [OracleValue] {
        try OracleJSON.objects(entry["steps"], "steps").map { step in
            let saved = step["savedFilter"] as? [String: Any]
            let id = saved?["id"] as? String
            return .object([
                "conditions": try OracleValue(json: step["conditions"] ?? NSNull()),
                "join": .string(try OracleJSON.string(step, "conditionsOp")),
                "savedFilterID": id.map(OracleValue.string) ?? .null,
                "isModified": flag(id != nil && saved?["status"] as? String != "saved"),
                "rows": try expectedQuery(step),
            ])
        }
    }

    /// Makes the plan's steps on a Spending list, answering each question with Replace, and returns the
    /// list after each and the messages of the deletions.
    static func replaySelection(
        _ entry: [String: Any], planned: [[String: Any]], world: [String: Any], makeDirectory: () throws -> URL
    ) async throws -> (steps: [SelectionStep], deletions: OracleValue) {
        let permit = await TestFixtureGate.shared.acquire()
        defer { permit.release() }
        let session = try await open(
            world: world, filters: OracleJSON.objects(entry["filters"], "filters"), directory: makeDirectory()
        )
        let sentBefore = Set(try await session.database.pendingLocalSyncMessages().map(\.message.timestamp))
        let filters = SavedFilterList()
        try await filters.read(session.database)
        let repository = AccountTransactionsRecordingRepository()
        let model = AccountTransactionsViewModel(scope: .spending)
        let context = TransactionFilterContext(
            budgetID: "budget", generation: 1, repository: repository, defaultFilterStore: RecordingDefaultFilterStore(),
            isCurrent: { true }, lookup: { filters.lookup($0) }
        )
        func state() async throws -> OracleValue {
            let shown = model.filterSelection
            let lookup = context.activeFilter(of: shown)
            return .object([
                "conditions": .array(try shown.conditions.map { try jsonValue($0.stored) }),
                "join": .string(shown.join.rawValue),
                "savedFilterID": shown.savedFilterID.map(OracleValue.string) ?? .null,
                "isModified": flag(shown.savedFilterID != nil && shown.isUnsaved(comparedWith: lookup)),
                "rows": .object(try await rows(of: shown.query, in: session.database)),
            ])
        }
        func condition(_ value: Any?) throws -> SavedFilterCondition {
            let raw = try rawConditions([OracleJSON.object(value, "condition")])
            guard let condition = SavedFilterCondition.stored(raw).first else {
                throw OracleReplayError.malformedFixture("a planned condition is not supported")
            }
            return condition
        }

        var steps: [SelectionStep] = []
        for step in planned {
            let action = try OracleJSON.string(step, "do")
            var draft = model.filterSelection.draft
            var beforeAnswer: OracleValue?
            switch action {
            case "saved":
                let target = TransactionFilterTarget.saved(try filters.filter(at: OracleJSON.int(step["filter"]) ?? -1))
                model.filterReplacement.replace(with: target, from: .list, in: context)
                if let question = model.filterReplacement.question(in: .list) {
                    beforeAnswer = try await state()
                    model.filterReplacement.confirm(question.id)
                }
            case "add":
                draft.conditions.append(try condition(step["condition"]))
                model.changeFilters(budgetID: "budget", repository: repository) { $0.apply(draft) }
            case "change":
                let old = try condition(step["from"])
                let new = try condition(step["to"])
                draft.conditions = draft.conditions.compactMap {
                    $0.stored == old.stored ? $0.replacing(with: new.query) : $0
                }
                model.changeFilters(budgetID: "budget", repository: repository) { $0.apply(draft) }
            case "delete-active":
                var builder = LocalFirstSyncMessageBuilder()
                _ = try await SavedFilterSQL.deleteSavedTransactionFilter(
                    id: model.filterSelection.savedFilterID ?? "", builder: &builder, in: session.database
                )
                try await filters.read(session.database)
                DeletedSavedFilter.forget(in: context, list: model)
            default:
                throw OracleReplayError.malformedFixture("unknown step \(action)")
            }
            steps.append(SelectionStep(action: action, beforeAnswer: beforeAnswer, state: try await state()))
        }
        let sent = try await session.database.pendingLocalSyncMessages().map(\.message)
            .filter { !sentBefore.contains($0.timestamp) }
            .map { "\($0.dataset)|\($0.row)|\($0.column)|\($0.serializedValue)" }
        return (steps, .array(sent.map(OracleValue.string)))
    }

    static func expectedDeletions(_ entry: [String: Any]) throws -> OracleValue {
        let messages = try OracleJSON.objects(entry["deletions"], "deletions").flatMap {
            try OracleJSON.objects($0["messages"], "messages")
        }
        return .array(try messages.map { message in
            let value = OracleJSON.int(message["value"]) ?? -1
            return .string(try ["dataset", "row", "column"].map { try OracleJSON.string(message, $0) }.joined(separator: "|") + "|N:\(value)")
        })
    }

    private static func jsonValue(_ value: RuleJSONValue) throws -> OracleValue {
        try OracleValue(json: JSONSerialization.jsonObject(
            with: JSONEncoder().encode(value), options: [.fragmentsAllowed]
        ))
    }

    // MARK: - Uncategorized

    static func replayUncategorized(
        _ entry: [String: Any], world: [String: Any], makeDirectory: () throws -> URL
    ) async throws -> OracleValue {
        let permit = await TestFixtureGate.shared.acquire()
        defer { permit.release() }
        let session = try await open(world: world, filters: [], directory: makeDirectory())
        let conditions = try OracleJSON.objects(entry["conditions"], "conditions")
        let join = TransactionQueryJoin(rawValue: try OracleJSON.string(entry, "conditionsOp")) ?? .and
        var filters = TransactionFilterSelection()
        filters.replace(with: .preset(.uncategorized))
        if !conditions.isEmpty {
            filters.apply(TransactionFilterDraft(
                conditions: SavedFilterCondition.stored(try rawConditions(conditions)), join: join, isUncategorized: true
            ))
        }
        let scope: TransactionQueryScope = (entry["accountID"] as? String).map { TransactionQueryScope.account($0) } ?? .spending
        return .object(try await rows(of: filters.query, scope: scope, in: session.database))
    }

    private static func save(
        _ workflow: TransactionFilterWorkflow, over filter: SavedTransactionFilter, in database: BudgetDatabase
    ) async throws -> Bool {
        var builder = LocalFirstSyncMessageBuilder()
        return try await SavedFilterSQL.updateSavedTransactionFilter(
            SavedTransactionFilterUpdate(
                filterID: filter.id, name: nil, conditions: workflow.validatedConditions(), join: workflow.conditionsJoin
            ),
            builder: &builder, in: database
        ).changed
    }

    private static func queryFields(
        physical: [String],
        roots: [String],
        displayed: [String],
        context: [String],
        unmatched: [String]
    ) -> [String: OracleValue] {
        [
            "physical": sortedIDs(physical),
            "rootIDs": sortedIDs(roots),
            "displayedIDs": sortedIDs(displayed),
            "contextIDs": sortedIDs(context),
            "unmatchedIDs": sortedIDs(unmatched),
        ]
    }

    // MARK: - Saved filters

    static func expectedFilterCase(_ entry: [String: Any]) throws -> OracleValue {
        try expectedFilter(OracleJSON.object(entry["filter"], "filter"))
    }

    static func replayFilterCase(_ entry: [String: Any], makeDirectory: () throws -> URL) async throws -> OracleValue {
        let permit = await TestFixtureGate.shared.acquire()
        defer { permit.release() }
        let candidate = try OracleJSON.object(entry["candidate"], "candidate")
        let seeded = try OracleJSON.objects(entry["seededFilters"], "seededFilters")
        let joinName = try OracleJSON.string(candidate, "conditionsOp")
        let candidateFilter = SavedTransactionFilter.project(
            id: "candidate", name: nil,
            rawConditionsJSON: try rawConditions(OracleJSON.objects(candidate["conditions"], "conditions")),
            conditionsOperation: joinName, tombstone: false
        )
        guard let conditions = candidateFilter.filterConditions, let join = candidateFilter.queryJoin else {
            return .object(["unsupported": .string(String(describing: candidateFilter.compatibility))])
        }
        return try await createFilter(
            name: OracleJSON.string(candidate, "name"),
            conditions: conditions,
            join: join,
            seeded: seeded,
            makeDirectory: makeDirectory
        )
    }

    private static func expectedFilter(_ filter: [String: Any]) throws -> OracleValue {
        let rows = try OracleJSON.objects(filter["rows"], "rows").map { row -> OracleValue in
            try OracleValue.object([
                "id": OracleValue(json: row["id"] ?? NSNull()),
                "name": OracleValue(json: row["name"] ?? NSNull()),
                "conditions": OracleValue(json: row["conditions"] ?? NSNull()),
                "conditionsOp": OracleValue(json: row["conditionsOp"] ?? NSNull()),
                "tombstone": OracleValue(json: row["tombstone"] ?? NSNull()),
            ])
        }
        return .object([
            "outcome": .string(try OracleJSON.string(filter, "outcome")),
            "rows": OracleValue.array(rows).sortedByID,
            "messages": sortedByColumn(try expectedMessages(filter["messages"])),
        ])
    }

    private static func expectedMessages(_ messages: Any?) throws -> [OracleValue] {
        try OracleJSON.objects(messages, "messages").map { message in
            .object([
                "dataset": .string(try OracleJSON.string(message, "dataset")),
                "row": .string(try OracleJSON.string(message, "row")),
                "column": .string(try OracleJSON.string(message, "column")),
                "value": try messageValue(column: OracleJSON.string(message, "column"), text: OracleJSON.string(message, "value")),
            ])
        }
    }

    /// The messages a write queued since `earlier`.
    private static func messages(in database: BudgetDatabase, notIn earlier: Set<String>) async throws -> [OracleValue] {
        try await database.pendingLocalSyncMessages()
            .map(\.message)
            .filter { !earlier.contains($0.timestamp) }
            .map { message -> OracleValue in
                let text = message.serializedValue.hasPrefix("S:") ? String(message.serializedValue.dropFirst(2)) : message.serializedValue
                return .object([
                    "dataset": .string(message.dataset),
                    "row": .string(message.row),
                    "column": .string(message.column),
                    "value": try messageValue(column: message.column, text: text),
                ])
            }
    }

    private static func storedRows(in queue: DatabaseQueue) throws -> [OracleValue] {
        try queue.readSync { db in
            try Row.fetchAll(db, sql: "SELECT id, name, conditions, conditions_op, tombstone FROM transaction_filters")
                .map { row -> OracleValue in
                    let raw: String? = row["conditions"]
                    let parsed = try raw.map { try OracleValue(json: JSONSerialization.jsonObject(with: Data($0.utf8))) } ?? .null
                    return .object([
                        "id": OracleValue.databaseValue(row["id"]),
                        "name": OracleValue.databaseValue(row["name"]),
                        "conditions": parsed,
                        "conditionsOp": OracleValue.databaseValue(row["conditions_op"]),
                        "tombstone": OracleValue.databaseValue(row["tombstone"]),
                    ])
                }
        }
    }

    private static func storedRow(in queue: DatabaseQueue) throws -> OracleValue {
        let rows = try storedRows(in: queue)
        guard rows.count == 1 else { throw OracleReplayError.malformedFixture("expected one stored filter") }
        return rows[0]
    }

    private static func createFilter(
        name: String,
        conditions: [SavedFilterCondition],
        join: TransactionQueryJoin,
        seeded: [[String: Any]],
        makeDirectory: () throws -> URL
    ) async throws -> OracleValue {
        let session = try await open(world: [:], filters: seeded, directory: makeDirectory())
        let before = Set(try await session.database.pendingLocalSyncMessages().map(\.message.timestamp))
        var builder = LocalFirstSyncMessageBuilder()
        let outcome: String
        do {
            _ = try await SavedFilterSQL.createSavedTransactionFilter(
                id: filterID,
                draft: SavedTransactionFilterDraft(name: name, conditions: conditions, join: join),
                builder: &builder,
                in: session.database
            )
            outcome = "created"
        } catch {
            let text = error.localizedDescription
            if text.contains("already a saved filter named") {
                outcome = "duplicate-name"
            } else if text.contains("already saved as") {
                outcome = "duplicate-condition"
            } else {
                outcome = "error: \(text)"
            }
        }

        let written = try await messages(in: session.database, notIn: before).filter { $0.field("column") != .string("tombstone") }
        return .object([
            "outcome": .string(outcome),
            "rows": OracleValue.array(try storedRows(in: session.queue)).sortedByID,
            "messages": sortedByColumn(written),
        ])
    }

    /// The `conditions` cell is JSON text; the others are plain strings. Compared by parsed content so
    /// key order never decides a result.
    private static func messageValue(column: String, text: String) throws -> OracleValue {
        guard column == "conditions" else {
            return .string(text)
        }
        return try OracleValue(json: JSONSerialization.jsonObject(with: Data(text.utf8)))
    }

    private static func sortedByColumn(_ messages: [OracleValue]) -> OracleValue {
        .array(messages.sorted { $0.canonical < $1.canonical })
    }

    // MARK: - Split modes

    static func expectedSplitModes(_ entry: [String: Any]) throws -> OracleValue {
        var fields: [String: OracleValue] = ["results": try OracleValue(json: entry["results"] ?? NSNull())]
        if let balances = entry["balances"] {
            fields["balances"] = try OracleValue(json: balances)
        }
        return .object(fields)
    }

    static func replaySplitModes(_ entry: [String: Any], world: [String: Any], makeDirectory: () throws -> URL) async throws -> OracleValue {
        let permit = await TestFixtureGate.shared.acquire()
        defer { permit.release() }
        let session = try await open(world: world, filters: [], directory: makeDirectory())
        let account = entry["account"] as? String
        let search = entry["search"] as? String
        func ids(_ result: BudgetDatabase.TransactionFetchResult) -> [OracleValue] {
            result.transactions.compactMap(\.id).map(OracleValue.string)
        }
        let all = try await TransactionReadSQL.fetchTransactionPage(accountID: account, matching: search, splits: .all, in: session.database)
        let inline = try await TransactionReadSQL.fetchTransactionPage(accountID: account, matching: search, splits: .inline, in: session.database)
        let none = try await TransactionReadSQL.fetchTransactionPage(
            accountID: account, matching: search, splits: TransactionSplitQueryMode.none, in: session.database
        )
        let grouped = try await TransactionReadSQL.fetchTransactionPage(accountID: account, matching: search, splits: .grouped, in: session.database)
        let matched = Set(all.transactions.compactMap(\.id))
        let families = grouped.transactions.map { root -> OracleValue in
            let children = root.subtransactions.compactMap(\.id)
            let unmatched = search == nil ? [] : ([root.id].compactMap { $0 } + children).filter { !matched.contains($0) }
            return .object([
                "id": .string(root.id ?? ""),
                "childIDs": .array(children.map(OracleValue.string)),
                "unmatchedIDs": .array(unmatched.map(OracleValue.string)),
            ])
        }
        var fields: [String: OracleValue] = [
            "results": .object([
                "all": .object(["ids": .array(ids(all))]),
                "inline": .object(["ids": .array(ids(inline))]),
                "none": .object(["ids": .array(ids(none))]),
                "grouped": .object(["ids": .array(ids(grouped)), "families": .array(families)]),
            ]),
        ]
        if let expected = entry["balances"] as? [String: Any] {
            let balances = try await AccountSQL.accountBalances(in: session.database)
            fields["balances"] = .object(Dictionary(uniqueKeysWithValues: expected.keys.map {
                ($0, OracleValue.number(Double(balances[$0] ?? 0)))
            }))
        }
        return .object(fields)
    }

    // MARK: - Account read display

    /// The payee id and joined payee name per transaction id. Actual's AQL `payee` and `payee.name`
    /// come from `v_transactions`, which joins payees only where `tombstone = 0`.
    static func expectedDisplay(_ entry: [String: Any]) throws -> OracleValue {
        var rows: [String: OracleValue] = [:]
        for row in try OracleJSON.objects(entry["rows"], "rows") {
            rows[try OracleJSON.string(row, "id")] = .object([
                "payee": try OracleValue(json: row["payee"] ?? NSNull()),
                "payeeName": try OracleValue(json: row["payeeName"] ?? NSNull()),
            ])
        }
        return .object(["rows": .object(rows)])
    }

    /// Reads the account through `fetchAccountTransactionQueryPage`, the read behind the account
    /// Transactions screen's `TransactionFeedCacheWorkflows.readPage`, and keeps each row's payee id and name.
    static func replayDisplay(_ entry: [String: Any], world: [String: Any], makeDirectory: () throws -> URL) async throws -> OracleValue {
        let permit = await TestFixtureGate.shared.acquire()
        defer { permit.release() }
        let session = try await open(world: world, filters: [], directory: makeDirectory())
        let page = try await TransactionQuerySQL.fetchAccountTransactionQueryPage(
            accountID: OracleJSON.string(entry, "account"),
            query: TransactionFeedQuery(),
            in: session.database
        ).page
        var rows: [String: OracleValue] = [:]
        for transaction in page.transactions {
            rows[transaction.id ?? ""] = .object([
                "payee": transaction.payee.map(OracleValue.string) ?? .null,
                "payeeName": transaction.payeeName.map(OracleValue.string) ?? .null,
            ])
        }
        return .object(["rows": .object(rows)])
    }

    // MARK: - Helpers

    static func flag(_ isSet: Bool) -> OracleValue { .number(isSet ? 1 : 0) }

    private static func strings(_ value: Any?) throws -> [String] {
        guard let list = value as? [String] else {
            throw OracleReplayError.malformedFixture("expected an array of strings")
        }
        return list
    }

    private static func sortedIDs(_ ids: [String]) -> OracleValue {
        .array(ids.sorted().map(OracleValue.string))
    }

    private static func rawConditions(_ conditions: [[String: Any]]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: conditions, options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    private static func jsonConditions(_ conditions: Any?) throws -> [RuleJSONValue] {
        try JSONDecoder().decode([RuleJSONValue].self, from: Data(rawConditions(OracleJSON.objects(conditions, "conditions")).utf8))
    }

    // MARK: - Seeding

    private static func open(world: [String: Any], filters: [[String: Any]], directory: URL) async throws -> Session {
        let url = directory.appending(path: "db.sqlite")
        _ = try NewBudgetSeedSQL.makeNewBudgetStarterDatabase(at: url)
        let queue = try DatabaseQueue(path: url.path)
        try seedRows(queue, world: world, filters: filters)
        return Session(database: try await OracleReplayDatabase.open(at: url, localNodeID: "node1"), queue: queue)
    }

    private static func seedRows(_ queue: DatabaseQueue, world: [String: Any], filters: [[String: Any]]) throws {
        try queue.write { db in
            for table in ["transactions", "rules", "schedules", "payee_mapping", "payees",
                          "category_mapping", "categories", "category_groups", "accounts", "transaction_filters"] {
                try db.execute(sql: "DELETE FROM \(table)")
            }
            for table in worldTables {
                for row in try OracleJSON.objects(world[table] ?? [], table) {
                    try insert(row, into: table, db: db)
                }
            }
            for filter in filters { try insertFilter(filter, db: db) }
        }
    }

    private static func replaceFilters(with filter: [String: Any], in queue: DatabaseQueue) throws {
        try queue.write { db in
            try db.execute(sql: "DELETE FROM transaction_filters")
            try insertFilter(filter, db: db)
        }
    }

    private static func insertFilter(_ filter: [String: Any], db: Database) throws {
        var row = filter
        row["conditions"] = try rawConditions(OracleJSON.objects(filter["conditions"], "conditions"))
        row["conditions_op"] = row.removeValue(forKey: "conditionsOp")
        try insert(row, into: "transaction_filters", db: db)
    }

    private static func insert(_ row: [String: Any], into table: String, db: Database) throws {
        let keys = row.keys.sorted()
        let marks = Array(repeating: "?", count: keys.count).joined(separator: ", ")
        try db.execute(
            sql: "INSERT INTO \(table) (\(keys.joined(separator: ", "))) VALUES (\(marks))",
            arguments: StatementArguments(keys.map { databaseValue(row[$0]) })
        )
    }

    private static func databaseValue(_ value: Any?) -> DatabaseValue {
        switch value {
        case let text as String:
            return text.databaseValue
        case let number as NSNumber:
            return CFNumberIsFloatType(number)
                ? number.doubleValue.databaseValue
                : number.int64Value.databaseValue
        default:
            return .null
        }
    }
}

/// The saved filters of a replay database, as the last read has them.
@MainActor
private final class SavedFilterList {
    private var filters: [SavedTransactionFilter] = []

    func read(_ database: BudgetDatabase) async throws {
        guard case .available(let filters) = try await SavedFilterSQL.fetchSavedTransactionFilters(in: database) else {
            throw OracleReplayError.malformedFixture("the saved filters are unavailable")
        }
        self.filters = filters.sorted { $0.id < $1.id }
    }

    /// The fixture numbers the filters in the order the plan lists them.
    func filter(at index: Int) throws -> SavedTransactionFilter {
        guard filters.indices.contains(index) else { throw OracleReplayError.malformedFixture("no saved filter \(index)") }
        return filters[index]
    }

    func lookup(_ id: String) -> SavedTransactionFilterLookup {
        guard let filter = filters.first(where: { $0.id == id }) else { return .missing }
        return filter.tombstone ? .deleted : .live(filter)
    }
}
