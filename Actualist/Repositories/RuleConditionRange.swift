import Foundation

/// The pair of bounds Actual's `isbetween` takes on a date or amount condition
/// (`parseBetweenDate` and `parseBetweenAmount`, server/rules/rule-utils.ts).
/// `num1` and `num2` keep their stored order for writing; matching sorts them,
/// so either order selects the same inclusive range.
enum RuleConditionRange: Hashable, Sendable {
    struct Bounds<Value: Hashable & Comparable & Sendable>: Hashable, Sendable {
        let first: Value
        let second: Value

        var closed: ClosedRange<Value> { min(first, second)...max(first, second) }
    }

    /// An outflow range compares positive magnitudes of amounts at or below
    /// zero, an inflow range amounts at or above zero.
    enum AmountDirection: String, Hashable, Sendable {
        case signed
        case inflow
        case outflow
    }

    case date(Bounds<TransactionQueryDay>)
    /// Bounds are stored minor units.
    case amount(Bounds<Double>, AmountDirection)

    /// How far an "is approximately" amount may be off (`getApproxNumberThreshold`, shared/rules.ts).
    static func approximateAmountThreshold(_ amount: Double) -> Double {
        (abs(amount) * 0.075).rounded()
    }

    static func hasValidBounds(_ condition: RuleCondition) -> Bool {
        guard condition.operation == "isbetween" else { return true }
        switch condition.field {
        case "date": return dateBounds(condition.value) != nil
        case "amount": return amountBounds(condition.value) != nil
        default: return false
        }
    }

    /// Both bounds must be real `yyyy-MM-dd` days.
    static func dateBounds(_ value: RuleJSONValue) -> Bounds<TransactionQueryDay>? {
        bounds(value) { bound in
            // `TransactionQueryDay` trims whitespace; a stored bound must not need it.
            guard case .string(let text) = bound,
                  let day = TransactionQueryDay(rawValue: text),
                  day.rawValue == text else { return nil }
            return day
        }
    }

    /// Both bounds must be finite JSON numbers.
    static func amountBounds(_ value: RuleJSONValue) -> Bounds<Double>? {
        bounds(value) { bound in
            guard case .number(let number) = bound, number.isFinite else { return nil }
            return number
        }
    }

    private static func bounds<Value>(
        _ value: RuleJSONValue,
        parse: (RuleJSONValue) -> Value?
    ) -> Bounds<Value>? {
        guard case .object(let pair) = value,
              let first = pair["num1"].flatMap(parse),
              let second = pair["num2"].flatMap(parse) else { return nil }
        return Bounds(first: first, second: second)
    }
}
