import Foundation

enum TransactionFilterField: String, CaseIterable, Hashable {
    case date
    case amount
    case account
    case payee
    case category
    case categoryGroup = "category_group"
    case notes
    case cleared
    case reconciled
    case transfer

    var title: String { self == .categoryGroup ? "Category group" : rawValue.capitalized }
    /// The title inside a sentence.
    var name: String { title.lowercased() }

    var symbol: String {
        switch self {
        case .date: "calendar"
        case .amount: "plusminus"
        case .account: "building.2"
        case .payee: "person.crop.circle"
        case .category: "square.grid.2x2"
        case .categoryGroup: "folder"
        case .notes: "note.text"
        case .cleared: "checkmark.circle"
        case .reconciled: "lock"
        case .transfer: "arrow.left.arrow.right"
        }
    }
}

enum TransactionFilterDraftError: LocalizedError, Equatable {
    case chooseOne(TransactionFilterField)
    case nullRequiresScalar(TransactionFilterField)
    case invalidDate
    case missingAmount
    case invalidAmount
    case amountTooLarge

    var errorDescription: String? {
        switch self {
        case .chooseOne(let field): "Choose one \(field.name) for this condition."
        case .nullRequiresScalar(.payee): "Use “Is” or “Is not” to filter transactions with no payee."
        case .nullRequiresScalar(.category): "Use “Is” or “Is not” to filter uncategorized transactions."
        case .nullRequiresScalar(.categoryGroup): "Use “Is” or “Is not” to filter transactions with no category group."
        case .nullRequiresScalar: "You cannot filter for transactions with no account."
        case .invalidDate: "Choose a valid date."
        case .missingAmount: "Enter an amount."
        case .invalidAmount: "Enter a valid amount."
        case .amountTooLarge: "Enter a smaller amount."
        }
    }
}

/// One condition being edited. Only the value that belongs to `field` is used.
struct TransactionFilterConditionDraft: Identifiable, Hashable {
    let id = UUID()
    let field: TransactionFilterField
    var date = TransactionFilterDateDraft()
    var amount = TransactionFilterAmountDraft()
    var identifier = TransactionFilterIdentifierDraft()
    var notes = TransactionFilterNotesDraft()
    /// Yes, no, or nil for any.
    var flag: Bool?
    /// The filter's condition this row edits. Nil for one added here.
    private(set) var source: SavedFilterCondition?

    init(field: TransactionFilterField) {
        self.field = field
    }

    /// Nil for a condition these controls cannot show without changing it.
    init?(_ condition: SavedFilterCondition, currency: BudgetCurrency) {
        self.init(condition.query, currency: currency)
        source = condition
    }

    private init?(_ condition: TransactionQueryCondition, currency: BudgetCurrency) {
        switch condition {
        case .date, .period, .range(.date):
            guard let date = TransactionFilterDateDraft(condition) else { return nil }
            self.init(field: .date)
            self.date = date
        case .amount, .range(.amount):
            guard let amount = TransactionFilterAmountDraft(condition, currency: currency) else { return nil }
            self.init(field: .amount)
            self.amount = amount
        case .account(let ids):
            guard !ids.values.contains(nil), let identifier = TransactionFilterIdentifierDraft(ids) else { return nil }
            self.init(field: .account)
            self.identifier = identifier
        case .payee(let ids):
            guard let identifier = TransactionFilterIdentifierDraft(ids) else { return nil }
            self.init(field: .payee)
            self.identifier = identifier
        case .category(let ids):
            guard let identifier = TransactionFilterIdentifierDraft(ids) else { return nil }
            self.init(field: .category)
            self.identifier = identifier
        case .categoryGroup(let ids):
            guard let identifier = TransactionFilterIdentifierDraft(ids) else { return nil }
            self.init(field: .categoryGroup)
            self.identifier = identifier
        case .name(let name):
            guard let field = TransactionFilterField(rawValue: name.field.rawValue),
                  let identifier = TransactionFilterIdentifierDraft(name) else { return nil }
            self.init(field: field)
            self.identifier = identifier
        case .notes(let notes):
            self.init(field: .notes)
            self.notes = TransactionFilterNotesDraft(operation: notes.operation, text: notes.text)
        case .accountOnBudget(let isOnBudget):
            self.init(field: .account)
            identifier.operation = isOnBudget ? .isOnBudget : .isOffBudget
        case .flag(let flag, let isSet):
            guard let field = TransactionFilterField(rawValue: flag.rawValue) else { return nil }
            self.init(field: field)
            self.flag = isSet
        case .transfer(let isTransfer):
            self.init(field: .transfer)
            flag = isTransfer
        case .transferPayee:
            return nil
        }
    }

