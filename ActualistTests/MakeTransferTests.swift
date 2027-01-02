import Foundation
import GRDB
import Testing
@testable import Actualist

/// Make Transfer on two bank rows, through the store and its real database.
@MainActor
struct MakeTransferTests {
    private let fixtures = LocalFirstActualStoreTests()

    private struct Harness {
        let bundle: LocalFirstActualStoreTests.OpenedWritableStoreBundle
        let database: BudgetDatabase
        @MainActor var store: LocalFirstActualStore { bundle.store }

        @MainActor var context: TransactionSelectionContext {
            TransactionSelectionContext(
                budgetID: "group-1", sessionGeneration: store.budgetSessionGeneration,
                scope: .spending, querySignature: TransactionFeedQuery().signature
            )
        }

        /// The two bank rows as a list shows them.
        @MainActor func rows() async throws -> [ActualTransaction] {
            var rows: [ActualTransaction] = []
            for id in try await strings("SELECT id FROM transactions WHERE financial_id IN ('debit', 'credit') ORDER BY financial_id") {
                rows.append(try #require(try await store.transactions.fetchTransaction(budgetID: "group-1", id: id)))
            }
            return rows
        }

        func linkedPairCount() async throws -> String? {
            try await strings("""
                SELECT COUNT(*) FROM transactions a JOIN transactions b ON a.transferred_id = b.id AND b.transferred_id = a.id
                WHERE a.financial_id = 'debit' AND b.financial_id = 'credit'
                """).first
        }

        @MainActor func sync(_ accountIDs: [String]) async throws {
            let run = try await store.bankSyncPlans.downloadBankSyncRun(accountIDs: accountIDs, budgetID: "group-1")
            for initial in run.saveOrder(run.plans) {
                let plan = try await run.reconcile?(initial) ?? initial
                _ = try await store.bankSync.applyBankSyncPlan(plan, budgetID: "group-1")
            }
        }

        @MainActor func review() async throws -> TransactionBatchReview {
            let rows = try await rows()
            return try await store.transactionCommands.reviewTransactionBatch(
                context: context, intent: .makeTransfer(selected: rows.map(TransferSelectionRow.init)),
                selections: rows.compactMap(TransactionSelectionIdentity.init)
            )
        }

        @MainActor func commit(_ review: TransactionBatchReview) async throws {
            _ = try await store.transactionCommands.commitTransactionBatch(review: review, authorization: review.authorization)
        }

        func execute(_ sql: String) async throws {
            let queue = await database.queue
            try await queue.write { try $0.execute(sql: sql) }
        }

        func strings(_ sql: String) async throws -> [String] {
            let queue = await database.queue
            return try await queue.read { try String.fetchAll($0, sql: sql) }
        }

        /// Every live row of both accounts, whole.
        func ledger() async throws -> [String] {
            let queue = await database.queue
            return try await queue.read { db in
                try Row.fetchAll(db, sql: "SELECT * FROM transactions WHERE tombstone = 0 AND acct IN ('checking', 'savings') ORDER BY id")
                    .map(\.description)
            }
        }

        /// `account: balance, live rows` for both accounts.
        func totals() async throws -> [String] {
            try await strings("""
                SELECT acct || ': ' || SUM(amount) || ', ' || COUNT(*) FROM transactions
                WHERE tombstone = 0 AND acct IN ('checking', 'savings') GROUP BY acct ORDER BY acct
                """)
        }

        func pending() async throws -> [ActualSyncDecodedMessage] {
            try await database.pendingLocalSyncMessages(limit: 100_000).map(\.message)
        }

        func pendingCount() async throws -> Int { try await pending().count }
    }

