import Foundation
import GRDB
import Testing
@testable import Actualist

/// Undoing Apply Templates writes back every budget-row cell the apply wrote,
/// goals included, as Actual's undo does. The undo oracle replays the same
/// rule against Actual (`UndoOracleReplayTests`); these pin Actualist's own
/// edges: the changed-cell guard, rows the apply created, goal-only changes
/// and orphan clears inside an apply, and records written before cells existed.
@MainActor
struct TemplateActionUndoTests {
    private static let budgetID = "group-1"
    /// Groceries has a 700 template and 500 budgeted with a stored goal of 12.34; Misc has a stored
    /// goal and no template.
    private static let goalFixture = """
        ALTER TABLE zero_budgets ADD COLUMN goal INTEGER;
        ALTER TABLE zero_budgets ADD COLUMN long_goal INTEGER;
        UPDATE zero_budgets SET goal = 1234 WHERE month = 202607 AND category = 'groceries';
        INSERT INTO categories (id, name, cat_group, is_income, hidden, tombstone, sort_order)
            VALUES ('misc', 'Misc', 'group', 0, 0, 0, 8);
        INSERT INTO category_mapping VALUES ('misc', 'misc');
        INSERT INTO zero_budgets VALUES (202607, 'misc', 0, 0, 5000, NULL);
        """

    private struct Fixture {
        let bundle: LocalFirstActualStoreTests.OpenedWritableStoreBundle
        let queue: DatabaseQueue
        var store: LocalFirstActualStore { bundle.store }
    }

    private func makeFixture(extraSQL: String = "") async throws -> Fixture {
        let bundle = try await LocalFirstActualStoreTests().makeOpenedWritableStoreBundle(
            additionalFixtureSQL: Self.goalFixture + extraSQL
        )
        let queue = try DatabaseQueue(path: bundle.fileManager.databaseURL(fileID: "file-1").path)
        return Fixture(bundle: bundle, queue: queue)
    }

    private func apply(
        _ fixture: Fixture,
        _ categoryIDs: [String],
        mode: BudgetTemplateApplicationMode = .overwrite,
        month: String = "2026-07"
    ) async throws {
        _ = try await fixture.store.budget.applyBudgetTemplateAndRefresh(
            command: BudgetTemplateCommand(mode: mode, categoryIDs: categoryIDs),
            budgetID: Self.budgetID,
            month: month
        ) {}
    }

    private func newestRecord(_ fixture: Fixture) async throws -> BudgetActionRecord {
        try #require(try await fixture.store.history.recentBudgetActions(budgetID: Self.budgetID).first)
    }

