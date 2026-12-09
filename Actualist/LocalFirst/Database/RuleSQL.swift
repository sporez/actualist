import Foundation
import GRDB

enum RuleSQL {
    static func fetchRuleEditorOptions(in database: isolated BudgetDatabase) throws -> RuleEditorOptions {
        let accounts = try AccountSQL.fetchAccounts(in: database)
        let categories = try CategorySQL.fetchCategories(in: database)
        let payees = try PayeeSQL.fetchPayees(in: database)
        let accountNames = Dictionary(uniqueKeysWithValues: accounts.map { ($0.id, $0.name) })
        let categoryGroups = try database.queue.read { db -> [RuleEditorChoice] in
            guard try database.tableExists("category_groups", db: db) else { return [] }
            let columns = try database.columnSet(for: "category_groups", db: db)
            guard columns.contains("id"), columns.contains("name") else { return [] }
            let order = ActualSortOrder.byName(columns: columns)
            return try Row.fetchAll(
                db,
                sql: """
                    SELECT id, name
                    FROM category_groups
                    WHERE \(database.predicateForLiveRows(columns: columns))
                    ORDER BY \(order)
                    """
            ).compactMap { row in
                guard let id = row["id"] as String? else { return nil }
                return RuleEditorChoice(id: id, name: row["name"] ?? "")
            }
        }
        return RuleEditorOptions(
            accounts: accounts.map { RuleEditorChoice(id: $0.id, name: $0.name) },
            categories: categories.compactMap { category in
                category.id.map {
                    RuleEditorChoice(id: $0, name: category.name.actualistCategoryNameParts.name)
                }
            },
            categoryGroups: categoryGroups,
            payees: payees.compactMap { payee in
                guard let id = payee.id,
                      let name = PayeeDisplayName.resolve(
                          storedName: payee.name,
                          isTransfer: payee.transferAccount != nil,
                          liveAccountName: payee.transferAccount.flatMap { accountNames[$0] }
                      ) else { return nil }
                return RuleEditorChoice(id: id, name: name, isTransfer: payee.transferAccount != nil)
            }
        )
    }

    static func fetchRules(in database: isolated BudgetDatabase) throws -> [ManagedRule] {
        try database.queue.read { db in
            try fetchRules(in: database, db: db)
        }
    }

