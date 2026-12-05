import Foundation
import GRDB
import Testing
@testable import Actualist

/// `BudgetCategoryGoalSQL` reads the stored `goal` and `long_goal` cells that the
/// month read, the template preview and the template undo share.
struct BudgetCategoryGoalSQLTests {
    private func makeDatabase(_ sql: String) async throws -> BudgetDatabase {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "ActualistCategoryGoals-\(UUID().uuidString).sqlite")
        let queue = try DatabaseQueue(path: url.path)
        try await queue.write { db in try db.execute(sql: sql) }
        return try await TestDatabaseFixtures.openedDatabase(at: url)
    }

    private func cells(_ database: isolated BudgetDatabase, month: String) throws -> [String: BudgetGoalCells] {
        try database.queue.read { db in try BudgetCategoryGoalSQL.goalCells(month: month, in: database, db: db) }
    }

    private func goals(_ database: isolated BudgetDatabase, month: String) throws -> [String: BudgetCategoryGoal] {
        try database.queue.read { db in try BudgetCategoryGoalSQL.goals(month: month, in: database, db: db) }
    }

    private static func budgetTable(_ name: String) -> String {
        "CREATE TABLE \(name) (id TEXT PRIMARY KEY, month INTEGER, category TEXT, amount INTEGER, carryover INTEGER, goal INTEGER, long_goal INTEGER);"
    }

    @Test(arguments: ["envelope", "tracking"])
    func readsTheActiveBudgetTable(budgetType: String) async throws {
        let database = try await makeDatabase("""
            CREATE TABLE preferences (id TEXT PRIMARY KEY, value TEXT);
            INSERT INTO preferences VALUES ('budgetType', '\(budgetType)');
            \(Self.budgetTable("zero_budgets"))
            \(Self.budgetTable("reflect_budgets"))
            INSERT INTO zero_budgets VALUES ('202607-a', 202607, 'a', 0, 0, 1000, NULL);
            INSERT INTO reflect_budgets VALUES ('202607-a', 202607, 'a', 0, 0, 2000, 1);
            """)
        let expected = budgetType == "tracking"
            ? BudgetGoalCells(goal: 2000, longGoal: 1)
            : BudgetGoalCells(goal: 1000, longGoal: nil)
        #expect(try await cells(database, month: "2026-07") == ["a": expected])
    }

    @Test func keepsEveryCellAndReadsOnlyTheAskedMonth() async throws {
        let database = try await makeDatabase("""
            \(Self.budgetTable("zero_budgets"))
            INSERT INTO zero_budgets VALUES ('202607-template', 202607, 'template', 0, 0, 5000, NULL);
            INSERT INTO zero_budgets VALUES ('202607-long', 202607, 'long', 0, 0, 150000, 1);
            INSERT INTO zero_budgets VALUES ('202607-cleanup', 202607, 'cleanup', 0, 0, 4000, 0);
            INSERT INTO zero_budgets VALUES ('202607-empty', 202607, 'empty', 0, 0, NULL, NULL);
            INSERT INTO zero_budgets VALUES ('202608-template', 202608, 'template', 0, 0, 9000, NULL);
            """)
        #expect(try await cells(database, month: "2026-07") == [
            "template": BudgetGoalCells(goal: 5000, longGoal: nil),
            "long": BudgetGoalCells(goal: 150000, longGoal: 1),
            "cleanup": BudgetGoalCells(goal: 4000, longGoal: 0),
            "empty": .empty,
        ])
        // A row with no goal, and a category with no row, have none.
        #expect(try await goals(database, month: "2026-07") == [
            "template": BudgetCategoryGoal(amount: 5000, isLongGoal: false),
            "long": BudgetCategoryGoal(amount: 150000, isLongGoal: true),
            "cleanup": BudgetCategoryGoal(amount: 4000, isLongGoal: false),
        ])
        #expect(try await goals(database, month: "2026-08") == ["template": BudgetCategoryGoal(amount: 9000, isLongGoal: false)])
        #expect(try await cells(database, month: "2026-09").isEmpty)
    }

    @Test func toleratesMissingColumnsAndOddCells() async throws {
        let noLongGoal = try await makeDatabase("""
            CREATE TABLE zero_budgets (month INTEGER, category TEXT, amount INTEGER, carryover INTEGER, goal INTEGER);
            INSERT INTO zero_budgets VALUES (202607, 'a', 0, 0, 3000);
            """)
        #expect(try await cells(noLongGoal, month: "2026-07") == ["a": BudgetGoalCells(goal: 3000, longGoal: nil)])

        let noGoal = try await makeDatabase("""
            CREATE TABLE zero_budgets (month INTEGER, category TEXT, amount INTEGER, carryover INTEGER);
            INSERT INTO zero_budgets VALUES (202607, 'a', 0, 0);
            """)
        #expect(try await cells(noGoal, month: "2026-07").isEmpty)

        // Text that is a whole number reads as it; other text and blobs are no goal, not a trap.
        let odd = try await makeDatabase("""
            CREATE TABLE zero_budgets (month INTEGER, category TEXT, amount INTEGER, carryover INTEGER, goal, long_goal);
            INSERT INTO zero_budgets VALUES (202607, 'text', 0, 0, '5000', '1');
            INSERT INTO zero_budgets VALUES (202607, 'word', 0, 0, 'abc', NULL);
            INSERT INTO zero_budgets VALUES (202607, 'real', 0, 0, 2500.0, NULL);
            INSERT INTO zero_budgets VALUES (202607, 'blob', 0, 0, X'01', NULL);
            """)
        #expect(try await goals(odd, month: "2026-07") == [
            "text": BudgetCategoryGoal(amount: 5000, isLongGoal: true),
            "real": BudgetCategoryGoal(amount: 2500, isLongGoal: false),
        ])
    }

    @Test func firstRowForACategoryDecides() async throws {
        let database = try await makeDatabase("""
            CREATE TABLE zero_budgets (month INTEGER, category TEXT, amount INTEGER, carryover INTEGER, goal INTEGER, long_goal INTEGER);
            INSERT INTO zero_budgets VALUES (202607, 'a', 0, 0, 1000, NULL);
            INSERT INTO zero_budgets VALUES (202607, 'a', 0, 0, 2000, NULL);
            """)
        #expect(try await cells(database, month: "2026-07") == ["a": BudgetGoalCells(goal: 1000, longGoal: nil)])
    }
}
