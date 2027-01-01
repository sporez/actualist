import Foundation

enum TransactionQueryJoin: String, CaseIterable, Hashable, Sendable {
    case and
    case or
}

enum TransactionQueryDateOperation: String, CaseIterable, Hashable, Sendable {
    case isOn = "is"
    case isApproximately = "isapprox"
    case isAfter = "gt"
    case isOnOrAfter = "gte"
    case isBefore = "lt"
    case isOnOrBefore = "lte"
}

struct TransactionQueryDay: RawRepresentable, Hashable, Comparable, Sendable {
    let rawValue: String

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

    init?(rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3,
              parts[0].count == 4,
              parts[1].count == 2,
              parts[2].count == 2,
              parts.allSatisfy({ $0.allSatisfy(\.isNumber) }),
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]),
              year > 0,
              (1...12).contains(month),
              (1...Self.daysInMonth(year: year, month: month)).contains(day) else {
            return nil
        }
        self.rawValue = trimmed
    }

    private static func daysInMonth(year: Int, month: Int) -> Int {
        switch month {
        case 2:
            let isLeap = year.isMultiple(of: 400) || (year.isMultiple(of: 4) && !year.isMultiple(of: 100))
            return isLeap ? 29 : 28
        case 4, 6, 9, 11:
            return 30
        default:
            return 31
        }
    }
}

struct TransactionQueryDateCondition: Hashable, Sendable {
    let operation: TransactionQueryDateOperation
    let day: TransactionQueryDay
}

/// A whole month (`yyyy-MM`) or year (`yyyy`), the value Actual stores for its
/// "Month" and "Year" date filters.
struct TransactionQueryPeriod: RawRepresentable, Hashable, Sendable {
    let rawValue: String

    var isMonth: Bool { rawValue.count == 7 }

    init?(rawValue: String) {
        let parts = rawValue.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 1 || parts.count == 2,
              rawValue.allSatisfy({ $0 == "-" || ($0.isASCII && $0.isNumber) }),
              parts[0].count == 4, let year = Int(parts[0]), year > 0 else { return nil }
        if parts.count == 2 {
            guard parts[1].count == 2, let month = Int(parts[1]), (1...12).contains(month) else { return nil }
        }
        self.rawValue = rawValue
    }
}

enum TransactionQueryAmountOperation: String, CaseIterable, Hashable, Sendable {
    case isEqual = "is"
    case isApproximately = "isapprox"
    case isGreater = "gt"
    case isGreaterOrEqual = "gte"
    case isLess = "lt"
    case isLessOrEqual = "lte"
}

/// A comparison with one amount. An outflow compares positive magnitudes of
/// amounts below zero, an inflow amounts above zero; unlike a range, neither
/// includes zero.
struct TransactionQueryAmountCondition: Hashable, Sendable {
    let operation: TransactionQueryAmountOperation
    /// Stored minor units.
    let value: Double
    let direction: RuleConditionRange.AmountDirection
}

enum TransactionQueryNameField: String, Hashable, Sendable {
    case account
    case payee
    case category
    case categoryGroup = "category_group"
}

enum TransactionQueryNameOperation: String, CaseIterable, Hashable, Sendable {
    case contains
    case doesNotContain
    case matches
}

/// A text comparison with the name of the row's account, payee, category or category group.
struct TransactionQueryNameCondition: Hashable, Sendable {
    let field: TransactionQueryNameField
    let operation: TransactionQueryNameOperation
    let text: String
}

enum TransactionQueryIDOperation: String, CaseIterable, Hashable, Sendable {
    case isEqual = "is"
    case isNotEqual = "isNot"
    case isOneOf = "oneOf"
    case isNotOneOf = "notOneOf"
}

struct TransactionQueryIDCondition: Hashable, Sendable {
    let operation: TransactionQueryIDOperation
    let values: [String?]

    static func equals(_ value: String?) -> Self {
        Self(operation: .isEqual, values: normalizedScalar(value))
    }

    static func doesNotEqual(_ value: String?) -> Self {
        Self(operation: .isNotEqual, values: normalizedScalar(value))
    }

    static func oneOf(_ values: [String?]) -> Self {
        Self(operation: .isOneOf, values: normalized(values))
    }

