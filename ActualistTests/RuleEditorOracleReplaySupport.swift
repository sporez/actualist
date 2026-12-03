import Foundation
import GRDB
@testable import Actualist

/// Replays the rule editor contract (Actual's `RuleEditor`, `shared/rules.ts` and the rule handlers) through
/// the production rule store and `RuleEditorDraftState`: each case seeds the stored rule into a starter
/// database, reads it back through `RuleSQL.fetchRules`, takes the case's steps the way the rule editor
/// views do, and saves through `RuleSQL.updateRuleMessages`. What is compared is described in
/// `scripts/rule-editor-parity/README.md` ("Swift replay").
@MainActor
enum RuleEditorOracleReplay {
    nonisolated static let domain = "RuleEditor"
    nonisolated static let fileName = "rule-editor-contract.json"
    nonisolated static let manifestName = "rule-editor-manifest.json"
    private static let ruleID = "rule-1"

    /// The set fields `RuleActionEditor` lists for a set action; `payee_name` is behind a feature flag in
    /// Actual and is not offered by either client.
    private static let actionSetFields = ["account", "amount", "category", "date", "notes", "payee", "cleared"]

    nonisolated static func cases() throws -> OracleFixtureCases {
        try OracleFixtureCases(domain: domain, fileName: fileName, outputKey: "expected")
    }

    // MARK: Expected

    /// The compared part of an editor case's expected value. The oracle's `opChoices` and an action row's
    /// `fieldChoices` are not compared: Actualist's action lists are literals in the SwiftUI body.
    static func expected(_ entry: [String: Any]) throws -> OracleValue {
        guard case .object(var fields) = try OracleValue(json: entry["expected"] ?? NSNull()) else {
            throw OracleReplayError.malformedFixture("expected is not an object")
        }
        if case .array(let states)? = fields["states"] {
            fields["states"] = .array(states.map(strippingActionChoices))
        }
        return .object(fields)
    }

    private static func strippingActionChoices(_ state: OracleValue) -> OracleValue {
        guard case .object(var fields) = state, case .array(let actions)? = fields["actions"] else { return state }
        fields["actions"] = .array(actions.map { action in
            guard case .object(var row) = action else { return action }
            row["opChoices"] = nil
            row["fieldChoices"] = nil
            return .object(row)
        })
        return .object(fields)
    }

    // MARK: Replay

    static func replay(_ entry: [String: Any]) async throws -> OracleValue {
        let permit = await OracleReplayGate.shared.acquire()
        defer { permit.release() }
        let input = try OracleJSON.object(entry["input"], "input")
        let steps = try OracleJSON.objects(entry["steps"], "steps")
        let choices = entry["choices"] as? String

        let directory = FileManager.default.temporaryDirectory
            .appending(path: "RuleEditorOracleReplay-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let database = try await OracleReplayDatabase.starter(
            at: directory.appending(path: "db.sqlite"),
            localNodeID: "node1"
        )
        try await seed(database, input: input)

        guard var draft = try await RuleSQL.fetchRules(in: database).first(where: { $0.id == ruleID })?.draft else {
            return .object(["editable": flag(false)])
        }

        var states = [state(step: .string("open"), draft: draft, choices: choices)]
        var unavailable: [OracleValue] = []
        var saves: [OracleValue] = []
        for (position, step) in steps.enumerated() {
            let name = try OracleJSON.string(step, "op")
            if name == "save" {
                saves.append(try await save(draft, step: position, in: database))
                continue
            }
            if !apply(step, name: name, to: &draft) {
                unavailable.append(.number(Double(position)))
            }
            states.append(state(step: .number(Double(position)), draft: draft, choices: choices))
        }
        return .object([
            "editable": flag(true),
            "states": .array(states),
            "unavailable": .array(unavailable),
            "saves": .array(saves),
        ])
    }

    // MARK: Steps

    /// Takes one step the way the editor views do: the field and operation pickers write their binding,
    /// and `RuleConditionEditor`'s `onChange(of: operation)` then runs `valueForChangedOperation`.
    /// Returns false when the control does not offer the choice.
    private static func apply(_ step: [String: Any], name: String, to draft: inout RuleDraft) -> Bool {
        let index = (step["index"] as? Int) ?? 0
        switch name {
        case "conditionField":
            guard draft.conditions.indices.contains(index), let field = step["field"] as? String else { return false }
            let current = draft.conditions[index]
            guard RuleCondition.fieldChoices(including: current.editorField).map { $0.value }.contains(field) else { return false }
            draft.conditions[index] = conditionAfterOperationHook(
                from: current,
                to: RuleEditorDraftState.condition(afterFieldChange: field, from: current)
            )
        case "conditionOp":
            guard draft.conditions.indices.contains(index), let operation = step["value"] as? String else { return false }
            var updated = draft.conditions[index]
            guard RuleCondition.operations(for: updated.editorField).contains(operation) else { return false }
            updated.operation = operation
            draft.conditions[index] = conditionAfterOperationHook(from: draft.conditions[index], to: updated)
        case "actionOp":
            guard draft.actions.indices.contains(index), let operation = step["value"] as? String else { return false }
            draft.actions[index] = RuleEditorDraftState.action(afterOperationChange: operation, from: draft.actions[index])
        case "actionField":
            guard draft.actions.indices.contains(index), let field = step["field"] as? String,
                  actionSetFields.contains(field) else { return false }
            if let updated = RuleEditorDraftState.action(afterFieldChange: field, from: draft.actions[index]) {
                draft.actions[index] = updated
            }
        case "stage":
            draft.stage = (step["value"] as? String).flatMap(RuleStage.init(rawValue:)) ?? .normal
        case "conditionsOp":
            guard let join = (step["value"] as? String).flatMap(RuleConditionJoin.init(rawValue:)) else { return false }
            draft.conditionsJoin = join
        default:
            return false
        }
        return true
    }

