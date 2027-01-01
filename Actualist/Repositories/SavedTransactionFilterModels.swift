import Foundation

enum SavedTransactionFilterCompatibility: Hashable, Sendable {
    case supported
    /// Every condition is one Actual runs, and Actualist cannot run one of them.
    case unsupported(String)
    /// Every condition is known, and Actual's query fails on one of them (`TransactionQueryCondition.failingText`).
    case failing(String)
    /// The stored data, or one of its conditions, is not a filter Actual can build.
    case unreadable(String)
}

struct SavedTransactionFilter: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let rawName: String?
    let conditionsOperation: String?
    let rawConditionsJSON: String?
    let conditions: [RuleCondition]?
    let queryJoin: TransactionQueryJoin?
    /// The conditions as they are stored, in order. Nil unless Actualist can run all of them.
    let filterConditions: [SavedFilterCondition]?
    let tombstone: Bool
    let compatibility: SavedTransactionFilterCompatibility

    var isSupported: Bool { compatibility == .supported }
    /// Whether these conditions can be saved. Actual also saves ones its query then fails on.
    var isStorable: Bool { if case .failing = compatibility { true } else { isSupported } }
    var queryConditions: [TransactionQueryCondition]? { filterConditions?.map(\.query) }
}

enum SavedTransactionFilterReadResult: Sendable {
    case available([SavedTransactionFilter])
    case unavailable(String)
}

/// One saved filter by its ID, as the last read of the list has it.
enum SavedTransactionFilterLookup: Sendable {
    /// The list was not read, or is unavailable.
    case unknown
    case live(SavedTransactionFilter)
    /// Read, with a delete mark.
    case deleted
    /// Not in a list that was read, which is no proof of a deletion.
    case missing
}

enum SavedTransactionFilterMutationError: LocalizedError, Equatable, Sendable {
    case unavailable
    case invalidName
    case duplicateName(String)
    case missingConditions
    case duplicateConditions(String)
    case missingFilter
    case unsupportedFilter

    var errorDescription: String? {
        switch self {
        case .unavailable: "Saved filters cannot be changed in this budget."
        case .invalidName: "Enter a name for this saved filter."
        case .duplicateName(let name): "There is already a saved filter named \(name)."
        case .missingConditions: "Choose at least one condition for this saved filter."
        case .duplicateConditions(let name): "These conditions are already saved as \(name)."
        case .missingFilter: "This saved filter is no longer available."
        case .unsupportedFilter: "This saved filter contains conditions that cannot be edited here."
        }
    }
}

struct SavedTransactionFilterDraft: Sendable {
    let name: String
    let conditions: [SavedFilterCondition]
    let join: TransactionQueryJoin
}

struct SavedTransactionFilterUpdate: Sendable {
    let filterID: String
    /// `nil` leaves the name out of the save, so a newer name from another device stays.
    let name: String?
    /// `nil` changes only the name and preserves the exact stored condition bytes.
    let conditions: [SavedFilterCondition]?
    let join: TransactionQueryJoin?
}

struct SavedTransactionFilterMutationContext: Hashable, Sendable {
    let budgetID: String
    let generation: Int
}

struct SavedTransactionFilterMutationResult: Sendable {
    let filters: [SavedTransactionFilter]?
    let changed: Bool
    let appliedMessageCount: Int
    let refreshPending: Bool
    let sessionCurrent: Bool
    /// The filter that was written.
    let filterID: String?
}

struct SavedTransactionFilterCommitReceipt: Sendable {
    let changed: Bool
    let appliedMessageCount: Int
    let change: BudgetDataChange
}

