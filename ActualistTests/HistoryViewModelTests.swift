import Foundation
import Testing
@testable import Actualist

extension LocalFirstActualStoreTests {
    func assignGroceries(
        _ store: LocalFirstActualStore,
        budgeted: Int
    ) async throws {
        _ = try await store.budget.assignCategoryBudgetAndRefresh(expectedMode: nil,
            categoryID: "groceries",
            budgeted: budgeted,
            budgetID: "group-1",
            month: "2026-07"
        ) {}
    }

    @Test func loadedRowsOfferUndoOnlyOnTheNewestAppliedGesture() async throws {
        let bundle = try await makeOpenedWritableStoreBundle()
        let appState = try makeAppState(for: bundle)
        try await assignGroceries(bundle.store, budgeted: 61_000)
        try await assignGroceries(bundle.store, budgeted: 63_000)

        let viewModel = HistoryViewModel()
        await viewModel.load(using: appState)

        #expect(viewModel.loadState == .loaded)
        #expect(viewModel.rows.count == 2)
        #expect(viewModel.rows[0].canUndo)
        #expect(!viewModel.rows[1].canUndo)
        #expect(viewModel.rows[0].title.contains("in Groceries"))
        #expect(viewModel.rows[0].amountText == "+20.00")
        #expect(viewModel.rows[0].visual == .assign)
    }

    @Test func moveRowDescribesFromAndTo() async throws {
        let bundle = try await makeOpenedWritableStoreBundle()
        let appState = try makeAppState(for: bundle)
        _ = try await bundle.store.budget.moveMoneyAndRefresh(expectedMode: nil,
            command: BudgetMoveMoneyCommand(
                fromCategoryID: "groceries",
                toCategoryID: "dining",
                amount: 5_000
            ),
            budgetID: "group-1",
            month: "2026-07"
        ) {}

        let viewModel = HistoryViewModel()
        await viewModel.load(using: appState)

        let row = try #require(viewModel.rows.first)
        #expect(row.title == "Moved 50.00")
        #expect(row.detail.contains("Groceries → Dining"))
        #expect(row.visual == .move)
    }

    @Test func templateRowUsesTheModeName() async throws {
        let bundle = try await makeOpenedWritableStoreBundle()
        let appState = try makeAppState(for: bundle)
        _ = try await bundle.store.budget.applyBudgetTemplateAndRefresh(expectedMode: nil,
            command: .category("utilities"),
            budgetID: "group-1",
            month: "2026-07"
        ) {}

        let viewModel = HistoryViewModel()
        await viewModel.load(using: appState)

        let row = try #require(viewModel.rows.first)
        #expect(row.title == "Applied Templates Overwrite")
        #expect(row.detail.contains("1 category"))
        #expect(row.visual == .template)
    }

    @Test func undoReviewCommitsAndMarksTheRowUndone() async throws {
        let bundle = try await makeOpenedWritableStoreBundle()
        let appState = try makeAppState(for: bundle)
        try await assignGroceries(bundle.store, budgeted: 62_500)

        let viewModel = HistoryViewModel()
        await viewModel.load(using: appState)
        let row = try #require(viewModel.rows.first)

        await viewModel.beginUndo(row, using: appState)
        let review = try #require(viewModel.activeReview)
        #expect(review.isUndoable)
        #expect(review.gestureSummary.contains("625.00"))
        #expect(review.entries.count == 1)
        #expect(review.entries.first?.currentText == "625.00")
        #expect(review.entries.first?.proposedText == "500.00")

        let history = bundle.store.history
        #expect(history.actionLogDiagnosticStats().count == 1)
        let revisionBeforeConfirm = appState.localFirstStore.cacheCoherence.revisions.latest
        #expect(await viewModel.confirmUndo(using: appState))
        #expect(history.actionLogDiagnosticStats().count == 1)
        #expect(appState.localFirstStore.cacheCoherence.revisions.latest == revisionBeforeConfirm + 1)

        #expect(await viewModel.confirmUndo(using: appState) == false)
        #expect(appState.localFirstStore.cacheCoherence.revisions.latest == revisionBeforeConfirm + 1)
        #expect(viewModel.activeReview == nil)
        #expect(viewModel.undoFailureMessage == nil)
        let undoneRow = try #require(viewModel.rows.first)
        #expect(undoneRow.isUndone)
        #expect(!undoneRow.canUndo)
        #expect(undoneRow.detail.contains("Undone"))
        let loaded = try await bundle.store.budgetMonth(budgetID: "group-1", selectedMonth: "2026-07")
        let groceries = try #require(
            loaded.month.categoryGroups.flatMap(\.categories).first { $0.id == "groceries" }
        )
        #expect(groceries.budgeted == 50_000)

