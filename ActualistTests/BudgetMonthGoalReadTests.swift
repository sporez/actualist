import Foundation
import GRDB
import Testing
@testable import Actualist

/// The Budget month read carries each category's stored template goal for that
/// month, through the store's cached month, in both budget types.
@MainActor
struct BudgetMonthGoalReadTests {
    private static let envelopeGoals = """
        ALTER TABLE zero_budgets ADD COLUMN goal INTEGER;
        ALTER TABLE zero_budgets ADD COLUMN long_goal INTEGER;
        UPDATE zero_budgets SET goal = 70000 WHERE month = 202607 AND category = 'groceries';
        UPDATE zero_budgets SET goal = 150000, long_goal = 1 WHERE month = 202607 AND category = 'utilities';
        INSERT INTO categories (id, name, cat_group, is_income, hidden, tombstone, sort_order)
            VALUES ('retired', 'Retired', 'group', 0, 0, 1, 9);
        INSERT INTO zero_budgets VALUES (202607, 'retired', 0, 0, 9000, NULL);
        """

    private func category(_ month: BudgetMonth, _ id: String) -> BudgetMonthCategory? {
        month.categoryGroups.flatMap(\.categories).first { $0.id == id }
    }

    @Test func envelopeMonthCarriesTheStoredGoalOfThatMonthOnly() async throws {
        let bundle = try await LocalFirstActualStoreTests().makeOpenedWritableStoreBundle(additionalFixtureSQL: Self.envelopeGoals)
        let july = try await bundle.store.budgetMonth(budgetID: "group-1", selectedMonth: "2026-07").month
        #expect(category(july, "groceries")?.goal == BudgetCategoryGoal(amount: 70000, isLongGoal: false))
        #expect(category(july, "utilities")?.goal == BudgetCategoryGoal(amount: 150000, isLongGoal: true))
        #expect(category(july, "subscriptions")?.goal == nil)
        #expect(category(july, "retired") == nil)
        // Goals are per month and never copied forward.
        let august = try await bundle.store.budgetMonth(budgetID: "group-1", selectedMonth: "2026-08").month
        #expect(august.categoryGroups.flatMap(\.categories).allSatisfy { $0.goal == nil })
    }

    @Test func budgetingAnAmountKeepsTheStoredGoal() async throws {
        let bundle = try await LocalFirstActualStoreTests().makeOpenedWritableStoreBundle(additionalFixtureSQL: Self.envelopeGoals)
        let loaded = try #require(try await bundle.store.budget.assignCategoryBudgetAndRefresh(
            categoryID: "groceries", budgeted: 12_000, budgetID: "group-1", month: "2026-07"
        ) {})
        #expect(category(loaded.month, "groceries")?.budgeted == 12_000)
        #expect(category(loaded.month, "groceries")?.goal == BudgetCategoryGoal(amount: 70000, isLongGoal: false))
        let queue = try DatabaseQueue(path: bundle.fileManager.databaseURL(fileID: "file-1").path)
        let stored = try await queue.read { db -> [Int?] in
            let row = try Row.fetchOne(db, sql: "SELECT goal, long_goal FROM zero_budgets WHERE month = 202607 AND category = 'groceries'")
            return [row?["goal"] as Int?, row?["long_goal"] as Int?]
        }
        #expect(stored == [70000, nil])
    }

    @Test func trackingMonthCarriesTheStoredGoal() async throws {
        let bundle = try await LocalFirstActualStoreTests().makeOpenedWritableStoreBundle(additionalFixtureSQL: """
            CREATE TABLE preferences (id TEXT PRIMARY KEY, value TEXT);
            INSERT INTO preferences VALUES ('budgetType', 'tracking');
            CREATE TABLE reflect_budgets (id TEXT PRIMARY KEY, month INTEGER, category TEXT, amount INTEGER,
                carryover INTEGER, goal INTEGER, long_goal INTEGER);
            INSERT INTO reflect_budgets VALUES ('202607-groceries', 202607, 'groceries', 500, 0, 800, NULL);
            INSERT INTO category_groups VALUES ('income', 'Income', 1, 0, 0, 2);
            INSERT INTO categories (id, name, cat_group, is_income, hidden, tombstone, sort_order) VALUES ('salary', 'Salary', 'income', 1, 0, 0, 1);
            INSERT INTO category_mapping VALUES ('salary', 'salary');
            INSERT INTO reflect_budgets VALUES ('202607-salary', 202607, 'salary', 1000, 0, 1000, NULL);
            """)
        let loaded = try await bundle.store.budgetMonth(budgetID: "group-1", selectedMonth: "2026-07")
        #expect(loaded.isTrackingBudget)
        #expect(category(loaded.month, "groceries")?.goal == BudgetCategoryGoal(amount: 800, isLongGoal: false))
        #expect(category(loaded.month, "salary")?.goal == BudgetCategoryGoal(amount: 1000, isLongGoal: false))
    }

    @Test func aMonthDecodedWithoutGoalsHasNone() throws {
        let category = BudgetMonthCategory(
            id: "a", name: "A", isIncome: false, hidden: false, groupID: "g",
            budgeted: 1, spent: 0, balance: 1, carryover: false,
            goal: BudgetCategoryGoal(amount: 5, isLongGoal: true)
        )
        let data = try JSONEncoder().encode(category)
        #expect(try JSONDecoder().decode(BudgetMonthCategory.self, from: data) == category)
        var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object.removeValue(forKey: "goal")
        let legacy = try JSONDecoder().decode(BudgetMonthCategory.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(legacy.goal == nil)
    }
}
