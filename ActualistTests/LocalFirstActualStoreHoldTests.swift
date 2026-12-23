import Foundation
import GRDB
import Synchronization
import Testing
@testable import Actualist

extension LocalFirstActualStoreTests {
    @Test func manualHoldReplacesTheAutomaticHoldAndMayTakeItsMoney() async throws {
        let url = try makeHoldFixture(extraSQL: """
            INSERT INTO zero_budgets VALUES (202607, 'salary', 0, 1);
            """)
        let database = try await TestDatabaseFixtures.openedDatabase(at: url, localNodeID: "hold-auto")
        let review = try await BudgetHoldSQL.budgetHoldReview(month: "2026-07", in: database)
        #expect(review.isAutomaticHold)
        #expect(review.holdableAmount == review.toBudget + review.automaticHeldAmount)

        var builder = LocalFirstSyncMessageBuilder()
        let messages = try await BudgetHoldSQL.budgetHoldMessages(
            command: .hold(amount: 30_000), review: review, builder: &builder, in: database
        )
        #expect(messages.map(\.column) == ["buffered", "carryover"])
        #expect(messages.first?.serializedValue == "N:30000")
        #expect(messages.last?.serializedValue == "N:0")
        try await apply(.hold(amount: 30_000), review: review, to: database)
        let after = try await BudgetHoldSQL.budgetHoldReview(month: "2026-07", in: database)
        #expect(after.manualHeldAmount == 30_000)
        #expect(after.automaticHeldAmount == 0)
    }

