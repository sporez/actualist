import Foundation

protocol RuleRepositoryProtocol: Sendable {
    @MainActor
    func cachedRules(budgetID: String) -> [ManagedRule]?

    @MainActor
    func refreshRules(budgetID: String) async throws

    @MainActor
    func ruleEditorOptions(budgetID: String) async throws -> RuleEditorOptions

    @MainActor
    func matchingTransactions(
        budgetID: String,
        draft: RuleDraft,
        limit: Int
    ) async throws -> RuleTransactionMatchPreview

    @MainActor
    func createRuleAndRefresh(budgetID: String, draft: RuleDraft) async throws

    @MainActor
    func updateRuleAndRefresh(budgetID: String, ruleID: String, draft: RuleDraft) async throws

    @MainActor
    func deleteRuleAndRefresh(budgetID: String, ruleID: String) async throws
}

struct RuleEditorOptions: Hashable, Sendable {
    let accounts: [RuleEditorChoice]
    let categories: [RuleEditorChoice]
    let categoryGroups: [RuleEditorChoice]
    let payees: [RuleEditorChoice]
}

struct RuleEditorChoice: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let isTransfer: Bool

    init(id: String, name: String, isTransfer: Bool = false) {
        self.id = id
        self.name = name
        self.isTransfer = isTransfer
    }
}

struct RuleTransactionMatchPreview: Hashable, Sendable {
    let transactions: [RuleTransactionMatch]
    let totalCount: Int
}

struct RuleTransactionMatch: Identifiable, Hashable, Sendable {
    let id: String
    let date: String
    let payeeName: String
    let categoryName: String
    let accountName: String
    let amountMinorUnits: Int
}

enum RuleStage: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case pre
    case normal
    case post

    var id: String { rawValue }

    var databaseValue: String? {
        self == .normal ? nil : rawValue
    }

    var displayName: String {
        switch self {
        case .pre: "Before other rules"
        case .normal: "Normal"
        case .post: "After other rules"
        }
    }
}

enum RuleConditionJoin: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case and
    case or

    var id: String { rawValue }
    var displayName: String { rawValue.uppercased() }
}

