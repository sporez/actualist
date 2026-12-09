import Foundation
import GRDB

/// Reads the schedules a category's templates name and the rows their forecast
/// needs (`TemplateScheduleForecast`).
enum TemplateScheduleInputSQL {
    /// Nil when the category has no schedule templates.
    static func forecast(
        categoryID: String,
        entries: [BudgetTemplateEntry],
        monthValue: Int,
        today: String,
        isTracking: Bool,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> TemplateScheduleForecast? {
        var schedules: [String: TemplateScheduleForecast.Schedule] = [:]
        for entry in entries where entry.type == "schedule" {
            guard let key = entry.scheduleLookupKey, schedules[key] == nil else {
                continue
            }
            schedules[key] = try schedule(for: entry, in: database, db: db)
        }
        guard !schedules.isEmpty else { return nil }
        return TemplateScheduleForecast(
            schedules: schedules,
            postings: try postings(
                categoryID: categoryID,
                schedules: Array(schedules.values),
                monthValue: monthValue,
                in: database,
                db: db
            ),
            today: today,
            isTracking: isTracking
        )
    }

    private static func schedule(
        for entry: BudgetTemplateEntry,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> TemplateScheduleForecast.Schedule {
        let missing = entry.missingScheduleError
        guard try database.tableExists("schedules", db: db), try database.tableExists("rules", db: db) else {
            throw missing
        }
        let scheduleColumns = try database.columnSet(for: "schedules", db: db)
        guard scheduleColumns.contains("id"), scheduleColumns.contains("name") else {
            throw missing
        }
        let completedColumn = scheduleColumns.contains("completed") ? "completed" : "0"
        let ruleColumn = scheduleColumns.contains("rule") ? "rule" : "NULL"
        let identityPredicate: String
        let identityArgument: String
        if let scheduleID = entry.presentScheduleID {
            identityPredicate = "id = ?"
            identityArgument = scheduleID
        } else {
            identityPredicate = "TRIM(name) = ?"
            identityArgument = entry.trimmedScheduleName ?? ""
        }
        let row = try Row.fetchOne(
            db,
            sql: """
                SELECT id, \(ruleColumn) AS rule, \(completedColumn) AS completed
                FROM schedules
                WHERE \(identityPredicate)
                  AND \(database.predicateForLiveRows(columns: scheduleColumns))
                LIMIT 1
                """,
            arguments: [identityArgument]
        )
        guard let row, let scheduleID = row["id"] as String? else {
            throw missing
        }
        guard let ruleID = row["rule"] as String?, !ruleID.isEmpty else {
            throw LocalFirstError.unsupportedTemplate("schedule")
        }

        let ruleColumns = try database.columnSet(for: "rules", db: db)
        guard ruleColumns.contains("conditions"), ruleColumns.contains("actions") else {
            throw LocalFirstError.unsupportedTemplate("schedule")
        }
        let ruleRow = try Row.fetchOne(
            db,
            sql: """
                SELECT conditions, actions
                FROM rules
                WHERE id = ?
                  AND \(database.predicateForLiveRows(columns: ruleColumns))
                LIMIT 1
                """,
            arguments: [ruleID]
        )
        guard let ruleRow,
              let conditionsJSON = ruleRow["conditions"] as String?,
              let actionsJSON = ruleRow["actions"] as String?,
              let conditionData = conditionsJSON.data(using: .utf8),
              let actionData = actionsJSON.data(using: .utf8),
              let conditions = try? JSONDecoder().decode([RuleCondition].self, from: conditionData),
              let actions = try? JSONDecoder().decode([RuleAction].self, from: actionData) else {
            throw LocalFirstError.unsupportedTemplate("schedule")
        }
        if actions.contains(where: actionIsUnsupported) {
            throw LocalFirstError.unsupportedTemplate(
                "schedule formula and split actions are not supported locally yet"
            )
        }

        let amountCondition = conditions.first {
            ["is", "isapprox", "isbetween"].contains($0.operation) && $0.field == "amount"
        }
        let dateCondition = conditions.first {
            ["is", "isapprox"].contains($0.operation) && $0.field == "date"
        }
        guard let amountCondition, let dateCondition else {
            throw LocalFirstError.unsupportedTemplate("schedule")
        }

        let nextDates = try ScheduleReviewSQL.captureScheduleNextDates(scheduleID: scheduleID, in: database, db: db)
        return TemplateScheduleForecast.Schedule(
            id: scheduleID,
            amount: try ruleAmount(amountCondition),
            date: try dateRule(dateCondition),
            storedNextDate: nextDates.first(where: { !$0.tombstone })?.effectiveDate.flatMap {
                ActualDateOnly.epochDay($0) == nil ? nil : $0
            },
            completed: SQLiteValueCoercion.lenientBool(row["completed"])
        )
    }

    /// Live on-budget rows in the category or linked to its schedules, from as
    /// far back as the forecast can look.
    private static func postings(
        categoryID: String,
        schedules: [TemplateScheduleForecast.Schedule],
        monthValue: Int,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> [TemplateScheduleForecast.Posting] {
        guard try database.tableExists("transactions", db: db),
              try database.tableExists("accounts", db: db) else {
            return []
        }
        let columns = try database.columnSet(for: "transactions", db: db)
        let split = TransactionSplitQueryExpressions(columns: columns)
        let joins = try TransactionReadJoins.resolve(
            split: split, transactionColumns: columns, includeNames: false, in: database, db: db
        )
        let accountColumns = try database.columnSet(for: "accounts", db: db)
        let date = database.normalizedDateExpression(split.qualifiedDate)
        let placeholders = Array(repeating: "?", count: schedules.count).joined(separator: ", ")
        var arguments: [String] = [categoryID] + schedules.map(\.id)

        // A completed schedule's payments count from its stored next date on,
        // and from the beginning when it has none.
        let searchMonth = try BudgetTemplateCalendar.shiftedMonth(
            monthValue, by: -TemplateScheduleForecast.linkedSearchMonths
        )
        let completed = schedules.filter(\.completed)
        var dateFilter = ""
        if completed.allSatisfy({ $0.storedNextDate != nil }) {
            dateFilter = "AND \(date) >= ?"
            let searchStart = "\(YearMonth.id(packed: searchMonth))-01"
            arguments.append(min(searchStart, completed.compactMap(\.storedNextDate).min() ?? searchStart))
        }

        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT \(date) AS day, \(split.qualifiedAmount) AS amount,
                       \(split.qualifiedSchedule) AS schedule, \(joins.liveCategory) AS category_id
                FROM transactions t
                \(joins.sql)
                LEFT JOIN accounts a ON a.id = \(split.qualifiedAccount)
                \(split.parentJoin())
                WHERE \(split.liveInlinePredicate())
                  AND a.offbudget = 0
                  AND \(database.predicateForLiveRows(columns: accountColumns, tableAlias: "a"))
                  AND (\(joins.liveCategory) = ? OR \(split.qualifiedSchedule) IN (\(placeholders)))
                  \(dateFilter)
                """,
            arguments: StatementArguments(arguments)
        )
        return rows.compactMap { row in
            guard let day = SQLiteValueCoercion.lenientString(row["day"]),
                  ActualDateOnly.epochDay(day) != nil else {
                return nil
            }
            return TemplateScheduleForecast.Posting(
                dayID: day,
                amount: SQLiteValueCoercion.int(row, "amount") ?? 0,
                scheduleID: SQLiteValueCoercion.text(row, "schedule"),
                isInCategory: SQLiteValueCoercion.text(row, "category_id") == categoryID
            )
        }
    }

    private static func actionIsUnsupported(_ action: RuleAction) -> Bool {
        if action.options?["formula"] != nil {
            return true
        }
        if action.operation == "set", action.field == "amount" {
            return true
        }
        if ["split", "set-split-amount"].contains(action.operation) {
            return true
        }
        return false
    }

    private static func ruleAmount(_ condition: RuleCondition) throws -> Double {
        if condition.operation == "isbetween" {
            guard case .object(let range) = condition.value,
                  let num1 = range["num1"].flatMap(number),
                  let num2 = range["num2"].flatMap(number) else {
                throw LocalFirstError.unsupportedTemplate("schedule")
            }
            return Double(try BudgetTemplateEngine.actualRound(num1 + num2)) / 2
        }
        guard let amount = number(condition.value) else {
            throw LocalFirstError.unsupportedTemplate("schedule")
        }
        return amount
    }

    private static func number(_ value: RuleJSONValue) -> Double? {
        switch value {
        case .number(let number):
            return number
        case .string(let text):
            return Double(text)
        default:
            return nil
        }
    }

    private static func dateRule(_ condition: RuleCondition) throws -> TemplateScheduleForecast.DateRule {
        switch condition.value {
        case .string(let date):
            guard BudgetTemplateCalendar.validatedDate(date) != nil else {
                throw LocalFirstError.unsupportedTemplate("schedule")
            }
            return .once(date)
        case .object(let object):
            if object["patterns"] != nil {
                throw LocalFirstError.unsupportedTemplate(
                    "schedule date patterns are not supported locally yet"
                )
            }
            do {
                return .repeating(try ScheduleRuleProjection.recurrence(
                    from: condition.value,
                    calendar: BudgetTemplateCalendar.gregorian
                ))
            } catch {
                throw LocalFirstError.unsupportedTemplate("schedule")
            }
        default:
            throw LocalFirstError.unsupportedTemplate("schedule")
        }
    }
}