    static func fetchRules(in database: isolated BudgetDatabase, db: Database) throws -> [ManagedRule] {
        guard try database.tableExists("rules", db: db) else { return [] }
        let columns = try database.columnSet(for: "rules", db: db)
        guard columns.isSuperset(of: ["id", "conditions", "actions"]) else { return [] }
        let stageColumn = columns.contains("stage") ? "stage" : "NULL"
        let joinColumn = columns.contains("conditions_op") ? "conditions_op" : "'and'"
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT id, \(stageColumn) AS stage, conditions, actions,
                       \(joinColumn) AS conditions_op
                FROM rules
                WHERE \(database.predicateForLiveRows(columns: columns))
                """
        )
        let scheduleIndex = try ScheduleSQL.fetchRuleScheduleIndex(in: database, db: db)
        let completedScheduleRuleIDs = scheduleIndex.completedRuleIDs
        let payeeTargets = try PayeeSQL.payeeMappingTargets(in: database, db: db)
        let decoder = JSONDecoder()

        return rows.compactMap { row in
            guard let id = row["id"] as String? else { return nil }
            let rawStage = row["stage"] as String?
            let rawConditions = row["conditions"] as String? ?? "[]"
            let rawActions = row["actions"] as String? ?? "[]"
            let join = RuleConditionJoin(rawValue: row["conditions_op"] as String? ?? "and") ?? .and
            let stage = rawStage.flatMap(RuleStage.init(rawValue:)) ?? .normal
            let conditions = rawConditions.data(using: .utf8).flatMap {
                try? decoder.decode([RuleCondition].self, from: $0)
            }
            let actions = rawActions.data(using: .utf8).flatMap {
                try? decoder.decode([RuleAction].self, from: $0)
            }
            let mappedConditions = conditions.map { conditions in
                conditions.map { conditionByResolvingPayeeMappings($0, targets: payeeTargets) }
            }
            let decodedDraft = mappedConditions.flatMap { conditions in
                actions.map { actions in
                    RuleDraft(stage: stage, conditionsJoin: join, conditions: conditions, actions: actions)
                }
            }
            let hasOnlyKnownKeys = ruleJSONHasOnlyKnownKeys(rawConditions, kind: .condition)
                && ruleJSONHasOnlyKnownKeys(rawActions, kind: .action)
                && (rawStage == nil || RuleStage(rawValue: rawStage ?? "") != nil)
                && RuleConditionJoin(rawValue: row["conditions_op"] as String? ?? "and") != nil
            let draft = decodedDraft.flatMap {
                hasOnlyKnownKeys && $0.canRoundTripAndEvaluate ? $0 : nil
            }
            let viewOnlyDraft = decodedDraft.flatMap {
                hasOnlyKnownKeys && draft == nil && $0.canRunViewOnly ? $0 : nil
            }
            return ManagedRule(
                id: id,
                draft: draft,
                rawStage: rawStage,
                rawConditionsJSON: rawConditions,
                rawActionsJSON: rawActions,
                payeeIDs: Set(payeeIDs(in: [rawConditions, rawActions]).map { payeeTargets[$0] ?? $0 }),
                isCompletedScheduleRule: completedScheduleRuleIDs.contains(id),
                rawConditionsJoin: row["conditions_op"] as String?,
                viewOnlyDraft: viewOnlyDraft
            )
        }
        .rankedForExecution()
    }

    static func createRuleMessages(
        ruleID: String,
        draft: RuleDraft,
        builder: inout LocalFirstSyncMessageBuilder,
        in database: isolated BudgetDatabase
    ) throws -> [ActualSyncDecodedMessage] {
        try database.queue.read { db in
            let columns = try database.requiredColumns(
                table: "rules",
                required: ["conditions", "actions"],
                db: db
            )
            var messages = try ruleMessages(ruleID: ruleID, draft: draft, columns: columns, builder: &builder)
            if columns.contains("tombstone") {
                messages.append(try builder.revive(dataset: "rules", row: ruleID))
            }
            return messages
        }
    }

    static func updateRuleMessages(
        ruleID: String,
        draft: RuleDraft,
        builder: inout LocalFirstSyncMessageBuilder,
        in database: isolated BudgetDatabase
    ) throws -> [ActualSyncDecodedMessage] {
        try database.queue.read { db in
            let columns = try database.requiredColumns(
                table: "rules",
                required: ["conditions", "actions"],
                db: db
            )
            guard try database.rowExists(table: "rules", rowID: ruleID, db: db) else {
                throw LocalFirstError.invalidLocalWrite("rule no longer exists")
            }
            return try ruleMessages(ruleID: ruleID, draft: draft, columns: columns, builder: &builder)
        }
    }

    static func deleteRuleMessages(
        ruleID: String,
        builder: inout LocalFirstSyncMessageBuilder,
        in database: isolated BudgetDatabase
    ) throws -> [ActualSyncDecodedMessage] {
        try database.queue.read { db in
            _ = try database.requiredColumns(table: "rules", required: ["tombstone"], db: db)
            guard try database.rowExists(table: "rules", rowID: ruleID, db: db) else {
                throw LocalFirstError.invalidLocalWrite("rule no longer exists")
            }
            return [try builder.tombstone(dataset: "rules", row: ruleID)]
        }
    }

    static func ruleMessages(
        ruleID: String,
        draft: RuleDraft,
        columns: Set<String>,
        builder: inout LocalFirstSyncMessageBuilder
    ) throws -> [ActualSyncDecodedMessage] {
        guard draft.canRoundTripAndEvaluate else {
            throw LocalFirstError.refusedChange("This rule uses fields Actualist cannot check yet.")
        }
        let conditions = try RuleStoredJSON.text(draft.conditions.map(\.storedForm))
        let actions = try RuleStoredJSON.text(draft.actions)
        var messages = [
            try builder.makeMessage(dataset: "rules", row: ruleID, column: "conditions", value: .string(conditions)),
            try builder.makeMessage(dataset: "rules", row: ruleID, column: "actions", value: .string(actions))
        ]
        if columns.contains("stage") {
            messages.append(try builder.makeMessage(
                dataset: "rules",
                row: ruleID,
                column: "stage",
                value: draft.stage.databaseValue.map(LocalFirstSyncValue.string) ?? .null
            ))
        }
        if columns.contains("conditions_op") {
            messages.append(try builder.makeMessage(
                dataset: "rules", row: ruleID, column: "conditions_op", value: .string(draft.conditionsJoin.rawValue)
            ))
        }
        return messages
    }

    private enum RuleJSONKind {
        case condition
        case action

        var allowedKeys: Set<String> {
            switch self {
            case .condition: ["field", "op", "value", "type", "options"]
            case .action: ["op", "field", "value", "type", "options"]
            }
        }
    }

    private static func ruleJSONHasOnlyKnownKeys(_ json: String, kind: RuleJSONKind) -> Bool {
        guard let data = json.data(using: .utf8),
              let objects = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return false
        }
        return objects.allSatisfy { Set($0.keys).isSubset(of: kind.allowedKeys) }
    }

    private static func conditionByResolvingPayeeMappings(
        _ condition: RuleCondition,
        targets: [String: String]
    ) -> RuleCondition {
        guard ["payee", "description"].contains(condition.field),
              condition.type.map({ RuleCondition.ValueKind(rawValue: $0) != nil }) ?? true else {
            return condition
        }
        var resolved = condition
        switch condition.operation {
        case "is", "isNot":
            if case .string(let value) = condition.value {
                resolved.value = .string(targets[value] ?? value)
            }
        case "oneOf", "notOneOf":
            if case .array(let values) = condition.value {
                resolved.value = .array(values.map { value in
                    guard case .string(let id) = value else { return value }
                    return .string(targets[id] ?? id)
                })
            }
        default: break
        }
        return resolved
    }

    private static func payeeIDs(in jsonStrings: [String]) -> Set<String> {
        var result = Set<String>()
        for json in jsonStrings {
            guard let data = json.data(using: .utf8),
                  let value = try? JSONSerialization.jsonObject(with: data) else { continue }
            collectPayeeIDs(in: value, result: &result)
        }
        return result
    }

    private static func collectPayeeIDs(in value: Any, result: inout Set<String>) {
        if let object = value as? [String: Any] {
            let field = object["field"] as? String
            if field == "payee" || field == "description" {
                collectStringValues(in: object["value"], result: &result)
            }
            for nested in object.values { collectPayeeIDs(in: nested, result: &result) }
        } else if let array = value as? [Any] {
            for nested in array { collectPayeeIDs(in: nested, result: &result) }
        }
    }

    private static func collectStringValues(in value: Any?, result: inout Set<String>) {
        if let string = value as? String { result.insert(string) }
        else if let array = value as? [Any] {
            for nested in array { collectStringValues(in: nested, result: &result) }
        } else if let object = value as? [String: Any] {
            for nested in object.values { collectStringValues(in: nested, result: &result) }
        }
    }
}