indirect enum RuleJSONValue: Hashable, Sendable, Codable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([RuleJSONValue])
    case object([String: RuleJSONValue])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([RuleJSONValue].self) { self = .array(value) }
        else { self = .object(try container.decode([String: RuleJSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

}

struct RuleCondition: Hashable, Sendable, Codable, Identifiable {
    var id = UUID()
    var field: String
    var operation: String
    var value: RuleJSONValue
    var type: String?
    var options: [String: RuleJSONValue]?

    enum CodingKeys: String, CodingKey {
        case field
        case operation = "op"
        case value, type, options
    }

    init(
        field: String,
        operation: String,
        value: RuleJSONValue,
        type: String? = nil,
        options: [String: RuleJSONValue]? = nil
    ) {
        self.field = field
        self.operation = operation
        self.value = value
        self.type = type
        self.options = options
    }
}

struct RuleAction: Hashable, Sendable, Codable, Identifiable {
    var id = UUID()
    var operation: String
    var field: String?
    var value: RuleJSONValue {
        didSet { valueIsAbsent = false }
    }
    var type: String?
    var options: [String: RuleJSONValue]?
    /// Stored with no `value` key, which a save keeps until the value is assigned.
    private(set) var valueIsAbsent = false

    enum CodingKeys: String, CodingKey {
        case operation = "op"
        case field, value, type, options
    }

    init(
        operation: String,
        field: String? = nil,
        value: RuleJSONValue = .null,
        type: String? = nil,
        options: [String: RuleJSONValue]? = nil
    ) {
        self.operation = operation
        self.field = field
        self.value = value
        self.type = type
        self.options = options
    }

    /// Actual writes `delete-transaction` with no `value` key.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        operation = try container.decode(String.self, forKey: .operation)
        field = try container.decodeIfPresent(String.self, forKey: .field)
        value = try container.decodeIfPresent(RuleJSONValue.self, forKey: .value) ?? .null
        valueIsAbsent = !container.contains(.value)
        type = try container.decodeIfPresent(String.self, forKey: .type)
        options = try container.decodeIfPresent([String: RuleJSONValue].self, forKey: .options)
    }

    /// Actual stores `"field": null` for split allocations and schedule links.
    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(operation, forKey: .operation)
        if let field {
            try container.encode(field, forKey: .field)
        } else if operation == "set-split-amount" || operation == "link-schedule" {
            try container.encodeNil(forKey: .field)
        }
        if !valueIsAbsent { try container.encode(value, forKey: .value) }
        try container.encodeIfPresent(type, forKey: .type)
        try container.encodeIfPresent(options, forKey: .options)
    }
}

struct RuleDraft: Hashable, Sendable {
    var stage: RuleStage
    var conditionsJoin: RuleConditionJoin
    var conditions: [RuleCondition]
    var actions: [RuleAction]

    var canRoundTripAndEvaluate: Bool {
        !conditions.isEmpty
            && !actions.isEmpty
            && conditions.allSatisfy(\.canRoundTripAndEvaluate)
            && actions.allSatisfy(\.canRoundTripAndEvaluate)
            && hasContiguousSplits
    }

    /// A rule that cannot be edited or saved but still runs.
    var canRunViewOnly: Bool {
        !conditions.isEmpty
            && conditions.allSatisfy(\.hasSupportedShape)
            && !actions.isEmpty
            && actions.allSatisfy(\.canExecuteAtRuntime)
    }

    /// Split execution fails on a gap, so split numbers must run 1, 2, 3.
    var hasContiguousSplits: Bool {
        let indices = Set(actions.compactMap(\.splitIndex).filter { $0 > 0 })
        return indices.allSatisfy { $0 <= indices.count }
    }

    static var blank: RuleDraft {
        RuleDraft(
            stage: .normal,
            conditionsJoin: .and,
            conditions: [RuleCondition(field: "notes", operation: "is", value: .string(""), type: "string")],
            actions: [RuleAction(operation: "set", field: "category", value: .null, type: "id")]
        )
    }

    static func categoryRule(payeeID: String) -> RuleDraft {
        RuleDraft(
            stage: .normal,
            conditionsJoin: .and,
            conditions: [RuleCondition(field: "description", operation: "is", value: .string(payeeID), type: "id")],
            actions: [RuleAction(operation: "set", field: "category", value: .null, type: "id")]
        )
    }
}

extension RuleCondition {
    enum ValueKind: String, Sendable {
        case id
        case string
        case number
        case date
        case boolean
    }

    static let editableFields: [(name: String, value: String)] = [
        ("Imported Payee", "imported_payee"),
        ("Account", "account"),
        ("Category", "category"),
        ("Category Group", "category_group"),
        ("Date", "date"),
        ("Payee", "payee"),
        ("Notes", "notes"),
        ("Amount", "amount"),
        ("Amount (Inflow)", "amount-inflow"),
        ("Amount (Outflow)", "amount-outflow"),
        ("Cleared", "cleared")
    ]

    /// Actual's editor does not offer these. A stored rule may still carry one: it is named in
    /// summaries and shows a blank field in the editor until another field is chosen.
    static let legacyFields: [(name: String, value: String)] = [
        ("Payee Name", "payee_name"),
        ("Reconciled", "reconciled"),
        ("Transfer", "transfer"),
        ("Parent Transaction", "parent")
    ]

    /// The field picker's selection, nil when the stored field is not offered.
    var selectedFieldChoice: String? {
        Self.editableFields.contains { $0.value == editorField } ? editorField : nil
    }

    /// The operator picker's entries. A recurring date has only the two Actual offers for it.
    var offeredOperations: [String] {
        Self.valueKind(for: field) == .date && value.isRecurrence
            ? ["is", "isapprox"]
            : Self.operations(for: editorField)
    }

    /// The operator picker's selection, nil when the stored operator is not offered.
    var selectedOperationChoice: String? {
        offeredOperations.contains(operation) ? operation : nil
    }

    static func valueKind(for field: String) -> ValueKind? {
        switch serializedField(field) {
        case "account", "acct", "category", "category_group", "description": .id
        case "imported_description", "payee_name", "notes": .string
        case "amount": .number
        case "date": .date
        case "cleared", "reconciled", "transfer", "parent": .boolean
        default: nil
        }
    }

    static func operations(for field: String) -> [String] {
        switch valueKind(for: field) {
        case .id:
            var operations = ["is", "oneOf", "isNot", "notOneOf"]
            if RulePresentation.presentationField(field) == "account" {
                operations.append(contentsOf: ["onBudget", "offBudget"])
            }
            return operations
        case .string:
            var operations = ["is", "contains", "matches", "oneOf", "isNot", "doesNotContain", "notOneOf", "hasTags", "hasAnyTag"]
            if serializedField(field) == "imported_description" {
                operations.removeAll { $0 == "hasTags" || $0 == "hasAnyTag" }
            }
            if serializedField(field) == "notes" {
                operations.removeAll { $0 == "oneOf" || $0 == "notOneOf" }
            }
            return operations
        case .number:
            return isDirectionalAmountField(field)
                ? ["is", "isapprox", "gt", "gte", "lt", "lte"]
                : ["is", "isapprox", "isbetween", "gt", "gte", "lt", "lte"]
        case .date:
            return ["is", "isapprox", "isbetween", "gt", "gte", "lt", "lte"]
        case .boolean:
            return ["is"]
        case nil:
            return []
        }
    }

    static func serializedField(_ field: String) -> String {
        switch field {
        case "amount-inflow", "amount-outflow": "amount"
        case "payee": "description"
        // Actual stores these under its transactions schema names.
        case "account": "acct"
        case "imported_payee": "imported_description"
        default: field
        }
    }

    static func isDirectionalAmountField(_ field: String) -> Bool {
        field == "amount-inflow" || field == "amount-outflow"
    }

    static func options(for field: String) -> [String: RuleJSONValue]? {
        switch field {
        case "amount-inflow": ["inflow": .bool(true)]
        case "amount-outflow": ["outflow": .bool(true)]
        default: nil
        }
    }

    var editorField: String {
        if field == "description" { return "payee" }
        if field == "acct" { return "account" }
        if field == "imported_description" { return "imported_payee" }
        if field == "amount", options?["inflow"] == .bool(true) { return "amount-inflow" }
        if field == "amount", options?["outflow"] == .bool(true) { return "amount-outflow" }
        return field
    }

    /// The form a save writes: Actual's stored field name and the field's own type.
    /// Only a condition that passed `canRoundTripAndEvaluate` is rewritten this way.
    var storedForm: RuleCondition {
        var stored = self
        if ["payee", "account", "imported_payee"].contains(field) {
            stored.field = Self.serializedField(field)
        }
        stored.type = Self.valueKind(for: field)?.rawValue ?? type
        return stored
    }

    var canRoundTripAndEvaluate: Bool {
        hasSupportedShape && !hasUnusualAmount
    }

    /// Everything but the amount checks: a condition the evaluator can run.
    var hasSupportedShape: Bool {
        // `amount-inflow` and `amount-outflow` are editor names that are never stored.
        guard !Self.isDirectionalAmountField(field), let kind = Self.valueKind(for: field),
              hasSupportedOptions else { return false }
        // A known but wrong type is corrected by the next save.
        guard type.map({ ValueKind(rawValue: $0) != nil }) ?? true else { return false }
        // A stored inflow or outflow range stays editable, though the picker does not offer one.
        let isStoredDirectionalRange = operation == "isbetween" && Self.isDirectionalAmountField(editorField)
        guard offeredOperations.contains(operation) || isStoredDirectionalRange else { return false }
        if operation == "oneOf" || operation == "notOneOf" {
            guard case .array(let values) = value else { return false }
            return values.allSatisfy { if case .string = $0 { true } else { false } }
        }
        switch kind {
        case .number:
            guard operation == "isbetween" else { return value.isNumberLike }
            guard case .object(let range) = value else { return false }
            return range["num1"]?.isNumberLike == true && range["num2"]?.isNumberLike == true
        case .date:
            if operation == "isbetween" { return RuleConditionRange.dateBounds(value) != nil }
            if value.isRecurrence { return (try? ScheduleRuleProjection.recurrence(from: value)) != nil }
            guard case .string(let dateValue) = value else { return false }
            return Self.isSupportedDate(dateValue, operation: operation)
        case .id:
            return operation == "onBudget" || operation == "offBudget" || value.isStringLike
        case .string:
            guard case .string(let string) = value else { return false }
            return !string.isEmpty
                || !["contains", "doesNotContain", "matches", "hasTags", "hasAnyTag"].contains(operation)
        case .boolean:
            if case .bool = value { return true } else { return false }
        }
    }

    /// Numeric text, a fraction or an amount past the money bound. The rule stays view-only so a
    /// save cannot rewrite it; evaluation still reads it.
    var hasUnusualAmount: Bool {
        guard Self.valueKind(for: field) == .number else { return false }
        guard operation == "isbetween" else { return !value.isStorableRuleAmount }
        guard let bounds = RuleConditionRange.amountBounds(value) else { return true }
        return !RuleJSONValue.number(bounds.first).isStorableRuleAmount
            || !RuleJSONValue.number(bounds.second).isStorableRuleAmount
    }

    private var hasSupportedOptions: Bool {
        guard let options, !options.isEmpty else { return true }
        let allowedKeys: Set<String>
        switch field {
        case "amount": allowedKeys = ["inflow", "outflow"]
        default: return false
        }
        guard Set(options.keys).isSubset(of: allowedKeys),
              options.values.allSatisfy({ if case .bool = $0 { true } else { false } }) else { return false }
        if options["inflow"] == .bool(true), options["outflow"] == .bool(true) { return false }
        return true
    }

    private static func isSupportedDate(_ value: String, operation: String) -> Bool {
        let components = value.split(separator: "-", omittingEmptySubsequences: false)
        guard [1, 2, 3].contains(components.count),
              let year = Int(components[0]), (1...9999).contains(year) else { return false }
        if components.count >= 2 {
            guard components[0].count == 4, components[1].count == 2,
                  let month = Int(components[1]), (1...12).contains(month) else { return false }
        }
        if components.count == 3 {
            guard components[2].count == 2,
                  let date = ActualDateOnly.date(from: value, timeZone: ActualDateOnly.utc),
                  ActualDateOnly.dayID(from: date, timeZone: ActualDateOnly.utc) == value else { return false }
        }
        if operation != "is" { return components.count == 3 }
        return value.count == 4 || value.count == 7 || value.count == 10
    }
}

extension RuleAction {
    var editorField: String? {
        switch field {
        case "description": "payee"
        case "acct": "account"
        default: field
        }
    }

    /// The fields a set action offers, in Actual's order. A split cannot set
    /// the parent-only amount, cleared, account or date.
    static func setFields(splitIndex: Int) -> [String] {
        splitIndex > 0
            ? ["category", "payee", "notes"]
            : ["category", "payee", "notes", "cleared", "account", "date", "amount"]
    }

    /// Whether the action runs through the split path.
    var targetsSplitTransaction: Bool {
        operation == "set-split-amount"
            || options?["splitIndex"] != nil
            || options?["method"] != nil
    }

    /// Whether the editor can open and save the action. Stricter than
    /// `canExecuteAtRuntime`: it also rejects unfinished or unusual values.
    var canRoundTripAndEvaluate: Bool {
        guard hasEditableOptions else { return false }
        if operation != "set-split-amount", options?["method"] != nil || options?["formula"] != nil {
            return false
        }
        switch operation {
        case "set":
            guard let editorField,
                  Self.setFields(splitIndex: splitIndex ?? 0).contains(editorField),
                  hasRunnableSetValue else { return false }
            switch editorField {
            case "account": return value != .null && value != .string("")
            case "amount": return value.isStorableRuleAmount
            default: return true
            }
        case "prepend-notes", "append-notes":
            return hasRunnableNotesShape
        case "delete-transaction":
            return hasRunnableNotesShape && (splitIndex ?? 0) == 0
        case "set-split-amount":
            return hasEditableAllocation
        case "link-schedule":
            return field == nil && (options?.isEmpty ?? true) && canExecuteAtRuntime
        default:
            return false
        }
    }

    var hasRunnableSetValue: Bool {
        switch editorField {
        case "account", "category", "date", "notes", "payee": value.isStringLike
        case "amount": value.isNumberLike
        case "cleared": if case .bool = value { true } else { false }
        default: false
        }
    }

    /// Notes and delete actions ignore their field, which Actual keeps from the
    /// action they were changed from.
    var hasRunnableNotesShape: Bool {
        splitMethod == nil
            && value.isStringLike
            && (editorField.map { RuleCondition.valueKind(for: $0) != nil } ?? true)
    }

    private var hasEditableAllocation: Bool {
        guard field == nil, let index = splitIndex, index > 0 else { return false }
        if splitMethod != "formula", options?["formula"] != nil { return false }
        let isNumberOrNull: Bool = switch value {
        case .null, .number: true
        default: false
        }
        switch splitMethod {
        case "fixed-amount":
            return value.isStorableRuleAmount
        case "fixed-percent":
            let percent: Double? = switch value {
            case .number(let number): number
            case .string(let text): Double(text)
            default: nil
            }
            return percent.map { (0...100).contains($0) } ?? false
        case "remainder":
            return isNumberOrNull
        case "formula":
            guard case .string(let formula) = options?["formula"], formula.hasPrefix("=") else { return false }
            return isNumberOrNull && !formula.dropFirst().allSatisfy(\.isWhitespace)
        default:
            return false
        }
    }

    private var hasEditableOptions: Bool {
        guard let options else { return true }
        guard Set(options.keys).isSubset(of: ["splitIndex", "method", "formula"]) else { return false }
        guard let index = options["splitIndex"] else { return true }
        guard case .number(let number) = index else { return false }
        return number >= 0 && number < 100 && number == number.rounded()
    }

    var splitIndex: Int? {
        guard let value = options?["splitIndex"] else { return nil }
        switch value {
        case .number(let number):
            guard let index = Int(exactly: number), index >= 0 else { return nil }
            return index
        case .string(let text):
            return Int(text)
        default:
            return nil
        }
    }

    var splitMethod: String? {
        guard case .string(let method) = options?["method"] else { return nil }
        return method
    }
}

extension RuleJSONValue {
    /// A JSON number representing whole stored minor units within the editor's money bound.
    var isStorableRuleAmount: Bool {
        guard case .number(let number) = self, number == number.rounded() else { return false }
        return abs(number) <= Double(Money.maximumUserAmountMinorUnits)
    }

    /// A date condition's schedule-style value, as Actual tells it apart: it names a frequency.
    var isRecurrence: Bool {
        if case .object(let object) = self { return object["frequency"] != nil }
        return false
    }

    var nonEmptyString: String? {
        guard case .string(let value) = self, !value.isEmpty else { return nil }
        return value
    }

    var isStringLike: Bool {
        switch self {
        case .string, .null: true
        default: false
        }
    }

    var isNumberLike: Bool {
        switch self {
        case .number: true
        case .string(let value): Double(value) != nil
        default: false
        }
    }
}

struct ManagedRule: Identifiable, Hashable, Sendable {
    let id: String
    let draft: RuleDraft?
    let rawStage: String?
    let rawConditionsJSON: String
    let rawActionsJSON: String
    let payeeIDs: Set<String>
    let isCompletedScheduleRule: Bool
    let rawConditionsJoin: String?
    /// The decoded rule of a view-only rule that still runs with its payee mappings applied.
    let viewOnlyDraft: RuleDraft?

    init(
        id: String,
        draft: RuleDraft?,
        rawStage: String?,
        rawConditionsJSON: String,
        rawActionsJSON: String,
        payeeIDs: Set<String>,
        isCompletedScheduleRule: Bool,
        rawConditionsJoin: String? = nil,
        viewOnlyDraft: RuleDraft? = nil
    ) {
        self.id = id
        self.draft = draft
        self.rawStage = rawStage
        self.rawConditionsJSON = rawConditionsJSON
        self.rawActionsJSON = rawActionsJSON
        self.payeeIDs = payeeIDs
        self.isCompletedScheduleRule = isCompletedScheduleRule
        self.rawConditionsJoin = rawConditionsJoin
        self.viewOnlyDraft = viewOnlyDraft
    }

    var isEditable: Bool { draft != nil }
}