    /// The condition to apply, or nil while this one is left at "any". Left as it was, or put back, it
    /// is the condition it came from, whatever that one stores.
    func edited(currency: BudgetCurrency) throws -> SavedFilterCondition? {
        guard let query = try condition(currency: currency) else { return nil }
        return source.map { $0.replacing(with: query) } ?? SavedFilterCondition(query, id: id)
    }

    private func condition(currency: BudgetCurrency) throws -> TransactionQueryCondition? {
        switch field {
        case .date: try date.condition()
        case .amount: try amount.condition(currency: currency)
        case .account, .payee, .category, .categoryGroup: try identifier.condition(field: field)
        case .notes: notes.condition.map { .notes($0) }
        case .cleared: flag.map { .flag(.cleared, $0) }
        case .reconciled: flag.map { .flag(.reconciled, $0) }
        case .transfer: flag.map { .transfer($0) }
        }
    }
}

private extension ActualTextOperand {
    /// Nil for ordinary text.
    func explanation(asPattern isPattern: Bool) -> String? {
        switch self {
        case .text: nil
        case .field(let field):
            isPattern ? "Uses each transaction’s \(field.title) as the pattern." : "Compares with each transaction’s \(field.title)."
        case .failing(let text):
            "“\(text)” does not name text a transaction can be compared with, so the list cannot be shown."
        }
    }
}

struct TransactionFilterNotesDraft: Hashable {
    var operation: TransactionQueryNotesOperation = .contains
    var text = ""

    /// Nil while there is nothing to compare with. Empty text is a value only for "is" and "is not".
    var condition: TransactionQueryNotesCondition? {
        guard !text.isEmpty || operation == .isEqual || operation == .isNotEqual else { return nil }
        return TransactionQueryNotesCondition(operation: operation, text: text)
    }

    /// What the text means, where that is not plain from the text itself.
    var explanation: String? {
        switch (operation, condition?.operand) {
        case (.isEqual, .text("")?): "Shows transactions without notes."
        case (.isNotEqual, .text("")?): "Leaves out transactions whose notes are empty."
        case (_, .field?), (_, .failing?): condition?.operand?.explanation(asPattern: operation == .matches)
        case (.hasAllTags, _), (.hasAnyTag, _): "Separate tags with spaces. Upper and lower case count."
        default: nil
        }
    }
}

struct TransactionFilterDateDraft: Hashable {
    enum Operation: CaseIterable, Hashable {
        case isOn, isApproximately, isBetween, isAfter, isOnOrAfter, isBefore, isOnOrBefore, isInMonth, isInYear

        var title: String {
            switch self {
            case .isOn: "Is"
            case .isApproximately: "Is approximately"
            case .isBetween: "Is between"
            case .isAfter: "Is after"
            case .isOnOrAfter: "Is on or after"
            case .isBefore: "Is before"
            case .isOnOrBefore: "Is on or before"
            case .isInMonth: "Is in month"
            case .isInYear: "Is in year"
            }
        }

        fileprivate var queryOperation: TransactionQueryDateOperation? {
            switch self {
            case .isOn: .isOn
            case .isApproximately: .isApproximately
            case .isAfter: .isAfter
            case .isOnOrAfter: .isOnOrAfter
            case .isBefore: .isBefore
            case .isOnOrBefore: .isOnOrBefore
            case .isBetween, .isInMonth, .isInYear: nil
            }
        }
    }

    var isIncluded = false
    var operation: Operation = .isOn
    var date = Date()
    /// The second day of "Is between".
    var endDate = Date()

    init() {}

    fileprivate init?(_ condition: TransactionQueryCondition) {
        isIncluded = true
        switch condition {
        case .date(let value):
            guard let operation = Operation.allCases.first(where: { $0.queryOperation == value.operation }),
                  let date = Self.date(from: value.day) else { return nil }
            self.operation = operation
            self.date = date
        case .range(.date(let bounds)):
            guard let first = Self.date(from: bounds.first), let second = Self.date(from: bounds.second) else { return nil }
            operation = .isBetween
            date = first
            endDate = second
        case .period(let period):
            guard let day = TransactionQueryDay(rawValue: period.rawValue + (period.isMonth ? "-01" : "-01-01")),
                  let date = Self.date(from: day) else { return nil }
            operation = period.isMonth ? .isInMonth : .isInYear
            self.date = date
        default:
            return nil
        }
    }

    var year: Int {
        get { Self.calendar.component(.year, from: date) }
        set { setMonth(year: newValue, month: month) }
    }

    var month: Int {
        get { Self.calendar.component(.month, from: date) }
        set { setMonth(year: year, month: newValue) }
    }

    /// The years the year picker offers: the usual span of a budget, and the chosen year.
    func years(now: Date = Date()) -> [Int] {
        let current = Self.calendar.component(.year, from: now)
        return Array(min(current - 30, year)...max(current + 5, year)).reversed()
    }

