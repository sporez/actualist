import Foundation
import GRDB

/// The History facts of an Apply Templates gesture and the cells its undo
/// reads and writes. The pure restore rule is `BudgetActionUndo`.
enum TemplateActionLogSQL {
    /// Pairs what the apply is about to write with the live cells, inside the
    /// write transaction. `entries` keep the amount changes the History summary
    /// counts; the inverse also carries every cell written.
    static func captureFacts(
        month: String,
        mode: BudgetTemplateApplicationMode,
        assignments: [BudgetTemplateAssignment],
        cells: [BudgetTemplateCellWrite],
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> ActionLogSQL.ActionLogFacts {
        let budgets = try BudgetCategoryValueSQL.categoryBudgets(month: month, in: database, db: db)
        var entries: [BudgetTemplateAssignmentFact] = []
        var affectedIDs: [String] = []
        for assignment in assignments.sorted(by: { $0.categoryID < $1.categoryID }) {
            let trimmed = assignment.categoryID.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            entries.append(BudgetTemplateAssignmentFact(
                categoryID: trimmed,
                before: budgets[trimmed]?.budgeted ?? 0,
                after: assignment.amount
            ))
            affectedIDs.append(trimmed)
        }
        let goals = try BudgetCategoryGoalSQL.goalCells(month: month, in: database, db: db)
        let summary = TemplateBudgetAction(month: month, mode: mode, entries: entries)
        var inverse = summary
        inverse.cells = cells.map { write in
            BudgetTemplateCellFact(
                categoryID: write.categoryID,
                amount: write.amount.map { BudgetCellChange(before: budgets[write.categoryID]?.budgeted ?? 0, after: $0) },
                goal: write.goal.map { BudgetCellChange(before: goals[write.categoryID] ?? .empty, after: $0) }
            )
        }
        return ActionLogSQL.ActionLogFacts(
            kind: .template,
            month: month,
            summary: .template(summary),
            inverse: .template(inverse),
            affectedCategoryIDs: affectedIDs
        )
    }

    /// The live row of every category the apply's `cells` name; nil for a
    /// deleted category. Empty for any other record, or one recorded before
    /// `cells` existed.
    static func liveCellsForUndo(
        record: BudgetActionRecord,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> [String: BudgetTemplateLiveCells?] {
        guard case .template(let template) = record.inverse, let cells = template.cells else {
            return [:]
        }
        let amounts = try ActionLogSQL.liveBudgeted(
            categoryIDs: cells.map(\.categoryID),
            month: template.month,
            in: database,
            db: db
        )
        let goals = try BudgetCategoryGoalSQL.goalCells(month: template.month, in: database, db: db)
        var live: [String: BudgetTemplateLiveCells?] = [:]
        for (categoryID, amount) in amounts {
            live[categoryID] = amount.map { BudgetTemplateLiveCells(amount: $0, goal: goals[categoryID] ?? .empty) }
        }
        return live
    }

    static func undoMessages(
        _ restores: [BudgetTemplateCellRestore],
        month: String,
        builder: inout LocalFirstSyncMessageBuilder,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> [ActualSyncDecodedMessage] {
        let monthValue = try BudgetDatabase.actualMonthValue(month)
        let table = try database.budgetTable(db: db)
        let columns = try database.requiredColumns(
            table: table.rawValue,
            required: ["month", "category", "amount"],
            db: db
        )
        var messages: [ActualSyncDecodedMessage] = []
        for restore in restores {
            if let amount = restore.amount {
                messages += try BudgetRowSQL.assignCategoryBudgetMessages(
                    categoryID: restore.categoryID,
                    budgeted: amount,
                    monthValue: monthValue,
                    table: table,
                    columns: columns,
                    builder: &builder,
                    in: database,
                    db: db
                )
            }
            if let goal = restore.goal {
                messages += try TemplateApplySQL.assignCategoryGoalMessages(
                    categoryID: restore.categoryID,
                    goal: goal.goal,
                    longGoal: goal.longGoal,
                    monthValue: monthValue,
                    table: table,
                    columns: columns,
                    builder: &builder,
                    in: database,
                    db: db
                )
            }
        }
        return messages
    }
}
