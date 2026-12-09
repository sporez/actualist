import Foundation
import GRDB

/// Category carryover ("rollover") writes: the categories and months one toggle reaches, and its cells.
enum BudgetCarryoverSQL {
    enum Scope: Sendable {
        case category(String)
        case allExpenses
    }

    /// The last month a toggle writes.
    enum Horizon: Sendable {
        /// The last month Actual would load for the budget today (`getBudgetRange`, budget/base.ts),
        /// from the stored allocations. A later start month is kept.
        case planned(currentMonth: String)
        /// A horizon the caller already knows.
        case through(month: String)
    }

    private static let minimumMonthsAhead = 12
    private static let monthsAfterLatestAllocation = 3
    private static let maximumMonthsAhead = 60
    private static let maximumMonthSpan = 600

    /// Built inside the write transaction, so the horizon and row ids come from the rows being written.
    /// The outcome is the drafts.
    static func carryoverPlan(
        scope: Scope,
        carryover: Bool,
        startMonth: String,
        horizon: Horizon,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> UserActionPlan<[ActualSyncDecodedMessage]> {
        let startMonthValue = try BudgetDatabase.actualMonthValue(startMonth)
        let table = try database.budgetTable(db: db)
        let categoryIDs: [String]
        // History names one category, or none for the all-expense toggle.
        let categoryCount: Int
        switch scope {
        case .category(let categoryID):
            let trimmed = categoryID.trimmingCharacters(in: .whitespacesAndNewlines)
            let isIncome = try TemplateCategorySQL.templateCategoryIsIncomeByID(in: database, db: db)[trimmed] ?? false
            guard BudgetActionEligibility.allows(.carryover(isIncome: isIncome), in: table) else {
                throw BudgetModeWriteError.unsupportedAction
            }
            try BudgetRowSQL.validateBudgetCategoryID(trimmed, in: database, db: db)
            categoryIDs = [trimmed]
            categoryCount = 1
        case .allExpenses:
            guard BudgetActionEligibility.allows(.carryover(isIncome: false), in: table) else {
                throw BudgetModeWriteError.unsupportedAction
            }
            categoryIDs = try TemplateCategorySQL.templateCategoryIDsInBudgetOrder(
                includeIncome: false,
                includeHidden: true,
                in: database,
                db: db
            )
            categoryCount = 0
        }
        let columns = try database.requiredColumns(
            table: table.rawValue,
            required: ["month", "category", "carryover"],
            db: db
        )

        let throughMonthValue: Int
        switch horizon {
        case .planned(let currentMonth):
            throughMonthValue = max(startMonthValue, try plannedEndMonth(
                currentMonth: currentMonth, table: table, columns: columns, in: database, db: db
            ))
        case .through(let month):
            throughMonthValue = try BudgetDatabase.actualMonthValue(month)
        }
        guard throughMonthValue >= startMonthValue else {
            throw LocalFirstError.refusedChange("That rollover month range is not valid.")
        }
        // Bound the fan-out: a very old start month must not turn one toggle into a loop over
        // thousands of months.
        let lastAllowed = YearMonth.shiftedUnchecked(packed: startMonthValue, by: maximumMonthSpan - 1)
        guard throughMonthValue <= lastAllowed else {
            throw LocalFirstError.refusedChange("That rollover month range is too large.")
        }

        let drafts = try messages(
            categoryIDs: categoryIDs,
            carryover: carryover,
            months: startMonthValue...throughMonthValue,
            table: table,
            columns: columns,
            in: database,
            db: db
        )
        return UserActionPlan(
            drafts: drafts,
            descriptor: drafts.isEmpty ? nil : .carryover(CarryoverActionDescriptor(
                startMonth: startMonth,
                after: carryover,
                categoryCount: categoryCount
            )),
            outcome: drafts
        )
    }

    private static func plannedEndMonth(
        currentMonth: String,
        table: BudgetTable,
        columns: Set<String>,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> Int {
        let current = try BudgetDatabase.actualMonthValue(currentMonth)
        let minimumEnd = YearMonth.shiftedUnchecked(packed: current, by: minimumMonthsAhead)
        guard columns.contains("amount"),
              let latest = try latestAllocatedMonth(table: table, in: database, db: db) else {
            return minimumEnd
        }
        let afterLatest = YearMonth.shiftedUnchecked(packed: latest, by: monthsAfterLatestAllocation)
        let maximumEnd = YearMonth.shiftedUnchecked(packed: current, by: maximumMonthsAhead)
        return max(minimumEnd, min(afterLatest, maximumEnd))
    }

    /// Actual's `getLatestAllocatedMonth`: the last month with a nonzero amount for a live category in
    /// the active budget type's table. Rows holding only a carryover flag or a cleared amount do not count.
    private static func latestAllocatedMonth(
        table: BudgetTable,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> Int? {
        guard try database.tableExists("categories", db: db) else { return nil }
        let live = database.predicateForLiveRows(
            columns: try database.columnSet(for: "categories", db: db),
            tableAlias: "c"
        )
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT DISTINCT \(database.normalizedMonthExpression("b.month")) AS month
                FROM \(database.quotedIdentifier(table.rawValue)) b
                JOIN categories c ON c.id = b.category
                WHERE b.month IS NOT NULL AND b.amount != 0 AND \(live)
                """
        )
        return rows
            .compactMap { YearMonth.canonicalID(SQLiteValueCoercion.lenientString($0["month"])) }
            .max()
            .map(YearMonth.packedUnchecked)
    }

    private static func messages(
        categoryIDs: [String],
        carryover: Bool,
        months: ClosedRange<Int>,
        table: BudgetTable,
        columns: Set<String>,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> [ActualSyncDecodedMessage] {
        var builder = LocalFirstSyncMessageBuilder()
        var messages: [ActualSyncDecodedMessage] = []
        let existingRowIDs = try BudgetRowSQL.budgetRowIDs(table: table, columns: columns, in: database, db: db)
        for categoryID in categoryIDs {
            var monthValue = months.lowerBound
            while monthValue <= months.upperBound {
                let existingRowID = existingRowIDs[YearMonth.id(packed: monthValue)]?[categoryID]
                let rowID = existingRowID
                    ?? BudgetRowSQL.budgetRowID(monthValue: monthValue, categoryID: categoryID)

                // Actual writes the identity cells only when it inserts the row, and
                // its carryover insert stores the month as text.
                if existingRowID == nil {
                    messages += try BudgetRowSQL.budgetRowIdentityMessages(
                        table: table, rowID: rowID, monthValue: monthValue,
                        categoryID: categoryID, monthAsText: true, builder: &builder
                    )
                }
                messages.append(
                    try builder.makeMessage(
                        dataset: table.rawValue,
                        row: rowID,
                        column: "carryover",
                        value: .bool(carryover)
                    )
                )

                monthValue = YearMonth.nextUnchecked(packed: monthValue)
            }
        }
        return messages
    }
}
