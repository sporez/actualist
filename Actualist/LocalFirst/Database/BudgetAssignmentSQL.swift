import Foundation
import GRDB

enum BudgetAssignmentSQL {
    static func assignCategoryBudgetMessages(
        categoryID: String,
        budgeted: Int,
        month: String,
        builder: inout LocalFirstSyncMessageBuilder,
        in database: isolated BudgetDatabase
    ) throws -> [ActualSyncDecodedMessage] {
        let trimmedCategoryID = categoryID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCategoryID.isEmpty else {
            throw LocalFirstError.invalidLocalWrite("missing category")
        }
        let monthValue = try BudgetDatabase.actualMonthValue(month)

        return try database.queue.read { db in
            let table = try database.budgetTable(db: db)
            let isIncome = try TemplateCategorySQL.templateCategoryIsIncomeByID(in: database, db: db)[trimmedCategoryID] ?? false
            guard BudgetActionEligibility.allows(.directAssignment(isIncome: isIncome), in: table) else {
                throw BudgetModeWriteError.unsupportedAction
            }
            let columns = try database.requiredColumns(
                table: table.rawValue,
                required: ["month", "category", "amount"],
                db: db
            )
            try BudgetRowSQL.validateBudgetCategoryID(trimmedCategoryID, in: database, db: db)

            return try BudgetRowSQL.assignCategoryBudgetMessages(
                categoryID: trimmedCategoryID,
                budgeted: budgeted,
                monthValue: monthValue,
                table: table,
                columns: columns,
                builder: &builder,
                in: database,
                db: db
            )
        }
    }

    private static let toBudgetRowCategoryID = "to-budget"

    static func moveMoneyMessages(
        commands: [BudgetMoveMoneyCommand],
        month: String,
        builder: inout LocalFirstSyncMessageBuilder,
        in database: isolated BudgetDatabase
    ) throws -> [ActualSyncDecodedMessage] {
        try database.queue.read { db in
            try moveMoneyMessages(commands: commands, month: month, builder: &builder, in: database, db: db)
        }
    }

    /// The commands a move commits: covers and moves from To Budget limited to what their source has
    /// left in `month` (a category's available balance, or To Budget), each leg seeing the legs before it.
    /// Plain moves pass through unchanged. A cover with nothing to move is dropped.
    static func resolvedMoveMoneyCommands(
        _ commands: [BudgetMoveMoneyCommand],
        month: String,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> [BudgetMoveMoneyCommand] {
        guard commands.contains(where: { $0.kind != .move }) else {
            return commands
        }
        let budgetMonth = try BudgetMonthSQL.fetchBudgetMonth(month: month, in: database, db: db)
        var remaining: [String?: Int] = [nil: budgetMonth.toBudget]
        for category in budgetMonth.categoryGroups.flatMap(\.categories) {
            remaining[category.id] = category.balance
        }
        var resolved: [BudgetMoveMoneyCommand] = []
        for command in commands {
            guard command.kind != .move else {
                resolved.append(command)
                continue
            }
            guard let capped = command.limited(toSourceAvailable: remaining[command.fromCategoryID] ?? 0) else {
                continue
            }
            remaining[command.fromCategoryID] = try BudgetTemplateEngine.checkedSubtract(
                remaining[command.fromCategoryID] ?? 0,
                capped.amount
            )
            resolved.append(capped)
        }
        return resolved
    }

    /// Reads the live budget rows through `db`, so a Move Money commit built in
    /// its own write transaction starts from the latest assigned amounts.
    static func moveMoneyMessages(
        commands: [BudgetMoveMoneyCommand],
        month: String,
        builder: inout LocalFirstSyncMessageBuilder,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> [ActualSyncDecodedMessage] {
        guard !commands.isEmpty else {
            return []
        }
        let monthValue = try BudgetDatabase.actualMonthValue(month)

        let table = try database.budgetTable(db: db)
        guard BudgetActionEligibility.allows(.moveMoney, in: table) else {
            throw BudgetModeWriteError.unsupportedAction
        }
        let columns = try database.requiredColumns(
            table: table.rawValue,
            required: ["month", "category", "amount"],
            db: db
        )
        let initialBudgets = try BudgetCategoryValueSQL.categoryBudgets(month: YearMonth.id(packed: monthValue), in: database, db: db)
        var budgetedByCategory = initialBudgets.mapValues(\.budgeted)
        var affectedCategoryIDs: Set<String> = []

        for command in commands {
            // A transfer-available limited to nothing still writes the destination's row, as Actual does.
            guard command.amount > 0 || (command.kind == .transferAvailable && command.amount == 0) else {
                throw LocalFirstError.invalidLocalWrite("missing amount")
            }
            guard command.amount <= BudgetMoveMoneyCommand.maximumAmount else {
                throw LocalFirstError.numericValueOutOfRange
            }
            guard command.fromCategoryID != nil || command.toCategoryID != nil else {
                throw LocalFirstError.invalidLocalWrite("missing category")
            }
            if let fromCategoryID = command.fromCategoryID?.trimmingCharacters(in: .whitespacesAndNewlines) {
                try BudgetRowSQL.validateBudgetCategoryID(fromCategoryID, in: database, db: db)
                budgetedByCategory[fromCategoryID] = try BudgetTemplateEngine.checkedSubtract(
                    budgetedByCategory[fromCategoryID] ?? 0,
                    command.amount
                )
                affectedCategoryIDs.insert(fromCategoryID)
            }
            if let toCategoryID = command.toCategoryID?.trimmingCharacters(in: .whitespacesAndNewlines) {
                try BudgetRowSQL.validateBudgetCategoryID(toCategoryID, in: database, db: db)
                budgetedByCategory[toCategoryID] = try BudgetTemplateEngine.checkedAdd(
                    budgetedByCategory[toCategoryID] ?? 0,
                    command.amount
                )
                affectedCategoryIDs.insert(toCategoryID)
            }
        }

        var messages: [ActualSyncDecodedMessage] = []
        // Actual's transfer-category from To Budget stores the move under a `to-budget` row. Its handler
        // reads that row's amount from a sheet cell that never exists, so each move writes the negated amount.
        if let toBudgetLeg = commands.last(where: { $0.fromCategoryID == nil && $0.kind == .move }) {
            messages.append(contentsOf: try BudgetRowSQL.assignCategoryBudgetMessages(
                categoryID: Self.toBudgetRowCategoryID,
                budgeted: -toBudgetLeg.amount,
                monthValue: monthValue,
                table: table,
                columns: columns,
                builder: &builder,
                in: database,
                db: db
            ))
        }
        for categoryID in affectedCategoryIDs.sorted() {
            messages.append(contentsOf: try BudgetRowSQL.assignCategoryBudgetMessages(
                categoryID: categoryID,
                budgeted: budgetedByCategory[categoryID] ?? 0,
                monthValue: monthValue,
                table: table,
                columns: columns,
                builder: &builder,
                in: database,
                db: db
            ))
        }
        return messages
    }
}