    private static func conditionAfterOperationHook(from old: RuleCondition, to new: RuleCondition) -> RuleCondition {
        guard old.operation != new.operation else { return new }
        var updated = new
        updated.value = RuleEditorDraftState.valueForChangedOperation(
            currentValue: new.value,
            operation: new.operation,
            field: new.field
        )
        return updated
    }

    // MARK: State

    private static func state(step: OracleValue, draft: RuleDraft, choices: String?) -> OracleValue {
        let conditions = draft.conditions.enumerated().map { index, condition -> OracleValue in
            let field = condition.editorField
            var row: [String: OracleValue] = [
                "field": .string(field),
                "op": .string(condition.operation),
                "ops": .array(RuleCondition.operations(for: field).map(OracleValue.string)),
            ]
            if choices == "condition", index == 0 {
                row["fieldChoices"] = .array(RuleCondition.fieldChoices(including: field).map { .string($0.value) })
            }
            return .object(row)
        }
        let actions = draft.actions.map { action -> OracleValue in
            var row: [String: OracleValue] = ["op": .string(action.operation)]
            row["field"] = action.operation == "set" ? action.editorField.map(OracleValue.string) ?? .null : .null
            return .object(row)
        }
        return .object(["step": step, "conditions": .array(conditions), "actions": .array(actions)])
    }

    // MARK: Save

    /// The Save button is disabled while `canRoundTripAndEvaluate` is false; otherwise the stored text is
    /// what `RuleSQL.updateRuleMessages` writes for the rule.
    private static func save(_ draft: RuleDraft, step: Int, in database: BudgetDatabase) async throws -> OracleValue {
        guard draft.canRoundTripAndEvaluate else {
            return .object(["step": .number(Double(step)), "blocked": flag(true), "stored": .null])
        }
        var builder = LocalFirstSyncMessageBuilder()
        let messages = try await RuleSQL.updateRuleMessages(
            ruleID: ruleID,
            draft: draft,
            builder: &builder,
            in: database
        )
        func cell(_ column: String) throws -> String? {
            guard let message = messages.first(where: { $0.column == column }) else { return nil }
            return message.serializedValue.hasPrefix("S:") ? String(message.serializedValue.dropFirst(2)) : nil
        }
        func list(_ column: String) throws -> OracleValue {
            guard let text = try cell(column) else {
                throw OracleReplayError.malformedFixture("no \(column) message")
            }
            return try OracleValue(json: JSONSerialization.jsonObject(with: Data(text.utf8)))
        }
        let stage = try cell("stage")
        let join = try cell("conditions_op") ?? ""
        let conditions = try list("conditions")
        let actions = try list("actions")
        let stored: OracleValue = .object([
            "stage": stage.map(OracleValue.string) ?? .null,
            "conditionsOp": .string(join),
            "conditions": conditions,
            "actions": actions,
        ])
        return .object(["step": .number(Double(step)), "blocked": flag(false), "stored": stored])
    }

    private static func flag(_ value: Bool) -> OracleValue {
        .number(value ? 1 : 0)
    }

    // MARK: Labels

    /// The `labels-*` cases: Actual's label for each field, operator and action, compared with the rules
    /// screen's wording after lowercasing. Actualist has no date-specific operator wording.
    static func labels(caseID: String, expected: OracleValue) throws -> OracleValue {
        func texts(_ key: String, _ name: (String) -> String) throws -> OracleValue {
            guard case .object(let table)? = expected.field(key) else {
                throw OracleReplayError.malformedFixture("\(caseID) has no \(key)")
            }
            return .object(table.keys.reduce(into: [:]) { $0[$1] = .string(name($1).lowercased()) })
        }
        switch caseID {
        case "labels-fields":
            return .object(["fields": try texts("fields", RulePresentation.fieldName)])
        case "labels-ops":
            return .object([
                "ops": try texts("ops", RulePresentation.operationName),
                "dateOps": try texts("dateOps", RulePresentation.operationName),
            ])
        case "labels-actions":
            return .object(["actions": try texts("actions", RulePresentation.actionName)])
        default:
            throw OracleReplayError.unknownCase(caseID)
        }
    }

    // MARK: Seeding

    private static func seed(_ database: BudgetDatabase, input: [String: Any]) async throws {
        let stage = input["stage"] as? String
        let conditions = try OracleJSON.string(input, "conditions")
        let actions = try OracleJSON.string(input, "actions")
        let join = try OracleJSON.string(input, "conditionsOp")
        let queue = await database.queue
        let id = ruleID
        try await queue.write { db in
            try db.execute(sql: "DELETE FROM rules")
            try db.execute(
                sql: "INSERT INTO rules (id, stage, conditions, actions, conditions_op, tombstone) VALUES (?, ?, ?, ?, ?, 0)",
                arguments: [id, stage, conditions, actions, join]
            )
        }
    }
}
