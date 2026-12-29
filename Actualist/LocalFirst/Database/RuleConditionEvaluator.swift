import Foundation

struct RuleEvaluationSplit: Equatable, Sendable {
    var id: String? = nil
    var categoryID: String?
    var amount: Int
    var payeeID: String? = nil
    var notes: String? = nil
    var sortOrder: Double? = nil
}

struct RuleEvaluationContext {
    var evaluationID = "parent-1"
    var accountID: String
    var accountName: String
    var accountIsOffBudget: Bool
    var amount: Int
    var categoryID: String?
    var categoryName: String?
    var categoryGroupID: String?
    var categoryGroupName: String?
    var date: Date
    var dateTimeZone: TimeZone = .autoupdatingCurrent
    var notes: String?
    var payeeID: String?
    var payeeName: String
    var importedPayee: String?
    var cleared: Bool
    var reconciled: Bool
    var isTransfer: Bool
    var isParent: Bool
    var isChild = false
    var parentID: String? = nil
    var sortOrder: Double? = nil
    var startingBalance = false
    var balance = 0
    var balanceOfPrefetch: [String: Int] = [:]
    var scheduleID: String? = nil
    var deletesTransaction = false
    var skippedUnsupportedRule = false
    var splits: [RuleEvaluationSplit] = []
    var accountNames: [String: String]
    var offBudgetAccountIDs: Set<String>
    var categoryNames: [String: String]
    var categoryGroupsByCategoryID: [String: String]
    var categoryGroupNames: [String: String]
    var payeeNames: [String: String]
}

enum RuleConditionEvaluator {
    static func applying(
        _ rules: [ManagedRule],
        to context: RuleEvaluationContext,
        schedules: RuleScheduleIndex = .empty
    ) -> RuleEvaluationContext {
        var result = context
        let candidatePayeeID = context.payeeID
        let candidateImportedPayee = context.importedPayee
        let attachedRuleID = schedules.ruleID(forScheduleID: context.scheduleID)
        for rule in rules {
            if schedules.shouldSkip(ruleID: rule.id, attachedRuleID: attachedRuleID) {
                continue
            }
            let forceExecute = schedules.shouldForceExecute(
                ruleID: rule.id,
                attachedRuleID: attachedRuleID
            )
            guard let execution = rule.executionDraft() else { continue }
            guard RuleCandidateIndex.isCandidate(
                execution, payeeID: candidatePayeeID, importedPayee: candidateImportedPayee
            ) else { continue }
            if forceExecute {
                guard execution.conditions.allSatisfy(RuleConditionRange.hasValidBounds) else { continue }
            } else {
                guard conditionsMatch(execution, context: result, readsTransferAndParent: false) else { continue }
            }
            guard execution.actions.allSatisfy(\.canExecuteAtRuntime) else {
                if execution.actions.contains(where: \.isUnsupportedAdvancedAction) {
                    result.skippedUnsupportedRule = true
                }
                continue
            }
            // Actual only marks the transaction deleted; later rules and this rule's other actions still run.
            let actions = execution.actions.filter { $0.operation != "delete-transaction" }
            if actions.count != execution.actions.count { result.deletesTransaction = true }
            if actions.contains(where: { ($0.splitIndex ?? 0) != 0 || $0.operation == "set-split-amount" }) {
                guard RuleSplitActionExecutor.apply(actions: actions, context: &result) else {
                    if !execution.hasContiguousSplits {
                        result.skippedUnsupportedRule = true
                    }
                    continue
                }
                // The split executor projects transaction rows; the schedule link belongs to the parent context.
                for action in actions where action.operation == "link-schedule" && (action.splitIndex ?? 0) == 0 {
                    apply(action: action, context: &result)
                }
            } else {
                for action in actions {
                    apply(action: action, context: &result)
                }
            }
        }
        return result
    }

    /// `readsTransferAndParent` is false while rules run on a transaction: Actual's `runRules` never
    /// fills `transfer` or `parent`, so conditions on them cannot match. Matching saved transactions
    /// (the editor's preview) reads the real values.
    static func conditionsMatch(
        _ draft: RuleDraft,
        context: RuleEvaluationContext,
        readsTransferAndParent: Bool = true
    ) -> Bool {
        // Actual does not load a rule with a malformed range, even for an OR rule.
        guard !draft.conditions.isEmpty,
              draft.conditions.allSatisfy(RuleConditionRange.hasValidBounds) else { return false }
        let matches = draft.conditions.map {
            conditionMatches($0, context: context, readsTransferAndParent: readsTransferAndParent)
        }
        return draft.conditionsJoin == .and
            ? matches.allSatisfy { $0 }
            : matches.contains(true)
    }

