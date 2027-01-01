import Foundation

/// One condition of a transaction filter: how the list runs it, and the JSON it is stored as.
///
/// A list, the filter editor and a save pass these on whole, so a condition nobody edited is written
/// back as it was read, details Actualist does not show included. Two conditions that select the same
/// rows can store different JSON, and the same condition can be stored twice, so nothing that saves,
/// compares or shows conditions starts from the query.
struct SavedFilterCondition: Identifiable, Hashable, Sendable {
    /// Which of a list's conditions this is. An edit keeps it.
    let id: UUID
    let stored: RuleJSONValue
    let query: TransactionQueryCondition

    /// A condition made here. Nil for one a saved filter cannot hold.
    init?(_ query: TransactionQueryCondition, id: UUID = UUID()) {
        guard let rule = RuleCondition(savedQueryCondition: query) else { return nil }
        self.init(id: id, stored: rule.savedFilterJSON, query: query)
    }

    fileprivate init(id: UUID = UUID(), stored: RuleJSONValue, query: TransactionQueryCondition) {
        self.id = id
        self.stored = stored
        self.query = query
    }

    var rule: RuleCondition? { RuleCondition(savedFilterJSON: stored) }

    /// This condition after an edit, in the same place. Unchanged, it keeps its JSON. A range changes
    /// only the bound that was edited and keeps the other keys Actual ignores in it.
    func replacing(with edited: TransactionQueryCondition) -> Self? {
        guard edited != query else { return self }
        guard let replacement = Self(edited, id: id) else { return nil }
        guard case .object(var object) = stored, case .object(let changed) = replacement.stored,
              case .object(var bounds)? = object["value"], case .object(let newBounds)? = changed["value"],
              query.isSameKindOfRange(as: edited) else { return replacement }
        bounds.merge(newBounds) { $1 }
        object["value"] = .object(bounds)
        return Self(id: id, stored: .object(object), query: edited)
    }

    /// Whether two lists of conditions say the same, for "modified", for asking before a replacement
    /// and for whether a save writes anything. Each condition pairs with exactly one of the other list,
    /// in any order, by its JSON: key order does not matter, extra keys and types do. The field name
    /// earlier versions stored for a payee counts as the current one.
    static func areSame(
        _ lhs: [Self], joinedBy lhsJoin: TransactionQueryJoin,
        _ rhs: [Self], joinedBy rhsJoin: TransactionQueryJoin
    ) -> Bool {
        lhsJoin == rhsJoin && occurrenceCounts(lhs) == occurrenceCounts(rhs)
    }

    private static func occurrenceCounts(_ conditions: [Self]) -> [RuleJSONValue: Int] {
        conditions.reduce(into: [:]) { counts, condition in
            counts[condition.storedWithPublicPayeeField, default: 0] += 1
        }
    }

    /// `stored`, with a payee under the name Actual reads instead of the one earlier versions stored.
    /// Everything else stays as it is.
    var storedWithPublicPayeeField: RuleJSONValue {
        guard case .object(var object) = stored, object["field"] == .string("description") else { return stored }
        object["field"] = .string("payee")
        return .object(object)
    }
}

/// How Actualist can use one stored condition.
enum SavedFilterConditionReading {
    case supported(SavedFilterCondition)
    /// Actual runs it and Actualist does not.
    case unsupported
    /// Actual cannot build it and leaves it out, so the rest of the filter would show other rows than
    /// its name says.
    case unreadable

    init(_ stored: RuleJSONValue) {
        guard case .object(let object) = stored else {
            self = .unreadable
            return
        }
        // A raw query under a name of its own, which Actual never builds as a condition.
        guard object["customName"] == nil, object["queryFilter"] == nil else {
            self = .unsupported
            return
        }
        guard let rule = RuleCondition(savedFilterJSON: stored), rule.isBuiltByActual else {
            self = .unreadable
            return
        }
        // Actual ignores any other key of the condition and of its options. They stay in the stored JSON.
        guard let query = TransactionQueryCondition(savedRuleCondition: rule) else {
            self = .unsupported
            return
        }
        self = .supported(SavedFilterCondition(stored: stored, query: query))
    }
}