    fileprivate func condition() throws -> TransactionQueryCondition? {
        guard isIncluded else { return nil }
        guard let day = Self.day(for: date) else { throw TransactionFilterDraftError.invalidDate }
        if let queryOperation = operation.queryOperation {
            return .date(TransactionQueryDateCondition(operation: queryOperation, day: day))
        }
        if operation == .isBetween {
            guard let end = Self.day(for: endDate) else { throw TransactionFilterDraftError.invalidDate }
            return .range(.date(.init(first: day, second: end)))
        }
        guard let period = TransactionQueryPeriod(
            rawValue: String(day.rawValue.prefix(operation == .isInMonth ? 7 : 4))
        ) else { throw TransactionFilterDraftError.invalidDate }
        return .period(period)
    }

    private mutating func setMonth(year: Int, month: Int) {
        guard let day = TransactionQueryDay(rawValue: PackedDate.iso(year: year, month: month, day: 1)),
              let date = Self.date(from: day) else { return }
        self.date = date
    }

    private static var calendar: Calendar { ActualDateOnly.calendar(timeZone: .current) }

    static func day(for date: Date, timeZone: TimeZone = .current) -> TransactionQueryDay? {
        TransactionQueryDay(rawValue: ActualDateOnly.dayID(from: date, timeZone: timeZone))
    }

    /// Noon in the device zone, as Actual's `parseDate` builds a day
    /// (shared/months.ts). Midnight does not exist on a DST change day in
    /// some zones.
    static func date(from day: TransactionQueryDay, timeZone: TimeZone = .current) -> Date? {
        ActualDateOnly.lenientDate(
            fromDayID: day.rawValue,
            calendar: ActualDateOnly.calendar(timeZone: timeZone),
            hour: 12,
            ignoringNonNumericParts: true
        )
    }
}

struct TransactionFilterAmountDraft: Hashable {
    enum Operation: CaseIterable, Hashable {
        case isEqual, isApproximately, isBetween, isGreater, isGreaterOrEqual, isLess, isLessOrEqual

        var title: String { RulePresentation.operationName(queryOperation?.rawValue ?? "isbetween") }

        fileprivate var queryOperation: TransactionQueryAmountOperation? {
            switch self {
            case .isEqual: .isEqual
            case .isApproximately: .isApproximately
            case .isGreater: .isGreater
            case .isGreaterOrEqual: .isGreaterOrEqual
            case .isLess: .isLess
            case .isLessOrEqual: .isLessOrEqual
            case .isBetween: nil
            }
        }
    }

    var isIncluded = false
    var direction: RuleConditionRange.AmountDirection = .signed
    var operation: Operation = .isEqual
    var text = ""
    /// The second amount of "Is between".
    var endText = ""

    init() {}

    /// Nil for an amount the text field cannot hold exactly.
    fileprivate init?(_ condition: TransactionQueryCondition, currency: BudgetCurrency) {
        isIncluded = true
        switch condition {
        case .amount(let value):
            guard let operation = Operation.allCases.first(where: { $0.queryOperation == value.operation }) else { return nil }
            self.operation = operation
            direction = value.direction
            guard let text = editText(value.value, currency: currency) else { return nil }
            self.text = text
        case .range(.amount(let bounds, let direction)):
            operation = .isBetween
            self.direction = direction
            guard let first = editText(bounds.first, currency: currency),
                  let second = editText(bounds.second, currency: currency) else { return nil }
            text = first
            endText = second
        default:
            return nil
        }
    }

    /// Actual offers "is between" only for a plain amount. A stored inflow or outflow range keeps it.
    var offeredOperations: [Operation] {
        Operation.allCases.filter { $0 != .isBetween || direction == .signed || operation == .isBetween }
    }

    mutating func choose(_ direction: RuleConditionRange.AmountDirection) {
        self.direction = direction
        if direction != .signed, operation == .isBetween { operation = .isEqual }
    }

    fileprivate func condition(currency: BudgetCurrency) throws -> TransactionQueryCondition? {
        guard isIncluded else { return nil }
        let value = try minorUnits(text, currency: currency)
        guard let queryOperation = operation.queryOperation else {
            return .range(.amount(.init(first: value, second: try minorUnits(endText, currency: currency)), direction))
        }
        return .amount(TransactionQueryAmountCondition(operation: queryOperation, value: value, direction: direction))
    }

    private func minorUnits(_ text: String, currency: BudgetCurrency) throws -> Double {
        switch BudgetMoneyInputFormat.minorUnits(text, currency: currency) {
        // Actual compares inflows and outflows as positive amounts, whatever sign was typed.
        case .success(let amount): Double(direction == .signed ? amount : abs(amount))
        case .failure(.empty): throw TransactionFilterDraftError.missingAmount
        case .failure(.invalid): throw TransactionFilterDraftError.invalidAmount
        case .failure(.outOfRange): throw TransactionFilterDraftError.amountTooLarge
        }
    }