    static func conditionMatches(
        _ condition: RuleCondition,
        context: RuleEvaluationContext,
        readsTransferAndParent: Bool = true
    ) -> Bool {
        let field = RulePresentation.presentationField(condition.field)
        if !readsTransferAndParent, field == "transfer" || field == "parent" { return false }
        if field == "account" && condition.operation == "onBudget" {
            return !context.accountIsOffBudget
        }
        if field == "account" && condition.operation == "offBudget" {
            return context.accountIsOffBudget
        }

        let kind = RuleCondition.valueKind(for: field)
        var actual: RuleJSONValue
        switch field {
        case "account": actual = .string(context.accountID)
        case "amount": actual = .number(Double(context.amount))
        case "category": actual = context.categoryID.map(RuleJSONValue.string) ?? .null
        case "category_group": actual = context.categoryGroupID.map(RuleJSONValue.string) ?? .null
        case "date": actual = .string(ActualDateOnly.dayID(from: context.date, timeZone: context.dateTimeZone))
        case "notes": actual = .string(context.notes ?? "")
        case "payee": actual = context.payeeID.map(RuleJSONValue.string) ?? .null
        case "imported_payee": actual = .string(context.importedPayee ?? "")
        case "payee_name": actual = .string(context.payeeName)
        case "cleared": actual = .bool(context.cleared)
        case "reconciled": actual = .bool(context.reconciled)
        case "transfer": actual = .bool(context.isTransfer)
        case "parent": actual = .bool(context.isParent)
        default: return false
        }

        if field == "amount", let options = condition.options {
            if options["outflow"] == .bool(true) {
                guard context.amount <= 0 else { return false }
                actual = .number(-Double(context.amount))
            } else if options["inflow"] == .bool(true) {
                guard context.amount >= 0 else { return false }
            }
        }

        if condition.operation == "isbetween" {
            return isWithinRange(actual: actual, value: condition.value, kind: kind)
        }

        if ["contains", "doesNotContain", "matches"].contains(condition.operation) {
            switch field {
            case "account": actual = .string(context.accountName)
            case "category":
                guard context.categoryID != nil else { return false }
                actual = .string(context.categoryName ?? "")
            case "category_group":
                guard context.categoryGroupID != nil else { return false }
                actual = .string(context.categoryGroupName ?? "")
            default: break
            }
        }

        if kind == .date {
            return compareDate(actual: actual, operation: condition.operation, expected: condition.value)
        }
        if kind == .string, !isTextEqualityActualAccepts(condition, field: field) { return false }
        return compare(actual: actual, operation: condition.operation, expected: condition.value, kind: kind)
    }

    /// Actual refuses a rule that lists notes or compares text with another JSON type,
    /// so its negated form must not match either. A list drops its null entries.
    private static func isTextEqualityActualAccepts(_ condition: RuleCondition, field: String) -> Bool {
        switch (condition.operation, condition.value) {
        case ("is", .string), ("isNot", .string):
            return true
        case ("is", _), ("isNot", _):
            return false
        case ("oneOf", .array(let values)), ("notOneOf", .array(let values)):
            return field != "notes" && values.allSatisfy { value in
                switch value {
                case .string, .null: true
                case .bool, .number, .array, .object: false
                }
            }
        default:
            return true
        }
    }

    private static func compare(
        actual: RuleJSONValue,
        operation: String,
        expected: RuleJSONValue,
        kind: RuleCondition.ValueKind?
    ) -> Bool {
        switch operation {
        case "is": return equivalent(actual, expected, kind: kind)
        case "isNot": return !equivalent(actual, expected, kind: kind)
        case "oneOf", "notOneOf":
            guard actual != .null, case .array(let values) = expected else { return false }
            let contains = values.contains { equivalent(actual, $0, kind: kind) }
            return operation == "oneOf" ? contains : !contains
        case "contains", "doesNotContain", "matches", "hasTags", "hasAnyTag":
            guard actual != .null else { return false }
            let actualText = comparisonText(actual).lowercased()
            let expectedText = normalizedExpectedText(comparisonText(expected), kind: kind)
            let matches: Bool
            if operation == "matches" {
                matches = RuleRegexCache.expression(for: expectedText)
                    .map { $0.firstMatch(in: actualText, range: NSRange(actualText.startIndex..., in: actualText)) != nil }
                    ?? false
            } else if operation == "hasTags" || operation == "hasAnyTag" {
                let tags = extractTags(expectedText)
                let tagMatches = tags.map { tag in
                    let pattern = "(?<!#)\(NSRegularExpression.escapedPattern(for: tag))([\\s#]|$)"
                    return actualText.range(of: pattern, options: .regularExpression) != nil
                }
                matches = operation == "hasTags" ? tagMatches.allSatisfy { $0 } : tagMatches.contains(true)
            } else {
                matches = actualText.contains(expectedText)
            }
            return operation == "doesNotContain" ? !matches : matches
        case "gt", "gte", "lt", "lte", "isapprox":
            guard let lhs = actual.number, let rhs = expected.number else { return false }
            switch operation {
            case "gt": return lhs > rhs
            case "gte": return lhs >= rhs
            case "lt": return lhs < rhs
            case "lte": return lhs <= rhs
            default:
                let threshold = RuleConditionRange.approximateAmountThreshold(rhs)
                return lhs >= rhs - threshold && lhs <= rhs + threshold
            }
        default: return false
        }
    }