    static func notOneOf(_ values: [String?]) -> Self {
        Self(operation: .isNotOneOf, values: normalized(values))
    }

    private init(operation: TransactionQueryIDOperation, values: [String?]) {
        self.operation = operation
        self.values = values
    }

    private static func normalizedScalar(_ value: String?) -> [String?] {
        guard let value else { return [nil] }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? [] : [trimmed]
    }

    private static func normalized(_ values: [String?]) -> [String?] {
        var seen = Set<String?>()
        var normalized: [String?] = []
        for value in values {
            let candidate: String?
            if let value {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { continue }
                candidate = trimmed
            } else {
                candidate = nil
            }
            if seen.insert(candidate).inserted {
                normalized.append(candidate)
            }
        }
        return normalized.sorted { lhs, rhs in
            switch (lhs, rhs) {
            case (nil, nil): false
            case (nil, _): true
            case (_, nil): false
            case let (.some(lhs), .some(rhs)): lhs < rhs
            }
        }
    }
}

enum TransactionQueryNotesOperation: String, CaseIterable, Hashable, Sendable {
    case isEqual = "is"
    case isNotEqual = "isNot"
    case contains
    case doesNotContain
    case matches
    case hasAllTags = "hasTags"
    case hasAnyTag
}

/// A comparison with the row's own notes.
struct TransactionQueryNotesCondition: Hashable, Sendable {
    let operation: TransactionQueryNotesOperation
    /// As stored. Actual ignores its case, except in tags.
    let text: String

    /// What `is`, `isNot` and `matches` compare with. The others never read their text as anything else,
    /// so it is nil for them. Actual lowercases the text first, a pattern and a field's name included.
    var operand: ActualTextOperand? {
        switch operation {
        case .isEqual, .isNotEqual, .matches: ActualTextOperand(text.actualLowercased)
        case .contains, .doesNotContain, .hasAllTags, .hasAnyTag: nil
        }
    }
}

/// A yes-or-no column of the transaction. A stored null is neither.
enum TransactionQueryFlag: String, CaseIterable, Hashable, Sendable {
    case cleared
    case reconciled
}

enum TransactionQueryCondition: Hashable, Sendable {
    case date(TransactionQueryDateCondition)
    /// An `isbetween` date or amount condition.
    case range(RuleConditionRange)
    case period(TransactionQueryPeriod)
    case amount(TransactionQueryAmountCondition)
    case account(TransactionQueryIDCondition)
    case payee(TransactionQueryIDCondition)
    case category(TransactionQueryIDCondition)
    /// The live group of the row's live category. Unlike `category`, "is nothing" keeps split parents and transfers.
    case categoryGroup(TransactionQueryIDCondition)
    case name(TransactionQueryNameCondition)
    case notes(TransactionQueryNotesCondition)
    /// The row's account is on (`true`) or off budget.
    case accountOnBudget(Bool)
    case flag(TransactionQueryFlag, Bool)
    /// Actual's `transfer` condition: the row carries a transfer link (`transfer_id`).
    case transfer(Bool)
    /// The row's live payee is a transfer payee (`payee.transfer_acct`), which is how
    /// Actual's cash-flow report separates transfers.
    case transferPayee(Bool)

    /// The text Actual's query fails on. A list with such a condition shows an error, never no rows.
    var failingText: String? {
        guard case .notes(let condition) = self, case .failing? = condition.operand else { return nil }
        return condition.text
    }