    /// A card payment downloaded into both accounts a day apart, each side with its own category.
    private func downloadedPayment() async throws -> Harness {
        let transport = LocalFirstActualStoreTests.StubSimpleFINTransport()
        let bundle = try await fixtures.makeBankSyncStore(transport: transport, additionalFixtureSQL: """
            ALTER TABLE transactions ADD COLUMN schedule TEXT;
            CREATE TABLE schedules (id TEXT PRIMARY KEY, name TEXT, rule TEXT, completed INTEGER, tombstone INTEGER);
            """)
        for account in ["checking", "savings"] {
            try await bundle.store.bankSync.linkBankAccount(
                account, to: fixtures.remoteAccount(id: "remote-\(account)"), budgetID: "group-1"
            )
        }
        func download(_ id: String, _ amount: String, _ dayID: String, _ payee: String) -> BankSyncAccountDownload {
            BankSyncAccountDownload(
                transactions: [fixtures.remoteTransaction(id: id, amount: amount, dayID: dayID, payeeName: payee)],
                startingBalance: nil, errorType: nil, errorCode: nil
            )
        }
        await transport.setResponse(SimpleFINTransactionsResponse(
            downloads: [
                "remote-checking": download("debit", "-25.00", "20260713", "Card Payment"),
                "remote-savings": download("credit", "25.00", "20260712", "Payment"),
            ],
            errorType: nil, errorCode: nil
        ))
        let harness = Harness(bundle: bundle, database: try bundle.store.requireDatabase(for: "group-1"))
        try await harness.sync(["savings", "checking"])
        try await harness.execute("""
            UPDATE transactions SET category = 'groceries' WHERE financial_id = 'debit';
            UPDATE transactions SET category = 'dining' WHERE financial_id = 'credit';
            """)
        return harness
    }