    @Test func holdRefusesNoAvailabilityAndTrackingMode() async throws {
        let unavailableURL = try makeSQLiteFixture(extraSQL: """
            CREATE TABLE zero_budget_months (id TEXT PRIMARY KEY, buffered INTEGER);
            """)
        let unavailable = try await TestDatabaseFixtures.openedDatabase(at: unavailableURL, localNodeID: "hold-none")
        let unavailableReview = try await BudgetHoldSQL.budgetHoldReview(month: "2026-07", in: unavailable)
        #expect(unavailableReview.toBudget < 0)
        await #expect(throws: LocalFirstError.self) {
            var builder = LocalFirstSyncMessageBuilder()
            _ = try await BudgetHoldSQL.budgetHoldMessages(
                command: .hold(amount: 1), review: unavailableReview, builder: &builder, in: unavailable
            )
        }
        #expect(try await unavailable.pendingLocalSyncMessageCount() == 0)
        await #expect(throws: LocalFirstError.self) {
            _ = try await BudgetHoldSQL.budgetHoldReview(month: "2026-7", in: unavailable)
        }
        #expect(try await BudgetHoldSQL.budgetHoldReview(month: "2027-01", in: unavailable).heldAmount == 0)

        let trackingURL = try makeHoldFixture(extraSQL: """
            CREATE TABLE preferences (id TEXT PRIMARY KEY, value TEXT);
            INSERT INTO preferences VALUES ('budgetType', 'tracking');
            CREATE TABLE reflect_budgets (
                id TEXT PRIMARY KEY, month INTEGER, category TEXT,
                amount INTEGER, carryover INTEGER
            );
            """)
        let tracking = try await TestDatabaseFixtures.openedDatabase(at: trackingURL, localNodeID: "hold-tracking")
        await #expect(throws: BudgetModeWriteError.unsupportedAction) {
            _ = try await BudgetHoldSQL.budgetHoldReview(month: "2026-07", in: tracking)
        }
    }

    @Test func templateOrEarlierEditMakesReviewedHoldStaleWithoutPartialWrite() async throws {
        let url = try makeHoldFixture(extraSQL: """
            ALTER TABLE categories ADD COLUMN goal_def TEXT;
            UPDATE categories
            SET goal_def = '[{"directive":"template","type":"simple","monthly":10,"priority":0}]'
            WHERE id = 'groceries';
            """)
        let database = try await TestDatabaseFixtures.openedDatabase(at: url, localNodeID: "hold-stale")
        let review = try await BudgetHoldSQL.budgetHoldReview(month: "2026-07", in: database)
        var holdBuilder = LocalFirstSyncMessageBuilder()
        let holdMessages = try await BudgetHoldSQL.budgetHoldMessages(
            command: .hold(amount: 10_000), review: review, builder: &holdBuilder, in: database
        )

        var templateBuilder = LocalFirstSyncMessageBuilder()
        let template = try await TemplateApplySQL.budgetTemplateApply(
            command: .category("groceries"), month: "2026-07", builder: &templateBuilder,
            in: database
        )
        _ = try await database.commitLocalSyncMessagesAndEnqueue(template.messages)
        let before = try await database.pendingLocalSyncMessageCount()

        await #expect(throws: LocalFirstError.budgetHoldReviewStale) {
            _ = try await database.commitLocalSyncMessagesAndEnqueue(
                holdMessages,
                expectedMode: review.modeIdentity,
                expectedHoldReview: review
            )
        }
        #expect(try await database.pendingLocalSyncMessageCount() == before)
        #expect(try await BudgetHoldSQL.budgetHoldReview(month: "2026-07", in: database).heldAmount == 0)

        let afterTemplateReview = try await BudgetHoldSQL.budgetHoldReview(month: "2026-07", in: database)
        var secondHoldBuilder = LocalFirstSyncMessageBuilder()
        let secondHoldMessages = try await BudgetHoldSQL.budgetHoldMessages(
            command: .hold(amount: 5_000),
            review: afterTemplateReview,
            builder: &secondHoldBuilder,
            in: database
        )
        var earlierEditBuilder = LocalFirstSyncMessageBuilder()
        let earlierEdit = try await BudgetAssignmentSQL.assignCategoryBudgetMessages(
            categoryID: "groceries",
            budgeted: 10_000,
            month: "2026-06",
            builder: &earlierEditBuilder,
            in: database
        )
        _ = try await database.commitLocalSyncMessagesAndEnqueue(earlierEdit)

        await #expect(throws: LocalFirstError.budgetHoldReviewStale) {
            _ = try await database.commitLocalSyncMessagesAndEnqueue(
                secondHoldMessages,
                expectedMode: afterTemplateReview.modeIdentity,
                expectedHoldReview: afterTemplateReview
            )
        }
    }

    @Test func offlineHoldSurvivesDatabaseReopenWithOutbox() async throws {
        let url = try makeHoldFixture()
        let database = try await TestDatabaseFixtures.openedDatabase(at: url, localNodeID: "hold-offline")
        let review = try await BudgetHoldSQL.budgetHoldReview(month: "2026-07", in: database)
        try await apply(.hold(amount: 30_000), review: review, to: database)
        let pendingCount = try await database.pendingLocalSyncMessageCount()

        let reopened = try await TestDatabaseFixtures.openedDatabase(at: url, localNodeID: "hold-offline")
        #expect(try await BudgetHoldSQL.budgetHoldReview(month: "2026-07", in: reopened).heldAmount == 30_000)
        #expect(try await reopened.pendingLocalSyncMessageCount() == pendingCount)
    }

    @Test func holdPreservesNumericMonthRowIdentity() async throws {
        let url = try makeHoldFixture(holdTableSQL: """
            CREATE TABLE zero_budget_months (id INTEGER PRIMARY KEY, buffered INTEGER);
            INSERT INTO zero_budget_months VALUES (202607, 20000);
            """)
        let database = try await TestDatabaseFixtures.openedDatabase(at: url, localNodeID: "hold-numeric-month")

        let review = try await BudgetHoldSQL.budgetHoldReview(month: "2026-07", in: database)
        try await apply(.hold(amount: 10_000), review: review, to: database)

        let holdMessages = try await database.pendingLocalSyncMessages()
            .map(\.message)
            .filter { $0.dataset == "zero_budget_months" }
        #expect(holdMessages.map(\.row) == ["202607"])
        #expect(try await BudgetHoldSQL.budgetHoldReview(month: "2026-07", in: database).manualHeldAmount == 30_000)
        let queue = await database.queue
        let rowCount = try await queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM zero_budget_months")
        }
        #expect(rowCount == 1)
    }

    @Test func holdRejectsDuplicateCanonicalMonthRows() async throws {
        let url = try makeHoldFixture(extraSQL: """
            INSERT INTO zero_budget_months VALUES ('2026-07', 20000);
            INSERT INTO zero_budget_months VALUES ('202607', 20000);
            """)
        let database = try await TestDatabaseFixtures.openedDatabase(at: url, localNodeID: "hold-duplicate-month")
        let review = try await BudgetHoldSQL.budgetHoldReview(month: "2026-07", in: database)

        await #expect(throws: LocalFirstError.invalidLocalWrite("duplicate hold rows for month")) {
            var builder = LocalFirstSyncMessageBuilder()
            _ = try await BudgetHoldSQL.budgetHoldMessages(
                command: .hold(amount: 10_000), review: review, builder: &builder, in: database
            )
        }
        #expect(try await database.pendingLocalSyncMessageCount() == 0)
    }

    @Test func twoSyntheticPeersConvergeAfterHoldAndReset() async throws {
        let firstURL = try makeHoldFixture()
        let secondURL = try makeHoldFixture()
        let first = try await TestDatabaseFixtures.openedDatabase(at: firstURL, localNodeID: "hold-peer-a")
        let second = try await TestDatabaseFixtures.openedDatabase(at: secondURL, localNodeID: "hold-peer-b")

        let firstReview = try await BudgetHoldSQL.budgetHoldReview(month: "2026-07", in: first)
        try await apply(.hold(amount: 45_000), review: firstReview, to: first)
        _ = try await second.applyRemoteSyncMessages(
            try await first.pendingLocalSyncMessages().map(\.message)
        )
        #expect(try await BudgetHoldSQL.budgetHoldReview(month: "2026-07", in: second).heldAmount == 45_000)

        let secondReview = try await BudgetHoldSQL.budgetHoldReview(month: "2026-07", in: second)
        try await apply(.reset, review: secondReview, to: second)
        _ = try await first.applyRemoteSyncMessages(
            try await second.pendingLocalSyncMessages().map(\.message)
        )

        let firstFinal = try await BudgetHoldSQL.budgetHoldReview(month: "2026-07", in: first)
        let secondFinal = try await BudgetHoldSQL.budgetHoldReview(month: "2026-07", in: second)
        #expect(firstFinal.heldAmount == 0)
        #expect(firstFinal.toBudget == secondFinal.toBudget)
        #expect(firstFinal.heldAmount == secondFinal.heldAmount)
    }

    @Test func storeHoldUsesReviewedCommitReloadAndBudgetGuard() async throws {
        let bundle = try await makeOpenedWritableStoreBundle(additionalFixtureSQL: """
            CREATE TABLE zero_budget_months (id TEXT PRIMARY KEY, buffered INTEGER);
            INSERT INTO category_groups VALUES ('income-group', 'Income', 1, 0, 0, 10);
            INSERT INTO categories (id, name, cat_group, is_income, hidden, tombstone, sort_order, goal_def)
                VALUES ('salary', 'Salary', 'income-group', 1, 0, 0, 1, NULL);
            INSERT INTO category_mapping VALUES ('salary', 'salary');
            INSERT INTO transactions
                (id, acct, date, amount, category, tombstone, parent_id, is_parent,
                 description, notes, cleared, transferred_id, isChild)
                VALUES ('salary-jul', 'checking', 20260701, 200000, 'salary', 0, NULL, 0,
                        NULL, NULL, 0, NULL, 0);
            """)
        let store = bundle.store
        let retained = try await store.holds.budgetHoldReview(budgetID: "group-1", month: "2026-07")
        try await reopenSameBudget(bundle)
        await #expect(throws: LocalFirstError.budgetHoldReviewStale) {
            _ = try await store.holds.applyBudgetHoldAndRefresh(
                command: .hold(amount: 25_000), review: retained, budgetID: "group-1"
            )
        }
        #expect(try await store.pendingLocalSyncMessageCount(budgetID: "group-1") == 0)
        let review = try await store.holds.budgetHoldReview(budgetID: "group-1", month: "2026-07")
        #expect(review.revision == retained.revision)
        let loaded = try #require(await store.holds.applyBudgetHoldAndRefresh(
            command: .hold(amount: 25_000), review: review, budgetID: "group-1"
        ))
        #expect(loaded.month.forNextMonth == 25_000)
        #expect(loaded.month.toBudget == review.toBudget - 25_000)
        await #expect(throws: LocalFirstError.budgetNotOpened) {
            _ = try await store.holds.budgetHoldReview(budgetID: "another-budget", month: "2026-07")
        }
    }

    @Test func cancellationDuringCommitStillReturnsReloadedOwnedSession() async throws {
        let bundle = try await makeOpenedWritableStoreBundle(additionalFixtureSQL: """
            CREATE TABLE zero_budget_months (id TEXT PRIMARY KEY, buffered INTEGER);
            INSERT INTO category_groups VALUES ('income-group', 'Income', 1, 0, 0, 10);
            INSERT INTO categories (id, name, cat_group, is_income, hidden, tombstone, sort_order, goal_def)
                VALUES ('salary', 'Salary', 'income-group', 1, 0, 0, 1, NULL);
            INSERT INTO category_mapping VALUES ('salary', 'salary');
            INSERT INTO transactions
                (id, acct, date, amount, category, tombstone, parent_id, is_parent,
                 description, notes, cleared, transferred_id, isChild)
                VALUES ('salary-jul', 'checking', 20260701, 200000, 'salary', 0, NULL, 0,
                        NULL, NULL, 0, NULL, 0);
            """)
        let cancelOperation = Mutex<(@Sendable () -> Void)?>(nil)
        let didCancel = Mutex(false)
        let database = try await TestDatabaseFixtures.openedDatabase(
            at: bundle.fileManager.databaseURL(fileID: "file-1"),
            localNodeID: "hold-cancel",
            beforeBudgetDataMutation: {
                let cancel = cancelOperation.withLock { $0 }
                guard let cancel else { return }
                didCancel.withLock { $0 = true }
                cancel()
            }
        )
        bundle.store.installTestSession(database: database, budgetID: try #require(bundle.store.openedBudgetID))
        // A write refreshes the month already on screen, so load and select it as the Budget screen does.
        _ = try await bundle.store.budgetMonth(budgetID: "group-1", selectedMonth: "2026-07")
        let review = try await bundle.store.holds.budgetHoldReview(budgetID: "group-1", month: "2026-07")

        let operation = Task { @MainActor in
            try await bundle.store.holds.applyBudgetHoldAndRefresh(
                command: .hold(amount: 25_000), review: review, budgetID: "group-1"
            )
        }
        cancelOperation.withLock { cancel in
            cancel = { operation.cancel() }
        }
        let loaded = try #require(await operation.value)

        #expect(didCancel.withLock { $0 })
        #expect(loaded.month.forNextMonth == 25_000)
        #expect(loaded.month.toBudget == review.toBudget - 25_000)
        // The screen's month matches what the write returned; only `changeRevision` bookkeeping differs.
        let cached = try #require(bundle.store.cachedBudgetMonth(budgetID: "group-1"))
        #expect(cached.selectedMonth == "2026-07")
        #expect(cached.month == loaded.month)
        #expect(cached.alerts == loaded.alerts)
        #expect(try await BudgetHoldSQL.budgetHoldReview(month: "2026-07", in: database).heldAmount == 25_000)
    }

    private func apply(
        _ command: BudgetHoldCommand,
        review: BudgetHoldReview,
        to database: BudgetDatabase
    ) async throws {
        var builder = LocalFirstSyncMessageBuilder()
        let messages = try await BudgetHoldSQL.budgetHoldMessages(
            command: command,
            review: review,
            builder: &builder,
            in: database
        )
        _ = try await database.commitLocalSyncMessagesAndEnqueue(
            messages,
            expectedMode: review.modeIdentity,
            expectedHoldReview: review
        )
    }

    private func makeHoldFixture(
        holdTableSQL: String = "CREATE TABLE zero_budget_months (id TEXT PRIMARY KEY, buffered INTEGER);",
        extraSQL: String = "",
        incomeAmount: Int = 200_000
    ) throws -> URL {
        try makeSQLiteFixture(extraSQL: """
            \(holdTableSQL)
            INSERT INTO category_groups VALUES ('income-group', 'Income', 1, 0, 0, 10);
            INSERT INTO categories VALUES ('salary', 'Salary', 'income-group', 1, 0, 0, 1);
            INSERT INTO category_mapping VALUES ('salary', 'salary');
            INSERT INTO transactions VALUES (
                'salary-jul', 'checking', 20260701, \(incomeAmount), 'salary', 0, NULL, 0
            );
            \(extraSQL)
            """)
    }
}
