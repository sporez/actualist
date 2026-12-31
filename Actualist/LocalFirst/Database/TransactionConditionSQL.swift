import Foundation
import GRDB

/// One structured transaction condition as a SQL predicate, the way Actual's
/// `conditionsToAQL` (server/transactions/transaction-rules.ts) compiles it.
enum TransactionConditionSQL {
    /// Every row of a split family answers the condition alike, so the parent alone decides it.
    static func isParentSafe(_ condition: TransactionQueryCondition) -> Bool {
        switch condition {
        case .date, .period, .range(.date), .account, .accountOnBudget: true
        case .name(let name): name.field == .account
        case .amount, .range(.amount), .payee, .category, .flag, .transfer, .transferPayee: false
        }
    }

    static func predicate(
        _ condition: TransactionQueryCondition,
        split: TransactionSplitQueryExpressions,
        joins: TransactionReadJoins,
        normalizedDate: String,
        arguments: inout [DatabaseValueConvertible],
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> String {
        switch condition {
        case .date(let date):
            return datePredicate(date, expression: normalizedDate, arguments: &arguments)
        case .range(let range):
            return rangePredicate(range, split: split, normalizedDate: normalizedDate, arguments: &arguments)
        case .period(let period):
            // Actual compares the month with days 00 to 99, and a year with 00-00 to 99-99.
            arguments.append(period.rawValue + (period.isMonth ? "-00" : "-00-00"))
            arguments.append(period.rawValue + (period.isMonth ? "-99" : "-99-99"))
            return "(\(normalizedDate) >= ? AND \(normalizedDate) <= ?)"
        case .amount(let amount):
            return amountPredicate(amount, split: split, arguments: &arguments)
        case .name(let name):
            let expression = switch name.field {
            case .account: split.qualifiedAccount
            case .payee: joins.livePayee
            case .category: split.effectiveCategory(category: joins.liveCategory)
            }
            return try namePredicate(name, expression: expression, arguments: &arguments, in: database, db: db)
        case .accountOnBudget(let isOnBudget):
            return try accountBudgetPredicate(isOnBudget, split: split, in: database, db: db)
        case .account(let ids):
            return idPredicate(ids, expression: split.qualifiedAccount, arguments: &arguments)
        case .payee(let ids):
            return idPredicate(ids, expression: joins.livePayee, arguments: &arguments)
        case .category(let ids):
            let category = split.effectiveCategory(category: joins.liveCategory)
            if ids.operation == .isEqual, ids.values == [nil] {
                return """
                    (\(category) IS NULL
                     AND \(joins.transferIDExpression) IS NULL
                     AND \(split.qualifiedIsParent) = 0)
                    """
            }
            return idPredicate(
                ids,
                expression: category,
                arguments: &arguments
            )
        case .flag(let flag, let isSet):
            // Actual compares the column without a null check, so a missing value matches neither.
            let column = flag == .cleared ? split.qualifiedCleared : split.qualifiedReconciled
            return "\(column) = \(isSet ? 1 : 0)"
        case .transfer(let isTransfer):
            // Actual compiles `transfer is true/false` to `transfer_id IS [NOT] NULL`
            // (transaction-rules.ts conditionsToAQL); a transfer payee alone does not count.
            return "\(joins.transferIDExpression) IS \(isTransfer ? "NOT " : "")NULL"
        case .transferPayee(let isTransfer):
            return "(\(joins.isTransferPayeeExpression)) = \(isTransfer ? 1 : 0)"
        }
    }

    private static func datePredicate(
        _ condition: TransactionQueryDateCondition,
        expression: String,
        arguments: inout [DatabaseValueConvertible]
    ) -> String {
        switch condition.operation {
        case .isOn:
            arguments.append(condition.day.rawValue)
            return "\(expression) = ?"
        case .isApproximately:
            let bounds = approximateDateBounds(condition.day)
            arguments.append(bounds.lower)
            arguments.append(bounds.upper)
            return "(\(expression) >= ? AND \(expression) <= ?)"
        case .isAfter:
            arguments.append(condition.day.rawValue)
            return "\(expression) > ?"
        case .isOnOrAfter:
            arguments.append(condition.day.rawValue)
            return "\(expression) >= ?"
        case .isBefore:
            arguments.append(condition.day.rawValue)
            return "\(expression) < ?"
        case .isOnOrBefore:
            arguments.append(condition.day.rawValue)
            return "\(expression) <= ?"
        }
    }

    /// Actual's `isbetween` (transaction-rules.ts conditionsToAQL): both bounds are inclusive.
    /// An outflow or inflow range keeps a zero amount, unlike the single-value comparisons.
    private static func rangePredicate(
        _ range: RuleConditionRange,
        split: TransactionSplitQueryExpressions,
        normalizedDate: String,
        arguments: inout [DatabaseValueConvertible]
    ) -> String {
        switch range {
        case .date(let bounds):
            arguments.append(bounds.closed.lowerBound.rawValue)
            arguments.append(bounds.closed.upperBound.rawValue)
            return "(\(normalizedDate) >= ? AND \(normalizedDate) <= ?)"
        case .amount(let bounds, let direction):
            // Actual's transaction view reads a missing amount as zero.
            let amount = "IFNULL(\(split.qualifiedAmount), 0)"
            arguments.append(bounds.closed.lowerBound)
            arguments.append(bounds.closed.upperBound)
            switch direction {
            case .signed:
                return "(\(amount) >= ? AND \(amount) <= ?)"
            case .inflow:
                return "(\(amount) >= 0 AND \(amount) >= ? AND \(amount) <= ?)"
            case .outflow:
                return "(\(amount) <= 0 AND -\(amount) >= ? AND -\(amount) <= ?)"
            }
        }
    }

    /// Actual's single-amount comparisons (transaction-rules.ts conditionsToAQL).
    private static func amountPredicate(
        _ condition: TransactionQueryAmountCondition,
        split: TransactionSplitQueryExpressions,
        arguments: inout [DatabaseValueConvertible]
    ) -> String {
        // Actual's transaction view reads a missing amount as zero.
        let amount = "IFNULL(\(split.qualifiedAmount), 0)"
        let (sign, compared) = switch condition.direction {
        case .signed: ("", amount)
        case .inflow: ("\(amount) > 0 AND ", amount)
        case .outflow: ("\(amount) < 0 AND ", "-\(amount)")
        }
        let comparison: String
        switch condition.operation {
        case .isApproximately:
            let threshold = RuleConditionRange.approximateAmountThreshold(condition.value)
            arguments.append(condition.value - threshold)
            arguments.append(condition.value + threshold)
            return "(\(sign)\(compared) >= ? AND \(compared) <= ?)"
        case .isEqual: comparison = "="
        case .isGreater: comparison = ">"
        case .isGreaterOrEqual: comparison = ">="
        case .isLess: comparison = "<"
        case .isLessOrEqual: comparison = "<="
        }
        arguments.append(condition.value)
        return "(\(sign)\(compared) \(comparison) ?)"
    }

    /// Actual joins the live account, payee or category and tests its name; a row without one reads
    /// as empty text, and passes `doesNotContain`. The names are tested here and matched by id,
    /// because SQLite has neither Actual's normalisation nor its regular expressions.
    private static func namePredicate(
        _ condition: TransactionQueryNameCondition,
        expression: String,
        arguments: inout [DatabaseValueConvertible],
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> String {
        let names: [String: String] = switch condition.field {
        case .account: try EntityNameMapSQL.names(table: "accounts", liveOnly: true, in: database, db: db)
        case .payee: try PayeeSQL.listedPayeeNames(in: database, db: db)
        case .category: try EntityNameMapSQL.names(table: "categories", liveOnly: true, in: database, db: db)
        }
        let matcher = ActualNameMatcher(
            condition.operation == .matches ? .pattern(condition.text) : .containing(condition.text)
        )
        let matchesMissingName = matcher.matches("")
        let includesMissingName = condition.operation == .doesNotContain || matchesMissingName
        let listsMatches = !includesMissingName || condition.operation == .doesNotContain
        let ids = names.filter { matcher.matches($0.value) == listsMatches }.keys.sorted()
        arguments.append(String(decoding: try JSONEncoder().encode(ids), as: UTF8.self))
        let list = "(SELECT value FROM json_each(?))"
        return includesMissingName
            ? "(\(expression) IS NULL OR \(expression) NOT IN \(list))"
            : "\(expression) IN \(list)"
    }

    private static func accountBudgetPredicate(
        _ isOnBudget: Bool,
        split: TransactionSplitQueryExpressions,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> String {
        guard try database.tableExists("accounts", db: db) else { return "0 = 1" }
        let columns = try database.columnSet(for: "accounts", db: db)
        let offBudget = database.column("offbudget", fallback: "0", columns: columns)
        return """
            \(split.qualifiedAccount) IN (SELECT id FROM accounts
             WHERE \(database.predicateForLiveRows(columns: columns))
               AND IFNULL(\(offBudget), 0) = \(isOnBudget ? 0 : 1))
            """
    }

    /// `day` is validated by `TransactionQueryDay`, so the calendar lookups below
    /// cannot fail in practice. Should one fail, the bounds collapse to the day
    /// itself rather than trapping.
    private static func approximateDateBounds(_ day: TransactionQueryDay) -> (lower: String, upper: String) {
        guard let lower = ActualDateOnly.shiftedDayID(day.rawValue, byDays: -2),
              let upper = ActualDateOnly.shiftedDayID(day.rawValue, byDays: 2) else {
            return (day.rawValue, day.rawValue)
        }
        return (lower, upper)
    }

    private static func idPredicate(
        _ condition: TransactionQueryIDCondition,
        expression: String,
        arguments: inout [DatabaseValueConvertible]
    ) -> String {
        switch condition.operation {
        case .isEqual:
            guard condition.values.count == 1 else { return "0 = 1" }
            return idEqualityPredicate(
                condition.values[0],
                expression: expression,
                negated: false,
                arguments: &arguments
            )
        case .isNotEqual:
            guard condition.values.count == 1 else { return "0 = 1" }
            return idEqualityPredicate(
                condition.values[0],
                expression: expression,
                negated: true,
                arguments: &arguments
            )
        case .isOneOf, .isNotOneOf:
            guard !condition.values.isEmpty else { return "0 = 1" }
            let negated = condition.operation == .isNotOneOf
            var predicates: [String] = []
            for value in condition.values {
                predicates.append(idEqualityPredicate(
                    value,
                    expression: expression,
                    negated: negated,
                    arguments: &arguments
                ))
            }
            return "(\(predicates.joined(separator: negated ? " AND " : " OR ")))"
        }
    }

    private static func idEqualityPredicate(
        _ value: String?,
        expression: String,
        negated: Bool,
        arguments: inout [DatabaseValueConvertible]
    ) -> String {
        guard let value else {
            return negated ? "\(expression) IS NOT NULL" : "\(expression) IS NULL"
        }
        arguments.append(value)
        return negated
            ? "(\(expression) IS NULL OR \(expression) != ?)"
            : "\(expression) = ?"
    }
}