extension RuleCondition {
    init?(savedQueryCondition condition: TransactionQueryCondition) {
        switch condition {
        case .date(let date):
            self.init(field: "date", operation: date.operation.rawValue, value: .string(date.day.rawValue), type: "date")
        case .range(let range):
            self.init(savedRange: range)
        case .period(let period):
            self.init(
                field: "date", operation: "is", value: .string(period.rawValue), type: "date",
                options: [period.isMonth ? "month" : "year": .bool(true)]
            )
        case .amount(let amount):
            self.init(
                field: "amount", operation: amount.operation.rawValue, value: .number(amount.value),
                type: "number", options: amount.direction.savedOptions
            )
        case .name(let name):
            self.init(field: name.field.rawValue, operation: name.operation.rawValue, value: .string(name.text), type: "id")
        case .accountOnBudget(let isOnBudget):
            self.init(field: "account", operation: isOnBudget ? "onBudget" : "offBudget", value: .null, type: "id")
        case .account(let id):
            self.init(savedIDCondition: id, field: "account")
        case .payee(let id):
            // A saved filter keeps the public field name. Actual renames fields only in rules, and drops
            // a filter condition on `description`.
            self.init(savedIDCondition: id, field: "payee")
        case .category(let id):
            self.init(savedIDCondition: id, field: "category")
        case .notes(let notes):
            self.init(field: "notes", operation: notes.operation.rawValue, value: .string(notes.text), type: "string")
        case .categoryGroup(let id):
            self.init(savedIDCondition: id, field: "category_group")
        case .flag(let flag, let isSet):
            self.init(field: flag.rawValue, operation: "is", value: .bool(isSet), type: "boolean")
        case .transfer(let isTransfer):
            self.init(field: "transfer", operation: "is", value: .bool(isTransfer), type: "boolean")
        case .transferPayee:
            return nil
        }
    }

    private init(savedRange range: RuleConditionRange) {
        switch range {
        case .date(let bounds):
            self.init(
                field: "date",
                operation: "isbetween",
                value: .object(["num1": .string(bounds.first.rawValue), "num2": .string(bounds.second.rawValue)]),
                type: "date"
            )
        case .amount(let bounds, let direction):
            self.init(
                field: "amount",
                operation: "isbetween",
                value: .object(["num1": .number(bounds.first), "num2": .number(bounds.second)]),
                type: "number",
                options: direction.savedOptions
            )
        }
    }

    private init?(savedIDCondition condition: TransactionQueryIDCondition, field: String) {
        let value: RuleJSONValue
        switch condition.operation {
        case .isEqual, .isNotEqual:
            guard condition.values.count == 1 else { return nil }
            value = condition.values[0].map(RuleJSONValue.string) ?? .null
        case .isOneOf, .isNotOneOf:
            value = .array(condition.values.map { $0.map(RuleJSONValue.string) ?? .null })
        }
        self.init(field: field, operation: condition.operation.rawValue, value: value, type: "id")
    }
}

enum SavedTransactionFilterComparator {
    static func duplicateName(
        candidate: String,
        excludingID: String?,
        among filters: [SavedTransactionFilter]
    ) -> SavedTransactionFilter? {
        filters.first {
            !$0.tombstone && $0.id != excludingID && $0.name == candidate
        }
    }

    static func duplicateConditions(
        candidate: [RuleCondition],
        join: TransactionQueryJoin,
        excludingID: String? = nil,
        among filters: [SavedTransactionFilter]
    ) -> SavedTransactionFilter? {
        filters.first { filter in
            filter.id != excludingID && hasDuplicateConditions(
                candidate: candidate,
                join: join,
                among: [filter]
            )
        }
    }

    static func hasDuplicateConditions(
        candidate: [RuleCondition],
        join: TransactionQueryJoin,
        among filters: [SavedTransactionFilter]
    ) -> Bool {
        guard !candidate.isEmpty else { return false }
        return filters.contains { filter in
            guard !filter.tombstone,
                  let existing = filter.conditions,
                  existing.count == candidate.count,
                  candidate.count == 1 || (filter.conditionsOperation ?? "and") == join.rawValue else {
                return false
            }
            return candidate.allSatisfy { condition in
                existing.contains { conditionsMatch(condition, $0) }
            }
        }
    }

    private static func conditionsMatch(_ lhs: RuleCondition, _ rhs: RuleCondition) -> Bool {
        lhs.field == rhs.field
            && lhs.operation == rhs.operation
            && strictJSONValueEqual(lhs.value, rhs.value)
            && shallowOptionsMatch(lhs.options, rhs.options)
    }

    private static func shallowOptionsMatch(
        _ lhs: [String: RuleJSONValue]?,
        _ rhs: [String: RuleJSONValue]?
    ) -> Bool {
        let left = lhs ?? [:]
        let right = rhs ?? [:]
        guard left.count == right.count else { return false }
        return left.allSatisfy { key, value in
            guard let other = right[key] else { return false }
            return strictJSONValueEqual(value, other)
        }
    }