    fileprivate var canonicalKey: String {
        switch self {
        case .date(let condition):
            return "date|\(condition.operation.rawValue)|\(condition.day.rawValue)"
        case .range(.date(let bounds)):
            return "date|isbetween|\(bounds.first.rawValue)|\(bounds.second.rawValue)"
        case .range(.amount(let bounds, let direction)):
            return "amount|isbetween|\(direction.rawValue)|\(bounds.first)|\(bounds.second)"
        case .period(let period):
            return "date|is|\(period.rawValue)"
        case .amount(let condition):
            return "amount|\(condition.operation.rawValue)|\(condition.direction.rawValue)|\(condition.value)"
        case .name(let condition):
            return "\(condition.field.rawValue)|\(condition.operation.rawValue)|\(condition.text)"
        case .notes(let condition):
            return "notes|\(condition.operation.rawValue)|\(condition.text)"
        case .accountOnBudget(let isOnBudget):
            return "account|onBudget|\(isOnBudget)"
        case .flag(let flag, let isSet):
            return "\(flag.rawValue)|\(isSet)"
        case .account(let condition):
            return idCanonicalKey(field: "account", condition: condition)
        case .payee(let condition):
            return idCanonicalKey(field: "payee", condition: condition)
        case .category(let condition):
            return idCanonicalKey(field: "category", condition: condition)
        case .categoryGroup(let condition):
            return idCanonicalKey(field: "category_group", condition: condition)
        case .transfer(let isTransfer):
            return "transfer|\(isTransfer)"
        case .transferPayee(let isTransfer):
            return "transferPayee|\(isTransfer)"
        }
    }

    private func idCanonicalKey(field: String, condition: TransactionQueryIDCondition) -> String {
        let values = condition.values.map { $0 ?? "<null>" }.joined(separator: "\u{1f}")
        return "\(field)|\(condition.operation.rawValue)|\(values)"
    }
}

struct TransactionQuerySignature: Hashable, Sendable {
    let status: TransactionStatusFilter
    let text: String?
    let conditionsJoin: TransactionQueryJoin
    let conditions: [TransactionQueryCondition]

    var stableSortKey: String {
        [
            status.rawValue,
            text ?? "",
            conditionsJoin.rawValue,
            conditions.map(\.canonicalKey).joined(separator: "\u{1e}"),
        ].joined(separator: "\u{1d}")
    }
}

struct TransactionFeedQuery: Hashable, Sendable {
    let signature: TransactionQuerySignature

    var status: TransactionStatusFilter { signature.status }
    var text: String? { signature.text }
    var conditionsJoin: TransactionQueryJoin { signature.conditionsJoin }
    var conditions: [TransactionQueryCondition] { signature.conditions }
    var hasStructuredConditions: Bool { !conditions.isEmpty }

    init(
        status: TransactionStatusFilter = .all,
        text: String? = nil,
        conditionsJoin: TransactionQueryJoin = .and,
        conditions: [TransactionQueryCondition] = []
    ) {
        let normalizedText = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let canonicalConditions = Array(Set(conditions)).sorted { lhs, rhs in
            lhs.canonicalKey < rhs.canonicalKey
        }
        self.signature = TransactionQuerySignature(
            status: status,
            text: normalizedText?.isEmpty == false ? normalizedText : nil,
            conditionsJoin: conditionsJoin,
            conditions: canonicalConditions
        )
    }

    func replacingStatus(_ status: TransactionStatusFilter) -> Self {
        Self(status: status, text: text, conditionsJoin: conditionsJoin, conditions: conditions)
    }

    func replacingText(_ text: String?) -> Self {
        Self(status: status, text: text, conditionsJoin: conditionsJoin, conditions: conditions)
    }

    func replacingConditions(
        join: TransactionQueryJoin,
        conditions: [TransactionQueryCondition]
    ) -> Self {
        Self(status: status, text: text, conditionsJoin: join, conditions: conditions)
    }

    static let all = Self()
}

enum TransactionQueryScope: Hashable, Sendable {
    case account(String)
    case spending
}

struct TransactionQueryPageMetadata: Hashable, Sendable {
    let totalMatchCount: Int
    let querySignature: TransactionQuerySignature
    let matchingTransactionIDs: Set<String>
    let contributingTransactionIDs: Set<String>
    let attachedContextTransactionIDs: Set<String>
}

struct TransactionDrilldownRequest: Hashable, Sendable {
    let scope: TransactionQueryScope
    let query: TransactionFeedQuery
}

struct TransactionDrilldownResult: Hashable, Sendable {
    let querySignature: TransactionQuerySignature
    let displayTransactions: [ActualTransaction]
    let matchingTransactionIDs: Set<String>
    let contributingTransactions: [ActualTransaction]
    let attachedContextTransactionIDs: Set<String>
    let totalMatchCount: Int
}
