import Foundation
import GRDB

/// One structured transaction condition as a SQL predicate, the way Actual's
/// `conditionsToAQL` (server/transactions/transaction-rules.ts) compiles it.
enum TransactionConditionSQL {
    /// Every row of a split family answers the condition alike, so the parent alone decides it.
    static func isParentSafe(_ condition: TransactionQueryCondition) -> Bool {
        switch condition {
        case .date, .period, .range(.date), .account, .accountOnBudget: true
        // A pattern taken from another field of the row can differ between the lines of one family.
        case .name(let name): if case .field? = name.operand { false } else { name.field == .account }
        case .amount, .range(.amount), .payee, .category, .categoryGroup, .notes, .flag, .transfer, .transferPayee: false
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
            case .categoryGroup: try ActualTextFieldSQL.liveCategoryGroup(split: split, joins: joins, in: database, db: db)
            }
            return try namePredicate(
                name, expression: expression, split: split, joins: joins, arguments: &arguments, in: database, db: db
            )
        case .notes(let notes):
            return try notesPredicate(notes, split: split, joins: joins, arguments: &arguments, in: database, db: db)
        case .accountOnBudget(let isOnBudget):
            return try accountBudgetPredicate(isOnBudget, split: split, in: database, db: db)
        case .account(let ids):
            let account = try ActualTextFieldSQL.liveAccount(split: split, in: database, db: db)
            return idPredicate(ids, expression: account, arguments: &arguments)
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
        case .categoryGroup(let ids):
            let group = try ActualTextFieldSQL.liveCategoryGroup(split: split, joins: joins, in: database, db: db)
            return idPredicate(ids, expression: group, arguments: &arguments)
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

    /// Actual joins the live account, payee, category or group and tests its name; a row without one reads
    /// as empty text, and passes `doesNotContain`. The names are tested here and matched by id,
    /// because SQLite has neither Actual's normalisation nor its regular expressions.
    private static func namePredicate(
        _ condition: TransactionQueryNameCondition,
        expression: String,
        split: TransactionSplitQueryExpressions,
        joins: TransactionReadJoins,
        arguments: inout [DatabaseValueConvertible],
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> String {
        let test: ActualNameMatcher.Test
        switch condition.operand {
        case nil:
            test = .containing(condition.text)
        case .text(let pattern)?:
            test = .pattern(pattern)
        case .failing?:
            throw ActualTextOperandError(text: condition.text)
        case .field(let field)?:
            let named: ActualTextField = switch condition.field {
            case .account: .accountName
            case .payee: .payeeName
            case .category: .categoryName
            case .categoryGroup: .categoryGroupName
            }
            return try textPairPredicate(
                .matches,
                ActualTextFieldSQL.expression(named, split: split, joins: joins, in: database, db: db),
                ActualTextFieldSQL.expression(field, split: split, joins: joins, in: database, db: db),
                lowercased: false, split: split, joins: joins, arguments: &arguments, db: db
            )
        }
        let names: [String: String] = switch condition.field {
        case .account: try EntityNameMapSQL.names(table: "accounts", liveOnly: true, in: database, db: db)
        case .payee: try PayeeSQL.listedPayeeNames(in: database, db: db)
        case .category: try EntityNameMapSQL.names(table: "categories", liveOnly: true, in: database, db: db)
        case .categoryGroup: try EntityNameMapSQL.names(table: "category_groups", liveOnly: true, in: database, db: db)
        }
        let matcher = ActualNameMatcher(test)
        let matchesMissingName = matcher.matches("")
        let includesMissingName = condition.operation == .doesNotContain || matchesMissingName
        let listsMatches = !includesMissingName || condition.operation == .doesNotContain
        let ids = names.filter { matcher.matches($0.value) == listsMatches }.keys.sorted()
        let list = try list(ids, arguments: &arguments)
        return includesMissingName
            ? "(\(expression) IS NULL OR \(expression) NOT IN \(list))"
            : "\(expression) IN \(list)"
    }

    private static func list(_ values: [String], arguments: inout [DatabaseValueConvertible]) throws -> String {
        arguments.append(String(decoding: try JSONEncoder().encode(values), as: UTF8.self))
        return "(SELECT value FROM json_each(?))"
    }

    /// The notes are tested here, for the reason names are, and matched by their exact text.
    private static func notesPredicate(
        _ condition: TransactionQueryNotesCondition,
        split: TransactionSplitQueryExpressions,
        joins: TransactionReadJoins,
        arguments: inout [DatabaseValueConvertible],
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> String {
        let notes = split.qualifiedNotes
        let matches: (String) -> Bool
        let includesMissing: Bool
        switch (condition.operation, condition.operand) {
        case (_, .failing?):
            throw ActualTextOperandError(text: condition.text)
        case (_, .field(let field)?):
            let other = try ActualTextFieldSQL.expression(field, split: split, joins: joins, in: database, db: db)
            return try textPairPredicate(
                condition.operation, notes, other, lowercased: true, split: split, joins: joins, arguments: &arguments, db: db
            )
        case (.isEqual, .text(let text)?):
            // Only the empty text finds missing notes.
            (matches, includesMissing) = ({ isSame($0.actualLowercased, text) }, text.isEmpty)
        case (.isNotEqual, .text(let text)?):
            (matches, includesMissing) = ({ !isSame($0.actualLowercased, text) }, true)
        case (.matches, .text(let pattern)?):
            let matcher = ActualNameMatcher(.pattern(pattern))
            (matches, includesMissing) = ({ matcher.matches($0.actualLowercased) }, matcher.matches(""))
        case (.contains, _):
            let matcher = ActualNameMatcher(.containing(condition.text))
            (matches, includesMissing) = ({ matcher.matches($0) }, matcher.matches(""))
        case (.doesNotContain, _):
            let matcher = ActualNameMatcher(.containing(condition.text))
            (matches, includesMissing) = ({ !matcher.matches($0) }, true)
        case (.hasAllTags, _), (.hasAnyTag, _):
            let matcher = ActualTagMatcher(condition.text, requiresAll: condition.operation == .hasAllTags)
            (matches, includesMissing) = ({ matcher.matches($0) }, false)
        case (.isEqual, nil), (.isNotEqual, nil), (.matches, nil):
            return "0 = 1"
        }
        var matched: [String] = []
        var others: [String] = []
        for note in try String.fetchAll(
            db, sql: "SELECT DISTINCT CAST(\(notes) AS TEXT) FROM transactions \(split.tableAlias) WHERE \(notes) IS NOT NULL"
        ) {
            if matches(note) { matched.append(note) } else { others.append(note) }
        }
        // The shorter list goes to SQLite.
        let isListed = matched.count <= others.count
        let predicate = "\(notes) \(isListed ? "IN" : "NOT IN") \(try list(isListed ? matched : others, arguments: &arguments))"
        return includesMissing ? "(\(notes) IS NULL OR \(predicate))" : "(\(notes) IS NOT NULL AND \(predicate))"
    }

    /// `is`, `isNot` or `matches` between two fields of the same row. Notes, the first, are lowercased and a
    /// name is not. The second never is, and a missing one is the pattern `null`, as JavaScript writes it.
    private static func textPairPredicate(
        _ operation: TransactionQueryNotesOperation,
        _ text: String,
        _ other: String,
        lowercased: Bool,
        split: TransactionSplitQueryExpressions,
        joins: TransactionReadJoins,
        arguments: inout [DatabaseValueConvertible],
        db: Database
    ) throws -> String {
        let compiler = ActualRegularExpression.Compiler()
        var expressions: [String: ActualRegularExpression?] = [:]
        func matchesPattern(_ pattern: String, _ text: String) -> Bool {
            if let compiled = expressions[pattern] { return compiled?.matches(text) ?? false }
            let compiled = compiler.expression(pattern)
            expressions[pattern] = .some(compiled)
            return compiled?.matches(text) ?? false
        }
        let rows = try Row.fetchAll(db, sql: """
            SELECT \(split.tableAlias).id, CAST(\(text) AS TEXT), CAST(\(other) AS TEXT)
            FROM transactions \(split.tableAlias)
            \(joins.sql)
            """)
        var ids: [String] = []
        for row in rows {
            let text = (row[1] as String?).map { lowercased ? $0.actualLowercased : $0 }
            let other = row[2] as String?
            let isMatch: Bool
            switch operation {
            case .isEqual:
                isMatch = if let text, let other { isSame(text, other) } else { false }
            case .isNotEqual:
                isMatch = if let text, let other { !isSame(text, other) } else { text == nil }
            case .matches:
                isMatch = matchesPattern(other ?? "null", text ?? "")
            case .contains, .doesNotContain, .hasAllTags, .hasAnyTag:
                isMatch = false
            }
            if isMatch { ids.append(row[0]) }
        }
        return "\(split.tableAlias).id IN \(try list(ids, arguments: &arguments))"
    }

    /// Byte for byte, as SQLite compares. Swift would call two spellings of one accent equal.
    private static func isSame(_ lhs: String, _ rhs: String) -> Bool { lhs.utf8.elementsEqual(rhs.utf8) }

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
        // Actual makes an empty list match nothing, also for "is not one of".
        guard !condition.values.isEmpty else { return "0 = 1" }
        let ids = condition.values.compactMap { $0 }
        let includesNothing = condition.values.contains(nil)
        arguments.append(contentsOf: ids)
        let list = "(\(Array(repeating: "?", count: ids.count).joined(separator: ", ")))"
        switch condition.operation {
        case .isEqual, .isOneOf:
            guard !ids.isEmpty else { return "\(expression) IS NULL" }
            return includesNothing ? "(\(expression) IS NULL OR \(expression) IN \(list))" : "\(expression) IN \(list)"
        case .isNotEqual, .isNotOneOf:
            guard !ids.isEmpty else { return "\(expression) IS NOT NULL" }
            return includesNothing ? "\(expression) NOT IN \(list)" : "(\(expression) IS NULL OR \(expression) NOT IN \(list))"
        }
    }
}