    private static func strictJSONValueEqual(_ lhs: RuleJSONValue, _ rhs: RuleJSONValue) -> Bool {
        switch (lhs, rhs) {
        case (.null, .null): true
        case let (.bool(left), .bool(right)): left == right
        case let (.number(left), .number(right)): left == right
        case let (.string(left), .string(right)): left == right
        // Actual compares object and array operands by JS reference identity.
        // Distinct persisted JSON decodes cannot establish shared identity.
        case (.array, _), (.object, _): false
        default: false
        }
    }
}

extension SavedTransactionFilter {
    static func project(
        id: String,
        name: String?,
        rawConditionsJSON: String?,
        conditionsOperation: String?,
        tombstone: Bool
    ) -> Self {
        let effectiveOperation = conditionsOperation ?? "and"
        let join = TransactionQueryJoin(rawValue: effectiveOperation)
        let stored: [RuleJSONValue] = rawConditionsJSON.flatMap {
            try? JSONDecoder().decode([RuleJSONValue].self, from: Data($0.utf8))
        } ?? []
        let readings = stored.map(SavedFilterConditionReading.init)
        let conditions = readings.compactMap { reading -> SavedFilterCondition? in
            if case .supported(let condition) = reading { condition } else { nil }
        }

        let compatibility: SavedTransactionFilterCompatibility
        if join == nil {
            compatibility = .unreadable("Unknown condition join")
        } else if stored.isEmpty {
            compatibility = .unreadable("Malformed or empty condition data")
        } else if readings.contains(where: { if case .unreadable = $0 { true } else { false } }) {
            compatibility = .unreadable("Actual cannot build a condition")
        } else if conditions.count != stored.count {
            compatibility = .unsupported("Condition is not supported by transaction filters")
        } else if let text = conditions.lazy.compactMap(\.query.failingText).first {
            compatibility = .failing(text)
        } else {
            compatibility = .supported
        }
        let rules = stored.compactMap(RuleCondition.init(savedFilterJSON:))

        return Self(
            id: id,
            name: name ?? "",
            rawName: name,
            conditionsOperation: conditionsOperation,
            rawConditionsJSON: rawConditionsJSON,
            conditions: !rules.isEmpty && rules.count == stored.count ? rules : nil,
            queryJoin: compatibility == .supported ? join : nil,
            filterConditions: compatibility == .supported ? conditions : nil,
            tombstone: tombstone,
            compatibility: compatibility
        )
    }
}

extension SavedTransactionFilter {
    /// The stored conditions with each payee condition named `payee`, or nil when none needs it.
    /// Earlier versions stored `description`, which Actual does not read in a filter. Everything
    /// else in the conditions is kept.
    static func conditionsWithPublicPayeeField(_ raw: String) -> String? {
        guard var conditions = try? JSONDecoder().decode([[String: RuleJSONValue]].self, from: Data(raw.utf8)),
              conditions.contains(where: { $0["field"] == .string("description") }) else { return nil }
        for index in conditions.indices where conditions[index]["field"] == .string("description") {
            conditions[index]["field"] = .string("payee")
        }
        return (try? JSONEncoder().encode(conditions)).map { String(decoding: $0, as: UTF8.self) }
    }
}

private extension RuleConditionRange.AmountDirection {
    var savedOptions: [String: RuleJSONValue]? {
        self == .signed ? nil : [rawValue: .bool(true)]
    }

    /// Nil for options Actual does not write on an amount.
    init?(savedOptions: [String: RuleJSONValue]?) {
        let options = savedOptions ?? [:]
        for (key, value) in options {
            guard key == "inflow" || key == "outflow", case .bool = value else { return nil }
        }
        // Actual reads `outflow` first when both are set.
        self = options["outflow"] == .bool(true) ? .outflow : options["inflow"] == .bool(true) ? .inflow : .signed
    }
}

