import Foundation
import GRDB
import Testing
@testable import Actualist

/// A rollover toggle writes through the last month Actual would load: a year past the current month, or
/// three months past the latest allocation when that is later, at most five years ahead.
@Suite("Category carryover horizon")
@MainActor
struct CategoryCarryoverHorizonTests {
    private let fixtures = LocalFirstActualStoreTests()

    /// No allocations, a hidden and a deleted category beside `groceries`, and an empty tracking table.
    private func database(_ extraSQL: String) async throws -> BudgetDatabase {
        try await TestDatabaseFixtures.openedDatabase(at: fixtures.makeSQLiteFixture(extraSQL: """
            DELETE FROM zero_budgets;
            INSERT INTO categories VALUES ('archived', 'Archived', 'group', 0, 1, 0, 2);
            INSERT INTO categories VALUES ('removed', 'Removed', 'group', 0, 0, 1, 3);
            CREATE TABLE reflect_budgets (id TEXT PRIMARY KEY, month INTEGER, category TEXT, amount INTEGER, carryover INTEGER);
            CREATE TABLE preferences (id TEXT PRIMARY KEY, value TEXT);
            \(extraSQL)
            """), localNodeID: "node1")
    }

    private func plannedRows(
        _ database: BudgetDatabase, currentMonth: String = "2026-10", startMonth: String = "2026-10"
    ) async throws -> [String] {
        try await database.carryoverDraftsForTesting(
            scope: .category("groceries"), carryover: true, startMonth: startMonth,
            horizon: .planned(currentMonth: currentMonth)
        )
        .filter { $0.column == "carryover" }
        .map(\.row)
    }

    @Test(arguments: [
        ("", 202710),
        ("INSERT INTO zero_budgets VALUES (202805, 'groceries', 100, 0);", 202808),
        ("INSERT INTO zero_budgets VALUES (202706, 'groceries', 100, 0);", 202710),
        ("INSERT INTO zero_budgets VALUES (202805, 'archived', -100, 0);", 202808),
        ("INSERT INTO zero_budgets VALUES (203203, 'groceries', 100, 0);", 203110),
        ("INSERT INTO zero_budgets VALUES (202901, 'groceries', 0, 1);", 202710),
        ("INSERT INTO zero_budgets VALUES (202901, 'groceries', NULL, 1);", 202710),
        ("INSERT INTO zero_budgets VALUES (202901, 'removed', 100, 0);", 202710),
        ("INSERT INTO zero_budgets VALUES (202901, 'missing', 100, 0);", 202710),
        ("INSERT INTO reflect_budgets VALUES ('202901-groceries', 202901, 'groceries', 100, 0);", 202710),
        ("INSERT INTO transactions VALUES ('later', 'checking', 20290105, -1, 'groceries', 0, NULL, 0);", 202710),
        ("""
            INSERT INTO preferences VALUES ('budgetType', 'tracking');
            INSERT INTO reflect_budgets VALUES ('202805-groceries', 202805, 'groceries', 100, 0);
            INSERT INTO zero_budgets VALUES (202905, 'groceries', 100, 0);
            """, 202808),
    ])
    func plannedHorizonFollowsStoredAllocations(allocationSQL: String, lastMonth: Int) async throws {
        let rows = try await plannedRows(database(allocationSQL))
        #expect(rows.first == "202610-groceries")
        #expect(rows.last == "\(lastMonth)-groceries")
    }

    @Test func bothScopesStoreThePlannedMonths() async throws {
        let database = try await database("""
            INSERT INTO category_groups VALUES ('income-group', 'Income', 1, 0, 0, 2);
            INSERT INTO categories VALUES ('salary', 'Salary', 'income-group', 1, 0, 0, 1);
            INSERT INTO zero_budgets VALUES (202805, 'groceries', 100, 0);
            """)
        let queue = await database.queue
        func rolledOver() async throws -> [String] {
            try await queue.read { db in
                try String.fetchAll(db, sql: """
                    SELECT category || ' ' || MIN(month) || '-' || MAX(month) || ' ' || COUNT(*)
                    FROM zero_budgets WHERE carryover = 1 GROUP BY category ORDER BY category
                    """)
            }
        }
        func toggle(_ scope: BudgetCarryoverSQL.Scope) async throws {
            _ = try await database.commitUserActionPlan(source: .ui) { database, db in
                try BudgetCarryoverSQL.carryoverPlan(
                    scope: scope, carryover: true, startMonth: "2026-10",
                    horizon: .planned(currentMonth: "2026-10"), in: database, db: db
                )
            }
        }

        try await toggle(.category("groceries"))
        #expect(try await rolledOver() == ["groceries 202610-202808 23"])
        try await toggle(.allExpenses)
        #expect(try await rolledOver() == ["archived 202610-202808 23", "groceries 202610-202808 23"])

        var builder = LocalFirstSyncMessageBuilder()
        let clearedAllocation = try await BudgetAssignmentSQL.assignCategoryBudgetMessages(
            categoryID: "groceries", budgeted: 0, month: "2028-05", builder: &builder, in: database
        )
        _ = try await database.commitLocalSyncMessagesAndEnqueue(clearedAllocation)

        #expect(try await plannedRows(database).last == "202710-groceries")
    }

    @Test func startMonthPastTheHorizonIsKept() async throws {
        let database = try await database("")
        #expect(try await plannedRows(database, startMonth: "2029-03") == ["202903-groceries"])
        #expect(try await plannedRows(database, currentMonth: "2026-12", startMonth: "2027-11").last == "202712-groceries")
        await #expect(throws: LocalFirstError.self) {
            _ = try await plannedRows(database, startMonth: "1900-01")
        }
    }
}