        try await assignGroceries(bundle.store, budgeted: 61_000)
        let database = try bundle.store.requireDatabase(for: "group-1")
        let stored = try await ActionLogStorageSQL.actionLogDiagnosticSnapshot(in: database)
        #expect(stored.count == 2)
        #expect(history.actionLogDiagnosticStats().count == stored.count)
        let report = ActualistDiagnosticReportBuilder.make(appState: appState)
        #expect(report.text.contains("History row count: 2"))
        #expect(!report.text.contains(row.id))
    }

    @Test func beginUndoOnABlockedGestureShowsTheReasonWithoutConfirm() async throws {
        let bundle = try await makeOpenedWritableStoreBundle()
        let appState = try makeAppState(for: bundle)
        try await assignGroceries(bundle.store, budgeted: 62_500)

        // A peer-style write that History never grouped.
        let database = try bundle.store.requireDatabase(for: "group-1")
        var builder = LocalFirstSyncMessageBuilder()
        let untracked = try await BudgetAssignmentSQL.assignCategoryBudgetMessages(
            categoryID: "groceries",
            budgeted: 65_000,
            month: "2026-07",
            builder: &builder,
            in: database
        )
        _ = try await database.commitLocalSyncMessagesAndEnqueue(untracked)

        let viewModel = HistoryViewModel()
        await viewModel.load(using: appState)
        let row = try #require(viewModel.rows.first)

        await viewModel.beginUndo(row, using: appState)
        let review = try #require(viewModel.activeReview)
        #expect(!review.isUndoable)
        #expect(review.blockReason?.contains("Undo would overwrite that newer change") == true)
        #expect(review.entries.isEmpty)

        viewModel.cancelUndo()
        let revisionBeforeConfirm = appState.localFirstStore.cacheCoherence.revisions.latest
        #expect(await viewModel.confirmUndo(using: appState) == false)
        #expect(appState.localFirstStore.cacheCoherence.revisions.latest == revisionBeforeConfirm)
        #expect(viewModel.activeReview == nil)
        #expect(viewModel.undoFailureMessage == nil)
    }

    @Test func staleCommitBecomesAnUndoFailureMessageAndWritesNothing() async throws {
        let bundle = try await makeOpenedWritableStoreBundle()
        let appState = try makeAppState(for: bundle)
        try await assignGroceries(bundle.store, budgeted: 62_500)

        let viewModel = HistoryViewModel()
        await viewModel.load(using: appState)
        let row = try #require(viewModel.rows.first)
        await viewModel.beginUndo(row, using: appState)
        #expect(viewModel.activeReview != nil)

        // The cell moves after the review opened; the commit re-checks.
        let database = try bundle.store.requireDatabase(for: "group-1")
        var builder = LocalFirstSyncMessageBuilder()
        let racing = try await BudgetAssignmentSQL.assignCategoryBudgetMessages(
            categoryID: "groceries",
            budgeted: 66_000,
            month: "2026-07",
            builder: &builder,
            in: database
        )
        _ = try await database.commitLocalSyncMessagesAndEnqueue(racing)

        let revisionBeforeConfirm = appState.localFirstStore.cacheCoherence.revisions.latest
        #expect(await viewModel.confirmUndo(using: appState) == false)
        #expect(appState.localFirstStore.cacheCoherence.revisions.latest == revisionBeforeConfirm)

        #expect(viewModel.activeReview == nil)
        #expect(viewModel.undoFailureMessage?.contains("Undo would overwrite that newer change") == true)
        viewModel.dismissUndoFailure()
        #expect(viewModel.undoFailureMessage == nil)
        #expect(viewModel.rows.first?.isUndone == false)
    }

    @Test func conversionRefreshInvalidatesOpenUndoReview() async throws {
        let bundle = try await makeOpenedWritableStoreBundle(additionalFixtureSQL: """
            CREATE TABLE preferences (id TEXT PRIMARY KEY, value TEXT);
            INSERT INTO preferences VALUES ('budgetType', 'envelope');
            """)
        let appState = try makeAppState(for: bundle)
        try await assignGroceries(bundle.store, budgeted: 62_500)

        let viewModel = HistoryViewModel()
        await viewModel.load(using: appState)
        let row = try #require(viewModel.rows.first)
        await viewModel.beginUndo(row, using: appState)
        #expect(viewModel.activeReview != nil)

        let database = try bundle.store.requireDatabase(for: "group-1")
        _ = try await database.applyRemoteSyncMessages([
            ActualSyncDecodedMessage(
                timestamp: "\(SyncTimestamp.wallTimeString(for: Date().addingTimeInterval(60)))-0000-0000000000000001",
                dataset: "preferences", row: "budgetType", column: "value", serializedValue: "S:tracking"
            )
        ])
        await viewModel.load(using: appState)

        #expect(viewModel.activeReview == nil)
        #expect(viewModel.isPreparingUndoForRowID == nil)
        #expect(viewModel.committingActionID == nil)
    }

    @Test func privacyModeRandomizesRowAmountsAndNames() async throws {
        let bundle = try await makeOpenedWritableStoreBundle()
        let appState = try makeAppState(for: bundle)
        try await assignGroceries(bundle.store, budgeted: 62_500)
        appState.updateRandomizedDisplayValuesEnabled(true)

        let viewModel = HistoryViewModel()
        await viewModel.load(using: appState)

        let row = try #require(viewModel.rows.first)
        #expect(!row.title.contains("625.00"))
        #expect(!row.title.contains("Groceries"))
        #expect(row.amountText != "+125.00")
        #expect(row.amountText != nil)
    }

    @Test func privacyModeRandomizesUndoReviewAmountsAndNames() async throws {
        let bundle = try await makeOpenedWritableStoreBundle()
        let appState = try makeAppState(for: bundle)
        try await assignGroceries(bundle.store, budgeted: 62_500)
        appState.updateRandomizedDisplayValuesEnabled(true)

        let viewModel = HistoryViewModel()
        await viewModel.load(using: appState)
        let row = try #require(viewModel.rows.first)
        await viewModel.beginUndo(row, using: appState)
        let review = try #require(viewModel.activeReview)
        #expect(!review.gestureSummary.contains("625.00"))
        #expect(!review.gestureSummary.contains("Groceries"))
        #expect(review.entries.allSatisfy { !$0.currentText.contains("625.00") && !$0.proposedText.contains("500.00") })
        #expect(review.entries.allSatisfy { $0.name != "Groceries" })
    }

    @Test func createTransactionRowDescribesThePayeeAndAmount() async throws {
        let bundle = try await makeOpenedWritableStoreBundle()
        let appState = try makeAppState(for: bundle)
        _ = try await bundle.store.transactions.createTransactionAndRefresh(
            TransactionDraft(
                accountID: "checking",
                date: try makeDate(year: 2026, month: 7, day: 8),
                amountMinorUnits: -450,
                payeeID: "coffee",
                payeeName: "Coffee Shop",
                categoryID: "groceries",
                notes: nil,
                cleared: false,
                isTransfer: false
            ),
            budgetID: "group-1"
        ) {}

        let viewModel = HistoryViewModel()
        await viewModel.load(using: appState)

        let row = try #require(viewModel.rows.first)
        #expect(row.visual == .createTransaction)
        #expect(row.title.contains("Coffee Shop"))
        #expect(row.canUndo)
    }

    @Test func emptyHistoryLoadsEmptyRows() async throws {
        let bundle = try await makeOpenedWritableStoreBundle()
        let appState = try makeAppState(for: bundle)

        let viewModel = HistoryViewModel()
        await viewModel.load(using: appState)

        #expect(viewModel.loadState == .loaded)
        #expect(viewModel.rows.isEmpty)
    }
}