extension TransactionQueryCondition {
    /// Nil for a condition Actualist does not run.
    init?(savedRuleCondition condition: RuleCondition) {
        // Saved filters keep the public account name; rules store it as `acct`.
        let serialized = RuleCondition.serializedField(condition.field)
        let field = serialized == "acct" ? "account" : serialized
        if condition.operation == "isbetween" {
            guard let range = RuleConditionRange(savedField: field, condition: condition) else { return nil }
            self = .range(range)
            return
        }
        // `amount-inflow` and `amount-outflow` are editor names Actual never stores.
        if field == "amount", condition.field == "amount" {
            guard let operation = TransactionQueryAmountOperation(rawValue: condition.operation),
                  case .number(let value) = condition.value, value.isFinite,
                  let direction = RuleConditionRange.AmountDirection(savedOptions: condition.options) else { return nil }
            self = .amount(TransactionQueryAmountCondition(operation: operation, value: value, direction: direction))
            return
        }
        if field == "date", condition.operation == "is", case .string(let value) = condition.value,
           let period = TransactionQueryPeriod(rawValue: value) {
            // Actual reads the length of the value; its `month` and `year` options only label the field.
            guard (condition.options ?? [:]).allSatisfy({ key, value in
                guard case .bool = value else { return false }
                return key == "month" || key == "year"
            }) else { return nil }
            self = .period(period)
            return
        }
        if field == "date" {
            guard let operation = TransactionQueryDateOperation(rawValue: condition.operation),
                  case .string(let value) = condition.value,
                  let day = TransactionQueryDay(rawValue: value),
                  condition.options == nil || condition.options?.isEmpty == true else { return nil }
            self = .date(TransactionQueryDateCondition(operation: operation, day: day))
            return
        }

        guard condition.options == nil || condition.options?.isEmpty == true else { return nil }
        if let flag = TransactionQueryFlag(rawValue: field) {
            guard condition.operation == "is", case .bool(let isSet) = condition.value else { return nil }
            self = .flag(flag, isSet)
            return
        }
        if field == "transfer" {
            guard condition.operation == "is", case .bool(let isTransfer) = condition.value else { return nil }
            self = .transfer(isTransfer)
            return
        }
        if field == "notes" {
            guard let operation = TransactionQueryNotesOperation(rawValue: condition.operation),
                  case .string(let text) = condition.value else { return nil }
            self = .notes(TransactionQueryNotesCondition(operation: operation, text: text))
            return
        }
        guard ["account", "description", "category", "category_group"].contains(field) else { return nil }
        // Actual leaves whatever value the field held before one of these was chosen.
        if field == "account", condition.operation == "onBudget" || condition.operation == "offBudget" {
            self = .accountOnBudget(condition.operation == "onBudget")
            return
        }
        if let operation = TransactionQueryNameOperation(rawValue: condition.operation) {
            guard case .string(let text) = condition.value,
                  let nameField = TransactionQueryNameField(rawValue: RulePresentation.presentationField(field)) else { return nil }
            self = .name(TransactionQueryNameCondition(field: nameField, operation: operation, text: text))
            return
        }
        guard let operation = TransactionQueryIDOperation(rawValue: condition.operation) else { return nil }

        let values: [String?]
        switch (operation, condition.value) {
        case (.isEqual, .string(let value)), (.isNotEqual, .string(let value)):
            values = [value]
        case (.isEqual, .null), (.isNotEqual, .null):
            values = [nil]
        case (.isOneOf, .array(let entries)), (.isNotOneOf, .array(let entries)):
            var decoded: [String?] = []
            for entry in entries {
                switch entry {
                case .string(let value): decoded.append(value)
                case .null: decoded.append(nil)
                default: return nil
                }
            }
            values = decoded
        default:
            return nil
        }

        let value: TransactionQueryIDCondition
        switch operation {
        case .isEqual:
            guard values.count == 1 else { return nil }
            value = .equals(values[0])
        case .isNotEqual:
            guard values.count == 1 else { return nil }
            value = .doesNotEqual(values[0])
        case .isOneOf:
            value = .oneOf(values)
        case .isNotOneOf:
            value = .notOneOf(values)
        }
        switch field {
        case "account": self = .account(value)
        case "description": self = .payee(value)
        case "category": self = .category(value)
        case "category_group": self = .categoryGroup(value)
        default: return nil
        }
    }
}

private extension RuleConditionRange {
    init?(savedField field: String, condition: RuleCondition) {
        let options = condition.options ?? [:]
        switch field {
        case "date":
            guard options.isEmpty, let bounds = Self.dateBounds(condition.value) else { return nil }
            self = .date(bounds)
        // `amount-inflow` and `amount-outflow` are editor names Actual never stores.
        case "amount" where condition.field == "amount":
            guard let direction = AmountDirection(savedOptions: options),
                  let bounds = Self.amountBounds(condition.value) else { return nil }
            self = .amount(bounds, direction)
        default:
            return nil
        }
    }
}
