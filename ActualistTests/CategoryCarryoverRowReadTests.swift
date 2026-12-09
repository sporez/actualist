import Foundation
import GRDB
import Testing
@testable import Actualist

/// "Enable rollover for all" reads the budget rows once. The
/// per-category, per-month `budgetRowID` lookup is the oracle for which row id
/// each message targets. A month with a row gets only its carryover cell; a month
/// without one also gets its month (as text) and category cells, as in Actual.
@MainActor
struct CategoryCarryoverRowReadTests {
    private let fixtures = LocalFirstActualStoreTests()

    private func database(tracking: Bool) async throws -> BudgetDatabase {
        // 202301 exists only as a custom-id row, so a synthetic id would be wrong.
        let customRow = tracking
            ? "INSERT INTO reflect_budgets VALUES ('custom-row-id', 202301, 'dining', 1, 0);"
            : ""
        return try await TestDatabaseFixtures.openedDatabase(at: fixtures.makeSQLiteFixture(
            extraSQL: BudgetHistoryFixture.sql(seed: 7, tracking: tracking) + "\n" + customRow
        ))
    }

    @Test(arguments: [false, true])
    func messagesMatchPerPairRowLookups(tracking: Bool) async throws {
        let database = try await database(tracking: tracking)
        let startMonth = tracking ? "2023-01" : "2024-09"
        for (carryover, through) in [(true, "2026-12"), (false, "2026-08")] {
            let actual = try await database.carryoverDraftsForTesting(
                scope: .allExpenses,
                carryover: carryover,
                startMonth: startMonth,
                horizon: .through(month: through)
            )
            var expectedBuilder = LocalFirstSyncMessageBuilder()
            let expected = try await database.perPairCarryoverMessagesForTesting(
                carryover: carryover,
                startMonth: startMonth,
                throughMonth: through,
                builder: &expectedBuilder
            )
            func key(_ message: ActualSyncDecodedMessage) -> String {
                "\(message.dataset)|\(message.row)|\(message.column)|\(message.serializedValue)"
            }
            #expect(actual.map(key) == expected.map(key), "tracking \(tracking) through \(through)")
            #expect(actual.count > 100)
        }
        if tracking {
            let messages = try await database.carryoverDraftsForTesting(
                scope: .allExpenses, carryover: true, startMonth: startMonth, horizon: .through(month: "2026-12")
            )
            #expect(messages.contains { $0.row == "custom-row-id" && $0.column == "carryover" })
            #expect(!messages.contains { $0.row == "202301-dining" })
        }
    }

    @Test func rowLookupsDoNotScaleWithCategoriesTimesMonths() async throws {
        let database = try await database(tracking: false)
        let log = StatementLog()
        try await database.startStatementTraceForTesting(log)
        let messages = try await database.carryoverDraftsForTesting(
            scope: .allExpenses, carryover: true, startMonth: "2024-09", horizon: .through(month: "2026-12")
        )
        try await database.stopStatementTraceForTesting()
        let rowReads = log.count(containing: "FROM \"zero_budgets\"")
        #expect(messages.count >= 5 * 28 && messages.count <= 5 * 28 * 3)
        #expect(rowReads <= 3, "zero_budgets reads \(rowReads)")
    }
}

extension BudgetDatabase {
    /// `BudgetCarryoverSQL`'s drafts, without committing them.
    func carryoverDraftsForTesting(
        scope: BudgetCarryoverSQL.Scope,
        carryover: Bool,
        startMonth: String,
        horizon: BudgetCarryoverSQL.Horizon
    ) throws -> [ActualSyncDecodedMessage] {
        try queue.read { db in
            try BudgetCarryoverSQL.carryoverPlan(
                scope: scope, carryover: carryover, startMonth: startMonth,
                horizon: horizon, in: self, db: db
            ).drafts
        }
    }

    /// The pre-Phase-5 loop: one `budgetRowID` lookup per category and month.
    func perPairCarryoverMessagesForTesting(
        carryover: Bool,
        startMonth: String,
        throughMonth: String,
        builder: inout LocalFirstSyncMessageBuilder
    ) throws -> [ActualSyncDecodedMessage] {
        let startValue = try Self.actualMonthValue(startMonth)
        let throughValue = try Self.actualMonthValue(throughMonth)
        return try queue.read { db in
            let table = try budgetTable(db: db)
            let columns = try requiredColumns(
                table: table.rawValue,
                required: ["month", "category", "carryover"],
                db: db
            )
            let categoryIDs = try TemplateCategorySQL.templateCategoryIDsInBudgetOrder(
                includeIncome: false, includeHidden: true, in: self, db: db
            )
            var messages: [ActualSyncDecodedMessage] = []
            for categoryID in categoryIDs {
                var monthValue = startValue
                while monthValue <= throughValue {
                    let existingRowID = try BudgetRowSQL.budgetRowID(
                        table: table, monthValue: monthValue, categoryID: categoryID,
                        columns: columns,
                        in: self,
                        db: db
                    )
                    let rowID = existingRowID ?? BudgetRowSQL.budgetRowID(monthValue: monthValue, categoryID: categoryID)
                    if existingRowID == nil {
                        messages.append(try builder.makeMessage(
                            dataset: table.rawValue, row: rowID, column: "month", value: .string(String(monthValue))
                        ))
                        messages.append(try builder.makeMessage(
                            dataset: table.rawValue, row: rowID, column: "category", value: .string(categoryID)
                        ))
                    }
                    messages.append(try builder.makeMessage(
                        dataset: table.rawValue, row: rowID, column: "carryover", value: .bool(carryover)
                    ))
                    monthValue = YearMonth.nextUnchecked(packed: monthValue)
                }
            }
            return messages
        }
    }
}
