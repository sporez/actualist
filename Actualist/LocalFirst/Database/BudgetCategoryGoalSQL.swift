import Foundation
import GRDB

/// Every read of a budget row's stored `goal` and `long_goal` cells. Apply
/// Templates writes them (`TemplateApplySQL`); the Budget month read, the
/// template preview and the template undo read them here.
enum BudgetCategoryGoalSQL {
    /// `month`'s stored cells in the active budget table, by category. A row
    /// whose cells are both empty is listed; a category without a row is not.
    /// Empty when the table has no `goal` column. The first row for a category
    /// decides, as `BudgetRowSQL.budgetRowID` does.
    static func goalCells(
        month: String,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> [String: BudgetGoalCells] {
        guard let source = try BudgetCategoryValueSQL.categoryBudgetSource(in: database, db: db),
              source.columns.contains("goal"),
              source.columns.contains("category") else {
            return [:]
        }
        let longGoal = source.columns.contains("long_goal") ? "long_goal" : "NULL"
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT category, goal, \(longGoal) AS long_goal
                FROM \(database.quotedIdentifier(source.table.rawValue))
                WHERE \(database.normalizedMonthExpression("month")) = ?
                """,
            arguments: [month]
        )
        var result: [String: BudgetGoalCells] = [:]
        for row in rows {
            guard let categoryID = SQLiteValueCoercion.nonEmptyString(row, "category"),
                  result[categoryID] == nil else {
                continue
            }
            result[categoryID] = BudgetGoalCells(
                goal: SQLiteValueCoercion.int(row, "goal"),
                longGoal: SQLiteValueCoercion.int(row, "long_goal")
            )
        }
        return result
    }

    /// The goal each category's row is compared with in `month`. Categories
    /// without a stored goal are absent.
    static func goals(
        month: String,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> [String: BudgetCategoryGoal] {
        try goalCells(month: month, in: database, db: db).compactMapValues(\.categoryGoal)
    }
}