    private func editText(_ value: Double, currency: BudgetCurrency) -> String? {
        guard let amount = Int(exactly: value) else { return nil }
        let text = BudgetMoneyInputFormat.editText(minorUnits: amount, currency: currency)
        return (try? minorUnits(text, currency: currency)) == value ? text : nil
    }
}

/// An account, payee, category or category group condition: chosen entries, a text compared with the name, or
/// whether the account is on budget. Each keeps its value while another operator is tried.
struct TransactionFilterIdentifierDraft: Hashable {
    enum Operation: String, CaseIterable, Hashable {
        case isEqual = "is"
        case isNotEqual = "isNot"
        case isOneOf = "oneOf"
        case isNotOneOf = "notOneOf"
        case contains
        case doesNotContain
        case matches
        case isOnBudget = "onBudget"
        case isOffBudget = "offBudget"

        var title: String { RulePresentation.operationName(rawValue) }

        var nameOperation: TransactionQueryNameOperation? { TransactionQueryNameOperation(rawValue: rawValue) }
        var isAccountBudget: Bool { self == .isOnBudget || self == .isOffBudget }
        fileprivate var isScalar: Bool { self == .isEqual || self == .isNotEqual }

        static func offered(for field: TransactionFilterField) -> [Self] {
            allCases.filter { !$0.isAccountBudget || field == .account }
        }
    }

    var operation: Operation = .isOneOf
    var selectedIDs: Set<String> = []
    /// "No payee", "No category" or "No category group".
    private(set) var includesNull = false
    var text = ""
    /// The filter stores empty text for a name, which Actual compares like any other. Without one, an
    /// empty field adds no condition.
    private var storesEmptyText = false

    init() {}

    fileprivate init?(_ condition: TransactionQueryIDCondition) {
        // An empty ID stands for no row, and no choice here says that.
        guard let operation = Operation(rawValue: condition.operation.rawValue), !condition.values.isEmpty,
              !condition.values.contains(where: { $0?.allSatisfy(\.isWhitespace) ?? false }) else { return nil }
        self.operation = operation
        includesNull = condition.values.contains(nil)
        guard !includesNull || (operation.isScalar && condition.values.count == 1) else { return nil }
        selectedIDs = Set(condition.values.compactMap { $0 })
    }

    fileprivate init?(_ condition: TransactionQueryNameCondition) {
        guard let operation = Operation(rawValue: condition.operation.rawValue) else { return nil }
        self.operation = operation
        text = condition.text
        storesEmptyText = condition.text.isEmpty
    }

    /// What the text compared with a name means, where that is not plain from the text itself.
    var explanation: String? {
        guard operation.nameOperation != nil else { return nil }
        if text.isEmpty { return storesEmptyText ? "Keeps the empty text this filter was saved with." : nil }
        return operation == .matches ? ActualTextOperand(text).explanation(asPattern: true) : nil
    }

    mutating func toggle(_ id: String) {
        if !selectedIDs.insert(id).inserted { selectedIDs.remove(id) }
    }

    mutating func setIncludesNull(_ isIncluded: Bool) {
        includesNull = isIncluded
        if isIncluded, !operation.isScalar { operation = .isEqual }
    }

    fileprivate func condition(field: TransactionFilterField) throws -> TransactionQueryCondition? {
        if operation.isAccountBudget { return .accountOnBudget(operation == .isOnBudget) }
        if let nameOperation = operation.nameOperation {
            guard !text.isEmpty || storesEmptyText, let nameField = TransactionQueryNameField(rawValue: field.rawValue) else { return nil }
            return .name(TransactionQueryNameCondition(field: nameField, operation: nameOperation, text: text))
        }
        let values = selectedIDs.sorted().map(Optional.some) + (includesNull ? [nil] : [])
        guard !values.isEmpty else { return nil }
        guard !operation.isScalar || values.count == 1 else { throw TransactionFilterDraftError.chooseOne(field) }
        guard !includesNull || operation.isScalar else { throw TransactionFilterDraftError.nullRequiresScalar(field) }
        let ids: TransactionQueryIDCondition = switch operation {
        case .isEqual: .equals(values[0])
        case .isNotEqual: .doesNotEqual(values[0])
        case .isNotOneOf: .notOneOf(values)
        default: .oneOf(values)
        }
        switch field {
        case .account: return .account(ids)
        case .payee: return .payee(ids)
        case .category: return .category(ids)
        case .categoryGroup: return .categoryGroup(ids)
        case .date, .amount, .notes, .cleared, .reconciled, .transfer: return nil
        }
    }
}