    /// amount, goal, long_goal of one row; nil when there is no row.
    private func row(_ fixture: Fixture, _ category: String, month: Int = 202607) async throws -> [Int?]? {
        try await fixture.queue.read { db -> [Int?]? in
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT amount, goal, long_goal FROM zero_budgets WHERE month = ? AND category = ?",
                arguments: [month, category]
            ) else { return nil }
            return [row["amount"] as Int?, row["goal"] as Int?, row["long_goal"] as Int?]
        }
    }

    @Test func undoRestoresTheAmountAndTheGoalBefore() async throws {
        let fixture = try await makeFixture()
        try await apply(fixture, ["groceries"])
        #expect(try await row(fixture, "groceries") == [70_000, 70_000, nil])
        let record = try await newestRecord(fixture)
        guard case .template(let inverse) = record.inverse else { Issue.record("not a template record"); return }
        #expect(inverse.cells == [BudgetTemplateCellFact(
            categoryID: "groceries",
            amount: BudgetCellChange(before: 50_000, after: 70_000),
            goal: BudgetCellChange(before: BudgetGoalCells(goal: 1234, longGoal: nil), after: BudgetGoalCells(goal: 70_000, longGoal: nil))
        )])
        // The History summary keeps only the amount changes.
        guard case .template(let summary) = record.summary else { Issue.record("not a template summary"); return }
        #expect(summary.cells == nil)

        let preview = try await fixture.store.history.budgetActionUndoPreview(actionID: record.id, budgetID: Self.budgetID)
        #expect(preview.block == nil)
        #expect(preview.entries == [BudgetActionUndoPreview.Entry(categoryID: "groceries", current: 70_000, proposed: 50_000)])
        try await fixture.store.history.undoBudgetActionAndRefresh(actionID: record.id, budgetID: Self.budgetID)
        #expect(try await row(fixture, "groceries") == [50_000, 1234, nil])
        let month = try await fixture.store.budgetMonth(budgetID: Self.budgetID, selectedMonth: "2026-07").month
        let groceries = month.categoryGroups.flatMap(\.categories).first { $0.id == "groceries" }
        #expect(groceries?.goal == BudgetCategoryGoal(amount: 1234, isLongGoal: false))
    }

    @Test func undoClearsTheGoalOfARowTheApplyCreated() async throws {
        let fixture = try await makeFixture()
        #expect(try await row(fixture, "utilities", month: 202608) == nil)
        try await apply(fixture, ["utilities"], month: "2026-08")
        #expect(try await row(fixture, "utilities", month: 202608) == [30_000, 30_000, nil])
        try await fixture.store.history.undoBudgetActionAndRefresh(
            actionID: try await newestRecord(fixture).id, budgetID: Self.budgetID
        )
        #expect(try await row(fixture, "utilities", month: 202608) == [0, nil, nil])
    }

    /// Groceries is already budgeted at its template amount, so only its goal changes; Misc's goal is
    /// cleared as an orphan. Utilities' amount change is what gets the apply recorded.
    @Test func undoRestoresGoalOnlyChangesAndOrphanClearsInsideTheApply() async throws {
        let fixture = try await makeFixture(extraSQL: """
            UPDATE zero_budgets SET amount = 70000, goal = NULL WHERE month = 202607 AND category = 'groceries';
            """)
        try await apply(fixture, ["groceries", "utilities", "misc"])
        #expect(try await row(fixture, "groceries") == [70_000, 70_000, nil])
        #expect(try await row(fixture, "misc") == [0, nil, nil])
        let record = try await newestRecord(fixture)
        guard case .template(let summary) = record.summary else { Issue.record("not a template summary"); return }
        #expect(summary.entries.map(\.categoryID) == ["utilities"])

        try await fixture.store.history.undoBudgetActionAndRefresh(actionID: record.id, budgetID: Self.budgetID)
        #expect(try await row(fixture, "groceries") == [70_000, nil, nil])
        #expect(try await row(fixture, "utilities") == [0, nil, nil])
        #expect(try await row(fixture, "misc") == [0, 5000, nil])
    }

    // MARK: Applies that move no money

    /// Groceries is already budgeted at its template amount, so the apply changes only its goal. It is
    /// recorded with no amount changes, and its undo puts the goal back.
    @Test func aGoalOnlyOverwriteIsRecordedAndUndone() async throws {
        let fixture = try await makeFixture(extraSQL: """
            UPDATE zero_budgets SET amount = 70000, goal = NULL WHERE month = 202607 AND category = 'groceries';
            """)
        try await apply(fixture, ["groceries"])
        #expect(try await row(fixture, "groceries") == [70_000, 70_000, nil])
        let record = try await newestRecord(fixture)
        guard case .template(let summary) = record.summary else { Issue.record("not a template summary"); return }
        #expect(summary.entries.isEmpty)
        #expect(record.affectedCategoryIDs.isEmpty)
        let preview = try await fixture.store.history.budgetActionUndoPreview(actionID: record.id, budgetID: Self.budgetID)
        #expect(preview.block == nil)
        #expect(preview.entries.isEmpty)

        let viewModel = HistoryViewModel()
        await viewModel.load(using: try LocalFirstActualStoreTests().makeAppState(for: fixture.bundle))
        let historyRow = try #require(viewModel.rows.first)
        #expect(historyRow.title == "Applied Templates Overwrite")
        #expect(historyRow.detail.contains("Goals only"))

        try await fixture.store.history.undoBudgetActionAndRefresh(actionID: record.id, budgetID: Self.budgetID)
        #expect(try await row(fixture, "groceries") == [70_000, nil, nil])
    }

    /// Every templated category is already budgeted, so a whole-month Fill Empty only clears Misc's
    /// orphan goal.
    @Test func aFillEmptyThatOnlyClearsAnOrphanGoalIsRecordedAndUndone() async throws {
        let fixture = try await makeFixture(extraSQL: """
            UPDATE categories SET goal_def = NULL WHERE id IN ('dining', 'subscriptions', 'copycat');
            UPDATE zero_budgets SET amount = 30000 WHERE month = 202607 AND category = 'utilities';
            """)
        try await apply(fixture, [], mode: .fillEmpty)
        #expect(try await row(fixture, "misc") == [0, nil, nil])
        let record = try await newestRecord(fixture)
        guard case .template(let summary) = record.summary else { Issue.record("not a template summary"); return }
        #expect(summary.mode == .fillEmpty)
        #expect(summary.entries.isEmpty)
        try await fixture.store.history.undoBudgetActionAndRefresh(actionID: record.id, budgetID: Self.budgetID)
        #expect(try await row(fixture, "misc") == [0, 5000, nil])
        #expect(try await row(fixture, "groceries") == [50_000, 1234, nil])
    }

    @Test func anApplyThatChangesNothingStoredIsNotRecorded() async throws {
        let fixture = try await makeFixture()
        try await apply(fixture, ["groceries"])
        let first = try await newestRecord(fixture)
        try await apply(fixture, ["groceries"])
        let records = try await fixture.store.history.recentBudgetActions(budgetID: Self.budgetID)
        #expect(records.map(\.id) == [first.id])
    }

    @Test func aGoalChangedAfterTheApplyBlocksTheUndo() async throws {
        let fixture = try await makeFixture()
        try await apply(fixture, ["groceries"])
        try await fixture.queue.write { db in
            try db.execute(sql: "UPDATE zero_budgets SET goal = 99 WHERE month = 202607 AND category = 'groceries'")
        }
        let preview = try await fixture.store.history.budgetActionUndoPreview(
            actionID: try await newestRecord(fixture).id, budgetID: Self.budgetID
        )
        #expect(preview.block == .changedSinceApplied)
    }

    // MARK: The pure rule

    private func record(_ template: TemplateBudgetAction, affected: [String]) -> BudgetActionRecord {
        BudgetActionRecord(
            id: "action-1", createdAt: Date(timeIntervalSince1970: 1_700_000_000), kind: .template,
            status: .applied, month: template.month, summary: .template(template), inverse: .template(template),
            affectedCategoryIDs: affected, forwardTimestampStart: nil, forwardTimestampEnd: nil, source: .ui,
            modeIdentity: Self.identity
        )
    }

    private static let identity = BudgetModeIdentity(storageID: "db-1", table: .envelope, revision: "r1")
    private static let goal = BudgetGoalCells(goal: 30_000, longGoal: 1)

    /// A cell the apply wrote with the value it already had is written back only while it still holds
    /// it; a later change to it neither blocks the undo nor is overwritten.
    @Test func anUnchangedCellIsRewrittenOnlyWhileItHoldsItsValue() {
        let template = TemplateBudgetAction(month: "2026-07", mode: .overwrite, entries: [], cells: [
            BudgetTemplateCellFact(
                categoryID: "dining",
                amount: BudgetCellChange(before: 10_000, after: 10_000),
                goal: BudgetCellChange(before: .empty, after: Self.goal)
            ),
        ])
        let untouched = BudgetActionUndo.evaluate(
            record: record(template, affected: []), liveBudgeted: [:],
            liveTemplateCells: ["dining": BudgetTemplateLiveCells(amount: 10_000, goal: Self.goal)],
            currentModeIdentity: Self.identity
        )
        #expect(untouched == .clean(.restoreTemplateCells([
            BudgetTemplateCellRestore(categoryID: "dining", amount: 10_000, goal: .empty),
        ])))
        let edited = BudgetActionUndo.evaluate(
            record: record(template, affected: []), liveBudgeted: [:],
            liveTemplateCells: ["dining": BudgetTemplateLiveCells(amount: 12_000, goal: Self.goal)],
            currentModeIdentity: Self.identity
        )
        #expect(edited == .clean(.restoreTemplateCells([
            BudgetTemplateCellRestore(categoryID: "dining", amount: nil, goal: .empty),
        ])))
    }

    @Test func aDeletedCategoryBlocksOnlyWhenTheApplyChangedIt() {
        let unchanged = BudgetTemplateCellFact(
            categoryID: "gone", amount: BudgetCellChange(before: 0, after: 0), goal: BudgetCellChange(before: .empty, after: .empty)
        )
        let changed = BudgetTemplateCellFact(categoryID: "gone", amount: BudgetCellChange(before: 0, after: 500), goal: nil)
        for (fact, expected) in [(unchanged, BudgetActionUndoEvaluation.clean(.restoreTemplateCells([]))), (changed, .blocked(.categoryMissing))] {
            let template = TemplateBudgetAction(month: "2026-07", mode: .overwrite, entries: [], cells: [fact])
            #expect(BudgetActionUndo.evaluate(
                record: record(template, affected: []), liveBudgeted: [:],
                liveTemplateCells: ["gone": nil], currentModeIdentity: Self.identity
            ) == expected)
        }
    }

    /// Records written before the apply kept its cells decode without them and undo the amounts only.
    @Test func aRecordWithoutCellsUndoesTheAmountsOnly() throws {
        let legacy = TemplateBudgetAction(
            month: "2026-07", mode: .overwrite,
            entries: [BudgetTemplateAssignmentFact(categoryID: "groceries", before: 50_000, after: 70_000)]
        )
        let encoded = try JSONEncoder().encode(BudgetActionInverse.template(legacy))
        #expect(!String(decoding: encoded, as: UTF8.self).contains("cells"))
        let decoded = try JSONDecoder().decode(BudgetActionInverse.self, from: encoded)
        #expect(decoded == .template(legacy))
        #expect(BudgetActionUndo.evaluate(
            record: record(legacy, affected: ["groceries"]),
            liveBudgeted: ["groceries": 70_000],
            currentModeIdentity: Self.identity
        ) == .clean(.assignments(targets: ["groceries": 50_000])))
    }
}
