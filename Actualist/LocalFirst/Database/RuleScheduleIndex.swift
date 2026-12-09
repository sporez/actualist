import Foundation

/// Live `schedules.rule` relationship used by loot-core `runRules$1`.
///
/// Completed and tombstoned schedule rows are excluded from the active map so
/// they never force-exec. `link-schedule` still executes from raw rule actions;
/// this index only answers skip / force-exec.
struct RuleScheduleIndex: Hashable, Sendable {
    static let empty = RuleScheduleIndex(ruleIDByScheduleID: [:], completedRuleIDs: [], liveCompletedRuleIDs: [])

    /// Active, non-tombstoned, non-completed `schedules.id -> schedules.rule`.
    let ruleIDByScheduleID: [String: String]
    /// Rules owned only by completed or tombstoned schedules.
    let completedRuleIDs: Set<String>
    /// Rules of completed, non-tombstoned schedules, even if an active one shares the rule.
    let liveCompletedRuleIDs: Set<String>

    var liveLinkedRuleIDs: Set<String> {
        Set(ruleIDByScheduleID.values)
    }

    func ruleID(forScheduleID scheduleID: String?) -> String? {
        guard let scheduleID, !scheduleID.isEmpty else { return nil }
        return ruleIDByScheduleID[scheduleID]
    }

    func shouldForceExecute(ruleID: String, attachedRuleID: String?) -> Bool {
        guard let attachedRuleID else { return false }
        return ruleID == attachedRuleID && !completedRuleIDs.contains(ruleID)
    }

    func shouldSkip(ruleID: String, attachedRuleID: String?) -> Bool {
        // As in Actual, a completed schedule's rule must not link a matching transaction. A transaction
        // that came from an active schedule also skips every other schedule-linked rule.
        guard let attachedRuleID else { return liveCompletedRuleIDs.contains(ruleID) }
        return ruleID != attachedRuleID
            && (liveLinkedRuleIDs.contains(ruleID) || completedRuleIDs.contains(ruleID))
    }
}

extension ManagedRule {
    /// Conditions and actions that can run even when the rule is not editable,
    /// including older rows whose original JSON is the only available representation.
    func executionDraft() -> RuleDraft? {
        if let draft = draft ?? viewOnlyDraft { return draft }
        let decoder = JSONDecoder()
        guard let conditionData = rawConditionsJSON.data(using: .utf8),
              let actionData = rawActionsJSON.data(using: .utf8),
              let conditions = try? decoder.decode([RuleCondition].self, from: conditionData),
              let actions = try? decoder.decode([RuleAction].self, from: actionData),
              !conditions.isEmpty,
              !actions.isEmpty else {
            return nil
        }
        let join = rawConditionsJoin.flatMap(RuleConditionJoin.init(rawValue:)) ?? .and
        let stage = rawStage.flatMap(RuleStage.init(rawValue:)) ?? .normal
        return RuleDraft(
            stage: stage,
            conditionsJoin: join,
            conditions: conditions,
            actions: actions
        )
    }
}

extension RuleAction {
    private static var splitAllocationMethods: Set<String> {
        ["fixed-amount", "fixed-percent", "remainder", "formula"]
    }

    var isUnsupportedAdvancedAction: Bool {
        switch operation {
        case "set":
            return options?["formula"] != nil || options?["template"] != nil
                || editorField == "payee_name" || editorField == "transfer"
        case "set-split-amount":
            return splitMethod.map(Self.splitAllocationMethods.contains) != true
        default:
            return false
        }
    }

    /// What a stored action needs to run. Looser than `canRoundTripAndEvaluate`,
    /// so a rule the editor cannot save keeps running.
    var canExecuteAtRuntime: Bool {
        if operation == "link-schedule" {
            if case .string(let scheduleID) = value { return !scheduleID.isEmpty }
            return false
        }
        if targetsSplitTransaction {
            return canExecuteSplitAction
        }
        guard options?.isEmpty ?? true else { return false }
        switch operation {
        case "set": return hasRunnableSetValue
        case "prepend-notes", "append-notes", "delete-transaction": return hasRunnableNotesShape
        default: return false
        }
    }

    /// One-based Actual 26.8.1 split contract. Index 0 is apply-to-all.
    /// Formula `set` / Handlebars / QUERY stay fail-closed.
    var canExecuteSplitAction: Bool {
        guard hasSupportedSplitRuntimeOptions else { return false }
        switch operation {
        case "set-split-amount":
            guard let method = splitMethod,
                  Self.splitAllocationMethods.contains(method) else {
                return false
            }
            if method == "formula" {
                guard case .string(let formula) = options?["formula"], formula.hasPrefix("=") else {
                    return false
                }
            } else if options?["formula"] != nil {
                return false
            }
            return true
        case "set":
            guard options?["formula"] == nil, options?["template"] == nil else { return false }
            return hasRunnableSetValue
        case "prepend-notes", "append-notes":
            return hasRunnableNotesShape
        case "delete-transaction":
            // Deleting a single split is not supported.
            return (splitIndex ?? 0) == 0 && hasRunnableNotesShape
        default:
            return false
        }
    }

    private var hasSupportedSplitRuntimeOptions: Bool {
        let options = options ?? [:]
        let allowed: Set<String> = ["splitIndex", "method", "formula"]
        guard Set(options.keys).isSubset(of: allowed) else { return false }
        if let index = options["splitIndex"] {
            switch index {
            case .number(let number):
                guard number.isFinite, number >= 0, number == number.rounded(), number < 100 else {
                    return false
                }
            case .string(let text):
                guard let value = Int(text), value >= 0, value < 100 else { return false }
            default:
                return false
            }
        }
        if let method = options["method"] {
            guard case .string(let name) = method,
                  Self.splitAllocationMethods.contains(name) else {
                return false
            }
        }
        if let formula = options["formula"] {
            guard case .string = formula else { return false }
        }
        return true
    }
}