    /// `actual` already carries the outflow magnitude of a directional amount condition.
    private static func isWithinRange(
        actual: RuleJSONValue,
        value: RuleJSONValue,
        kind: RuleCondition.ValueKind?
    ) -> Bool {
        switch (kind, actual) {
        case (.number?, .number(let amount)):
            return RuleConditionRange.amountBounds(value)?.closed.contains(amount) == true
        case (.date?, .string(let dayID)):
            guard let day = TransactionQueryDay(rawValue: dayID) else { return false }
            return RuleConditionRange.dateBounds(value)?.closed.contains(day) == true
        default:
            return false
        }
    }

    private static func comparisonText(_ value: RuleJSONValue) -> String {
        switch value {
        case .null:
            return ""
        case .bool(let enabled):
            return enabled ? "true" : "false"
        case .number(let number):
            guard number.isFinite else { return "" }
            if let integer = Int(exactly: number) {
                return String(integer)
            }
            return String(number)
        case .string(let text):
            return text
        case .array(let values):
            return values.map(comparisonText).joined(separator: ", ")
        case .object:
            return ""
        }
    }

    private static func compareDate(actual: RuleJSONValue, operation: String, expected: RuleJSONValue) -> Bool {
        if case .string(let actualDate) = actual, case .object = expected {
            return RuleRecurrenceDateMatcher.matches(dayID: actualDate, operation: operation, recurrence: expected)
        }
        guard case .string(let actualDate) = actual, case .string(let expectedDate) = expected else { return false }
        switch operation {
        case "is":
            switch expectedDate.count {
            case 4: return actualDate.hasPrefix(expectedDate + "-")
            case 7: return actualDate.hasPrefix(expectedDate + "-")
            case 10: return actualDate == expectedDate
            default: return false
            }
        case "isapprox":
            guard let distance = ActualDateOnly.dayDistance(from: actualDate, to: expectedDate) else { return false }
            return abs(distance) <= 2
        case "gt": return actualDate > expectedDate
        case "gte": return actualDate >= expectedDate
        case "lt": return actualDate < expectedDate
        case "lte": return actualDate <= expectedDate
        default: return false
        }
    }

    private static func equivalent(
        _ lhs: RuleJSONValue,
        _ rhs: RuleJSONValue,
        kind: RuleCondition.ValueKind?
    ) -> Bool {
        if kind == .number, let lhsNumber = lhs.number, let rhsNumber = rhs.number {
            return lhsNumber == rhsNumber
        }
        switch (lhs, rhs) {
        case (.null, .null): return true
        case (.bool(let lhs), .bool(let rhs)): return lhs == rhs
        case (.string(let lhs), .string(let rhs)):
            return kind == .string
                ? lhs.lowercased() == rhs.lowercased()
                : lhs == rhs
        default: return false
        }
    }

    private static func normalizedExpectedText(_ value: String, kind: RuleCondition.ValueKind?) -> String {
        kind == .string ? value.lowercased() : value
    }

    private static func extractTags(_ value: String) -> [String] {
        guard let expression = try? NSRegularExpression(pattern: "#*([^#\\s]+)") else { return [] }
        let range = NSRange(value.startIndex..., in: value)
        var seen = Set<String>()
        var tags: [String] = []
        for match in expression.matches(in: value, range: range) {
            guard let tagRange = Range(match.range(at: 1), in: value) else { continue }
            let tag = "#" + value[tagRange]
            if seen.insert(tag).inserted { tags.append(tag) }
        }
        return tags
    }

    static func apply(action: RuleAction, context: inout RuleEvaluationContext) {
        switch action.operation {
        case "set":
            switch action.editorField {
            case "account":
                if case .string(let value) = action.value {
                    context.accountID = value
                    context.accountName = context.accountNames[value] ?? ""
                    context.accountIsOffBudget = context.offBudgetAccountIDs.contains(value)
                }
            case "amount":
                if let value = action.value.number, let amount = Int(exactly: value.rounded()) {
                    context.amount = amount
                }
            case "category":
                context.categoryID = action.value.nonEmptyString
                context.categoryName = context.categoryID.flatMap { context.categoryNames[$0] }
                context.categoryGroupID = context.categoryID.flatMap { context.categoryGroupsByCategoryID[$0] }
                context.categoryGroupName = context.categoryGroupID.flatMap { context.categoryGroupNames[$0] }
            case "date":
                if case .string(let value) = action.value,
                   let date = ActualDateOnly.date(from: value, timeZone: context.dateTimeZone) {
                    context.date = date
                }
            case "notes":
                // Unlike the other text fields, an empty note is stored as an empty note.
                if case .string(let notes) = action.value { context.notes = notes } else { context.notes = nil }
            case "payee":
                // payee_name stays what it was before any rule ran, as in Actual.
                context.payeeID = action.value.nonEmptyString
            case "cleared":
                if case .bool(let value) = action.value { context.cleared = value }
            default: break
            }
        case "prepend-notes":
            if case .string(let value) = action.value { context.notes = value + (context.notes ?? "") }
        case "append-notes":
            if case .string(let value) = action.value { context.notes = (context.notes ?? "") + value }
        case "link-schedule":
            if case .string(let value) = action.value, !value.isEmpty {
                context.scheduleID = value
            }
        default: break
        }
    }
}