private extension TransactionQueryCondition {
    /// Two date ranges, or two amount ranges of one direction. They differ only in their bounds.
    func isSameKindOfRange(as other: Self) -> Bool {
        switch (self, other) {
        case (.range(.date), .range(.date)): true
        case (.range(.amount(_, let lhs)), .range(.amount(_, let rhs))): lhs == rhs
        default: false
        }
    }
}

extension RuleCondition {
    /// The object a saved filter stores for this condition.
    fileprivate var savedFilterJSON: RuleJSONValue {
        var object: [String: RuleJSONValue] = [
            "field": .string(field), "op": .string(operation), "value": value,
        ]
        if let type { object["type"] = .string(type) }
        if let options { object["options"] = .object(options) }
        return .object(object)
    }

    /// Nil without a field, an operator or a value.
    init?(savedFilterJSON: RuleJSONValue) {
        guard case .object(let object) = savedFilterJSON,
              case .string(let field)? = object["field"],
              case .string(let operation)? = object["op"],
              let value = object["value"] else { return nil }
        var type: String?
        switch object["type"] {
        case nil, .null?: break
        case .string(let name)?: type = name
        default: return nil
        }
        var options: [String: RuleJSONValue]?
        switch object["options"] {
        case nil, .null?: break
        case .object(let values)?: options = values
        default: return nil
        }
        self.init(field: field, operation: operation, value: value, type: type, options: options)
    }
}

private extension RuleCondition {
    /// Whether Actual's `Condition` (server/rules/condition.ts, with `FIELD_INFO` in shared/rules.ts)
    /// accepts the field, operator and value. `description`, which earlier Actualist versions stored for
    /// a payee, is read as one here and renamed after a sync.
    var isBuiltByActual: Bool {
        switch field {
        case "payee", "description", "category", "category_group", "account":
            switch operation {
            case "oneOf", "notOneOf": value.isArray
            case "and": value.isArray && field.hasPrefix("category")
            case "onBudget", "offBudget": field == "account"
            case "is", "isNot", "contains", "doesNotContain", "matches": true
            default: false
            }
        case "notes", "imported_payee", "payee_name":
            isTextConditionBuiltByActual
        case "amount":
            switch operation {
            case "isbetween": RuleConditionRange.amountBounds(value) != nil
            case "is", "isapprox", "gt", "gte", "lt", "lte": value.isNumber
            default: false
            }
        case "date":
            isDateConditionBuiltByActual
        case "cleared", "reconciled", "transfer", "parent":
            operation == "is" && value.isBool
        default:
            false
        }
    }

    private var isTextConditionBuiltByActual: Bool {
        switch operation {
        case "oneOf", "notOneOf":
            guard field != "notes", case .array(let entries) = value else { return false }
            // An empty entry is left out; any other must be text.
            return entries.allSatisfy { $0.isString || $0 == .null || $0 == .bool(false) || $0 == .number(0) }
        case "is", "isNot":
            return value.isString
        case "hasTags", "hasAnyTag":
            return field != "imported_payee" && value.isString && value != .string("")
        case "contains", "doesNotContain", "matches":
            return value.isString && value != .string("")
        default:
            return false
        }
    }

    private var isDateConditionBuiltByActual: Bool {
        if operation == "isbetween" { return RuleConditionRange.dateBounds(value) != nil }
        guard ["is", "isapprox", "gt", "gte", "lt", "lte"].contains(operation) else { return false }
        switch value {
        case .string(let text):
            if let day = TransactionQueryDay(rawValue: text), day.rawValue == text { return true }
            return operation == "is" && TransactionQueryPeriod(rawValue: text) != nil
        case .object(let recurrence):
            // A repeating date works only where Actual compares whole days.
            return ["is", "isapprox"].contains(operation) && recurrence["frequency"] != nil && recurrence["frequency"] != .null
        default:
            return false
        }
    }
}

private extension RuleJSONValue {
    var isArray: Bool { if case .array = self { true } else { false } }
    var isBool: Bool { if case .bool = self { true } else { false } }
    var isNumber: Bool { if case .number = self { true } else { false } }
    var isString: Bool { if case .string = self { true } else { false } }
}