    @Test func linkedBankRowsSurviveRepeatSyncsAndUndoRestoresThem() async throws {
        let harness = try await downloadedPayment()
        let before = try await harness.ledger()
        let totals = try await harness.totals()

        try await harness.commit(harness.review())

        let linked = try await harness.ledger()
        #expect(linked != before)
        // One pair: each side keeps its imported ID and its own day, names the other account and row,
        // and has no category.
        #expect(try await harness.strings("""
            SELECT a.financial_id || '-' || a.date || '-' || b.financial_id || '-' || b.date
            FROM transactions a JOIN transactions b ON a.transferred_id = b.id AND b.transferred_id = a.id
            WHERE a.financial_id = 'debit' AND a.description = 'xfer-savings' AND b.description = 'xfer-checking'
                AND a.category IS NULL AND b.category IS NULL
            """) == ["debit-20260713-credit-20260712"])
        #expect(try await harness.totals() == totals)

        for accounts in [["savings", "checking"], ["checking"], ["savings"], ["checking", "savings"]] {
            try await harness.sync(accounts)
            #expect(try await harness.ledger() == linked, "\(accounts)")
        }
        #expect(try await harness.totals() == totals)

        let action = try #require(try await ActionLogStorageSQL.recentBudgetActions(in: harness.database).first)
        let lines = try await harness.store.history
            .budgetActionUndoPreview(actionID: action.id, budgetID: "group-1").transactionLines
        #expect(Set(lines.map { "\($0.payeeName ?? "-") · \($0.accountName ?? "-")" })
            == ["Card Payment · Checking", "Payment · Savings"])
        try await harness.store.history.undoBudgetActionAndRefresh(actionID: action.id, budgetID: "group-1")
        #expect(try await harness.ledger() == before)
        try await harness.sync(["savings", "checking"])
        #expect(try await harness.ledger() == before)
    }

    /// Something changed after the rows were selected, here or on another device.
    /// The app closes before a link is sent. The next opening still has it to send and to undo, and a
    /// second copy of the budget ends up with the same rows both times.
    @Test func unsentLinkSurvivesARestartAndReachesAnotherCopy() async throws {
        let first = try await downloadedPayment()
        let before = try await first.ledger()
        _ = try fixtures.installCachedBudget(in: first.bundle, fileID: "file-2", groupID: "group-2")
        let peer = Harness(bundle: first.bundle, database: try await TestDatabaseFixtures.openedDatabase(
            at: first.bundle.fileManager.databaseURL(fileID: "file-2"), localNodeID: "bbbbbbbbbbbbbbbb"
        ))
        try await first.commit(first.review())
        let linked = try await first.ledger()
        let unsent = try await first.pending()

        first.store.reset()
        #expect(try await first.store.openCachedBudget(first.bundle.budget))
        let reopened = Harness(bundle: first.bundle, database: try first.store.requireDatabase(for: "group-1"))
        #expect(try await reopened.ledger() == linked)
        #expect(try await reopened.pending() == unsent)
        #expect(try await peer.ledger() == before)
        _ = try await peer.database.applyRemoteSyncMessagesTrackingInserts(unsent)
        #expect(try await peer.ledger() == linked)

        let action = try #require(try await ActionLogStorageSQL.recentBudgetActions(in: reopened.database).first)
        try await reopened.store.history.undoBudgetActionAndRefresh(actionID: action.id, budgetID: "group-1")
        #expect(try await reopened.ledger() == before)
        _ = try await peer.database.applyRemoteSyncMessagesTrackingInserts(reopened.pending())
        #expect(try await peer.ledger() == before)
    }

    @Test(arguments: [
        "UPDATE transactions SET amount = 2600 WHERE financial_id = 'credit'",
        "UPDATE transactions SET tombstone = 1 WHERE financial_id = 'credit'",
        "UPDATE transactions SET acct = 'checking' WHERE financial_id = 'credit'",
        "UPDATE transactions SET acct = 'credit' WHERE financial_id = 'credit'",
        "UPDATE transactions SET category = 'utilities' WHERE financial_id = 'debit'",
        "UPDATE transactions SET reconciled = 1 WHERE financial_id = 'debit'",
        "UPDATE accounts SET offbudget = 1 WHERE id = 'savings'",
    ])
    func changedSelectionIsRefusedAtCommit(change: String) async throws {
        let harness = try await downloadedPayment()
        let review = try await harness.review()
        #expect(review.canSubmit)
        try await harness.execute(change)
        let before = try await harness.ledger()
        let pending = try await harness.pendingCount()

        await #expect(throws: LocalFirstError.self) { try await harness.commit(review) }

        #expect(try await harness.ledger() == before)
        #expect(try await harness.pendingCount() == pending)
        #expect(try await ActionLogStorageSQL.recentBudgetActions(in: harness.database).isEmpty)
    }

    @Test func reconciledRowIsLinkedOnlyWithItsAuthorization() async throws {
        let harness = try await downloadedPayment()
        try await harness.execute("UPDATE transactions SET cleared = 1, reconciled = 1 WHERE financial_id = 'credit'")
        let before = try await harness.ledger()
        let review = try await harness.review()
        #expect(review.authorization?.reconciledTransactionIDs.count == 1)

        await #expect(throws: LocalFirstError.self) {
            try await harness.store.transactionCommands.commitTransactionBatch(review: review, authorization: nil)
        }
        #expect(try await harness.ledger() == before)

        try await harness.commit(review)
        #expect(try await harness.strings(
            "SELECT financial_id || reconciled FROM transactions WHERE transferred_id IS NOT NULL ORDER BY financial_id"
        ) == ["credit1", "debit0"])
    }

    /// The undo writes only the two linked rows, but still not after another row of the split changed.
    @Test func undoIsRefusedAfterTheRestOfItsSplitChanges() async throws {
        let harness = try await downloadedPayment()
        try await harness.execute("""
            INSERT INTO transactions (id, acct, date, amount, is_parent, tombstone) VALUES ('family', 'checking', 20260713, -3000, 1, 0);
            INSERT INTO transactions (id, acct, date, amount, category, isChild, parent_id, tombstone)
                VALUES ('sibling', 'checking', 20260713, -500, 'dining', 1, 'family', 0);
            UPDATE transactions SET isChild = 1, parent_id = 'family' WHERE financial_id = 'debit';
            """)
        try await harness.commit(harness.review())
        try await harness.execute("UPDATE transactions SET notes = 'Edited later' WHERE id = 'sibling'")
        let linked = try await harness.ledger()
        let action = try #require(try await ActionLogStorageSQL.recentBudgetActions(in: harness.database).first)

        await #expect(throws: LocalFirstError.self) {
            try await harness.store.history.undoBudgetActionAndRefresh(actionID: action.id, budgetID: "group-1")
        }
        #expect(try await harness.ledger() == linked)
    }

    /// Undo would overwrite a later edit, or change a row locked since.
    @Test(arguments: ["notes = 'Edited later'", "cleared = 1, reconciled = 1"])
    func undoIsRefusedAfterASideChanges(change: String) async throws {
        let harness = try await downloadedPayment()
        try await harness.commit(harness.review())
        try await harness.execute("UPDATE transactions SET \(change) WHERE financial_id = 'credit'")
        let linked = try await harness.ledger()
        let action = try #require(try await ActionLogStorageSQL.recentBudgetActions(in: harness.database).first)

        await #expect(throws: LocalFirstError.self) {
            try await harness.store.history.undoBudgetActionAndRefresh(actionID: action.id, budgetID: "group-1")
        }
        #expect(try await harness.ledger() == linked)
    }

    /// A reference already gone at the link may come back with the undo (the oracle covers those). One
    /// deleted afterwards still blocks it, also when a merged category had resolved to it.
    @Test(arguments: [false, true])
    func undoIsRefusedWhenItsCategoryIsDeletedAfterTheLink(mergedBefore: Bool) async throws {
        let harness = try await downloadedPayment()
        if mergedBefore {
            try await harness.execute("""
                UPDATE category_mapping SET transferId = 'utilities' WHERE id = 'groceries';
                UPDATE categories SET tombstone = 1 WHERE id = 'groceries';
                """)
        }
        try await harness.commit(harness.review())
        try await harness.execute("UPDATE categories SET tombstone = 1 WHERE id = '\(mergedBefore ? "utilities" : "groceries")'")
        let linked = try await harness.ledger()
        let pending = try await harness.pendingCount()
        let action = try #require(try await ActionLogStorageSQL.recentBudgetActions(in: harness.database).first)

        let preview = try await harness.store.history.budgetActionUndoPreview(actionID: action.id, budgetID: "group-1")
        #expect(preview.block == .referencedRowMissing)
        await #expect(throws: LocalFirstError.self) {
            try await harness.store.history.undoBudgetActionAndRefresh(actionID: action.id, budgetID: "group-1")
        }
        #expect(try await harness.ledger() == linked)
        #expect(try await harness.pendingCount() == pending)
    }

    // MARK: - Screens

    @Test func oneTapLinksTheSelectionAndAStaleOneSaysWhy() async throws {
        let harness = try await downloadedPayment()
        let rows = try await harness.rows()
        let presentation = TransactionBatchPresentation()
        presentation.enter(context: harness.context)
        presentation.toggle(rows[0])
        #expect(!presentation.canMakeTransfer(among: rows))
        presentation.toggle(rows[1])
        #expect(presentation.canMakeTransfer(among: rows))
        // A selected row that left the list does not count.
        #expect(!presentation.canMakeTransfer(among: [rows[0]]))

        // Without a reconciled row no warning shows, not even while the reviewed link waits to commit.
        await presentation.prepare(
            intent: .makeTransfer(selected: rows.map(TransferSelectionRow.init)),
            feedContext: harness.context, repository: harness.store.transactionCommands
        )?.value
        #expect(presentation.transferConfirmation == nil)
        presentation.cancelSheet()

        // The list still shows the old amount.
        try await harness.execute("UPDATE transactions SET amount = 2600 WHERE financial_id = 'credit'")
        #expect(await tap(presentation, harness) == nil)
        #expect(presentation.selectionFailureMessage == "These transactions changed after you selected them. Select them again.")
        #expect(try await harness.linkedPairCount() == "0")

        try await harness.execute("UPDATE transactions SET amount = 2500 WHERE financial_id = 'credit'")
        #expect(await tap(presentation, harness)?.receipt.changedTransactionIDs.count == 2)
        #expect(!presentation.isSheetPresented && !presentation.isBatchFlowActive)
        #expect(presentation.commitFeedback == 1)
        #expect(try await harness.linkedPairCount() == "1")
        let linkedRows = try await harness.rows()
        #expect(Set(linkedRows.compactMap(\.transferID)) == Set(linkedRows.compactMap(\.id)))
    }

    @Test func reconciledSelectionWaitsForTheWarning() async throws {
        let harness = try await downloadedPayment()
        try await harness.execute("UPDATE transactions SET cleared = 1, reconciled = 1 WHERE financial_id = 'credit'")
        let before = try await harness.ledger()
        let presentation = TransactionBatchPresentation()
        presentation.enter(context: harness.context)
        try await harness.rows().forEach(presentation.toggle)
        for confirms in [false, true] {
            #expect(await tap(presentation, harness) == nil)
            #expect(presentation.transferConfirmation != nil)
            #expect(presentation.isSelectionMode && !presentation.isSheetPresented)
            #expect(try await harness.ledger() == before)
            guard confirms else {
                presentation.cancelSheet()
                #expect(presentation.transferConfirmation == nil)
                #expect(presentation.selectedCount == 2 && presentation.canActOnSelection)
                continue
            }
            let commit = presentation.confirm(
                repository: harness.store.transactionCommands, currentFeedContext: { harness.context }, onCommitted: { _ in }
            )
            // The closing alert cancels whatever still waits, which must not stop the commit.
            presentation.cancelSheet()
            #expect(await commit?.value != nil)
        }
        #expect(try await harness.linkedPairCount() == "1")
    }

    /// Its screen can go away, and the pair be selected again, while an earlier warning is still closing.
    @Test func warningActsOnlyOnItsOwnReview() async throws {
        let harness = try await downloadedPayment()
        try await harness.execute("UPDATE transactions SET cleared = 1, reconciled = 1 WHERE financial_id = 'credit'")
        let rows = try await harness.rows()
        let before = try await harness.ledger()
        let presentation = TransactionBatchPresentation()
        var commits: [Task<TransactionBatchOutcome?, Never>] = []
        func ask() async throws -> MakeTransferWarning {
            presentation.enter(context: harness.context)
            rows.forEach(presentation.toggle)
            #expect(await tap(presentation, harness) == nil)
            let warning = MakeTransferWarning(
                presentation: presentation,
                onConfirm: { reviewID in
                    let commit = presentation.confirmTransfer(
                        reviewID: reviewID, repository: harness.store.transactionCommands,
                        currentFeedContext: { harness.context }, onCommitted: { _ in }
                    )
                    if let commit { commits.append(commit) }
                },
                onCancel: { presentation.cancelTransfer(reviewID: $0) }
            )
            return try #require(warning)
        }

        let first = try await ask()
        #expect(first.isCurrent)
        presentation.feedDidDisappear()
        #expect(!first.isCurrent)
        first.confirm()
        first.cancel()
        #expect(commits.isEmpty)

        let second = try await ask()
        #expect(second.isCurrent && !first.isCurrent)
        first.cancel()
        #expect(second.isCurrent)
        first.confirm()
        for commit in commits { _ = await commit.value }
        #expect(second.isCurrent && commits.isEmpty)
        #expect(try await harness.ledger() == before)

        second.confirm()
        // The closing alert cancels the review it asked about, which is being saved.
        second.cancel()
        #expect(await commits.last?.value != nil)
        #expect(try await harness.linkedPairCount() == "1")
    }

    @Test(arguments: [false, true])
    func uncategorizedListLinksItsTwoRows(isReconciled: Bool) async throws {
        let harness = try await downloadedPayment()
        try await harness.execute("""
            UPDATE transactions SET category = CASE WHEN financial_id IN ('debit', 'credit') THEN NULL ELSE 'groceries' END;
            UPDATE transactions SET cleared = 1, reconciled = \(isReconciled ? 1 : 0) WHERE financial_id = 'debit';
            """)
        let state = try fixtures.makeAppState(for: harness.bundle)
        let sheet = UncategorizedTransactionsViewModel(sessionGeneration: harness.store.budgetSessionGeneration)
        await sheet.load(month: "2026-07", using: state)
        #expect(sheet.transactions.count == 2)
        sheet.beginSelection()
        sheet.toggleSelection(sheet.transactions[0])
        #expect(!sheet.canMakeTransfer)
        sheet.toggleSelection(sheet.transactions[1])
        #expect(sheet.canMakeTransfer)

        // A link that could not be saved keeps the selection for another try.
        let before = try await harness.ledger()
        try await harness.execute("UPDATE payees SET tombstone = 1 WHERE id = 'xfer-savings'")
        #expect(await sheet.makeTransfer(month: "2026-07", using: state)?.value == .failed)
        #expect(sheet.errorMessage != nil && sheet.canMakeTransfer)
        #expect(try await harness.ledger() == before)
        try await harness.execute("UPDATE payees SET tombstone = 0 WHERE id = 'xfer-savings'")

        var result = await sheet.makeTransfer(month: "2026-07", using: state)?.value
        if isReconciled {
            #expect(result == .failed)
            let first = try #require(sheet.transfer.transferConfirmation?.id)
            // A change from elsewhere waits for the alert and shows once it closes.
            let payeeID = try #require(try await harness.strings("SELECT id FROM payees WHERE name = 'Payment'").first)
            try await harness.store.payees.renamePayeeAndRefresh(budgetID: "group-1", payeeID: payeeID, name: "Renamed")
            await sheet.followChange(
                state.dataRevision(of: UncategorizedTransactionsViewModel.followedCaches), month: "2026-07", using: state
            )
            await sheet.cancelTransferConfirmation(reviewID: first, month: "2026-07", using: state)?.value
            #expect(sheet.payeeNames.values.contains("Renamed"))
            #expect(sheet.canMakeTransfer)
            #expect(try await harness.linkedPairCount() == "0")
            _ = await sheet.makeTransfer(month: "2026-07", using: state)?.value
            let second = try #require(sheet.transfer.transferConfirmation?.id)
            // The first warning is gone. Nothing it still sends reaches the second.
            #expect(sheet.cancelTransferConfirmation(reviewID: first, month: "2026-07", using: state) == nil)
            #expect(sheet.confirmTransfer(reviewID: first, month: "2026-07", using: state) == nil)
            #expect(sheet.transfer.transferConfirmation?.id == second)
            let commit = sheet.confirmTransfer(reviewID: second, month: "2026-07", using: state)
            // Closing the alert runs its cancel handler, also after a confirm.
            sheet.cancelTransferConfirmation(reviewID: second, month: "2026-07", using: state)
            result = await commit?.value
        }
        #expect(result == .categorized(hasRemainingTransactions: false))
        #expect(sheet.transactions.isEmpty && !sheet.isSelecting && !sheet.isCategorizing)
        #expect(try await harness.linkedPairCount() == "1")
    }

    /// The pair still qualifies, but it is no longer what was selected.
    enum SelectedRowChange: String, CaseIterable {
        case account = "acct = 'credit'"
        case category = "category = 'utilities'"
        case payee = "description = 'coffee'"
        case schedule = "schedule = 'sched-live'"
        /// A link drops a schedule that was deleted, so it would clear this one without a word.
        case deletedSchedule = "schedule = 'sched-gone'"

        var sql: String {
            """
            INSERT INTO schedules VALUES ('sched-live', 'Card', 'rule-live', 0, 0), ('sched-gone', 'Card', 'rule-gone', 0, 1);
            UPDATE transactions SET \(rawValue) WHERE financial_id = 'credit'
            """
        }
    }

    /// The change lands between the selection and the review, whether or not the list shows it by then.
    @Test(arguments: SelectedRowChange.allCases, [false, true])
    func rowChangedSinceItWasSelectedIsNotLinked(change: SelectedRowChange, refreshed: Bool) async throws {
        let harness = try await downloadedPayment()
        let selected = try await harness.rows()
        let presentation = TransactionBatchPresentation()
        presentation.enter(context: harness.context)
        selected.forEach(presentation.toggle)
        try await harness.execute(change.sql)
        let before = try await harness.ledger()
        let pending = try await harness.pendingCount()
        let listed = refreshed ? try await harness.rows() : selected
        #expect(presentation.canMakeTransfer(among: listed))

        for _ in 0..<2 {
            #expect(await tap(presentation, harness) == nil)
            #expect(presentation.selectionFailureMessage == "These transactions changed after you selected them. Select them again.")
            #expect(try await harness.ledger() == before)
            #expect(try await harness.pendingCount() == pending)
        }

        // Selecting the row again accepts what it is now.
        let row = try #require(try await harness.rows().first { $0.id == selected[0].id })
        presentation.toggle(row)
        presentation.toggle(row)
        #expect(await tap(presentation, harness) != nil)
        #expect(try await harness.linkedPairCount() == "1")
    }

    @Test(arguments: SelectedRowChange.allCases, [false, true])
    func uncategorizedRowChangedSinceItWasSelectedIsNotLinked(change: SelectedRowChange, refreshed: Bool) async throws {
        let harness = try await downloadedPayment()
        try await harness.execute("""
            UPDATE transactions SET category = CASE WHEN financial_id IN ('debit', 'credit') THEN NULL ELSE 'groceries' END
            """)
        let state = try fixtures.makeAppState(for: harness.bundle)
        let sheet = UncategorizedTransactionsViewModel(sessionGeneration: harness.store.budgetSessionGeneration)
        await sheet.load(month: "2026-07", using: state)
        sheet.beginSelection()
        sheet.transactions.forEach(sheet.toggleSelection)
        try await harness.execute(change.sql)
        if refreshed { await sheet.load(month: "2026-07", using: state) }
        // A row that got a category leaves the refreshed list, and so the selection.
        guard change != .category || !refreshed else {
            #expect(sheet.selectedTransactionIDs.count == 1 && !sheet.canMakeTransfer)
            return
        }
        let before = try await harness.ledger()
        let pending = try await harness.pendingCount()
        #expect(sheet.canMakeTransfer)

        #expect(await sheet.makeTransfer(month: "2026-07", using: state)?.value == .failed)

        #expect(sheet.errorMessage == "These transactions changed after you selected them. Select them again.")
        #expect(try await harness.ledger() == before)
        #expect(try await harness.pendingCount() == pending)
    }

    @Test(arguments: [false, true])
    func failedTransferIsRetriedWithTheSameSelection(failsAtCommit: Bool) async throws {
        let harness = try await downloadedPayment()
        let repository = FailingOnceBatchRepository(harness.store.transactionCommands, failsAtCommit: failsAtCommit)
        let rows = try await harness.rows()
        let before = try await harness.ledger()
        let pending = try await harness.pendingCount()
        let presentation = TransactionBatchPresentation()
        presentation.enter(context: harness.context)
        rows.forEach(presentation.toggle)

        #expect(await tap(presentation, harness, repository: repository) == nil)
        #expect(presentation.selectionFailureMessage != nil)
        #expect(try await harness.ledger() == before)
        #expect(try await harness.pendingCount() == pending)
        #expect(presentation.canActOnSelection && presentation.canMakeTransfer(among: rows))

        #expect(await tap(presentation, harness, repository: repository) != nil)
        #expect(repository.reviewCount == 2)
        #expect(presentation.selectionFailureMessage == nil)
        #expect(try await harness.linkedPairCount() == "1")
        #expect(try await ActionLogStorageSQL.recentBudgetActions(in: harness.database).count == 1)
    }

    private func tap(
        _ presentation: TransactionBatchPresentation,
        _ harness: Harness,
        repository: (any TransactionBatchRepositoryProtocol)? = nil
    ) async -> TransactionBatchOutcome? {
        await presentation.makeTransfer(
            feedContext: harness.context, repository: repository ?? harness.store.transactionCommands,
            currentFeedContext: { harness.context }, onCommitted: { _ in }
        )?.value
    }
}

/// The store's batch commands, failing the first review or the first commit.
@MainActor
private final class FailingOnceBatchRepository: TransactionBatchRepositoryProtocol {
    private let commands: any TransactionBatchRepositoryProtocol
    private let failsAtCommit: Bool
    private var hasFailed = false
    private(set) var reviewCount = 0

    init(_ commands: any TransactionBatchRepositoryProtocol, failsAtCommit: Bool) {
        self.commands = commands
        self.failsAtCommit = failsAtCommit
    }

    func reviewTransactionBatch(
        context: TransactionSelectionContext,
        intent: TransactionBatchIntent,
        selections: [TransactionSelectionIdentity]
    ) async throws -> TransactionBatchReview {
        reviewCount += 1
        if !failsAtCommit { try failOnce() }
        return try await commands.reviewTransactionBatch(context: context, intent: intent, selections: selections)
    }

    func commitTransactionBatch(
        review: TransactionBatchReview,
        authorization: TransactionBatchAuthorization?
    ) async throws -> TransactionBatchOutcome {
        if failsAtCommit { try failOnce() }
        return try await commands.commitTransactionBatch(review: review, authorization: authorization)
    }

    private func failOnce() throws {
        guard !hasFailed else { return }
        hasFailed = true
        throw LocalFirstError.localWriteSuperseded
    }
}
