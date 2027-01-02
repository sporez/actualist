import Foundation
import GRDB
import Testing
@testable import Actualist

/// History undo around reconciliations the oracle cannot see: ones made on another device or by an
/// older version, failures inside the commit, and the review's texts. `UndoOracleReplayTests` compares
/// the undo steps of this device's own reconciliations with Actual's.
@MainActor
struct ReconciledRowUndoTests {
    private let support = LocalFirstActualStoreTests()
    private let budgetID = "group-1"

    enum Action: String, CaseIterable, Sendable {
        case adjustment, edit, categorize, split
    }

    // MARK: Another device

    @Test(arguments: Action.allCases)
    func aLockFromAnotherDeviceAfterThePreviewStopsTheUndoCommit(_ action: Action) async throws {
        let bundle = try await makeBundle()
        let ids = try await perform(action, store: bundle.store)
        let record = try #require(try await undoCandidate(bundle.store))
        #expect(try await preview(record, bundle.store).isUndoable)

        try await peerReconciles(bundle, locking: ids)

        try await expectRefused(record, .transactionReconciled, bundle: bundle)
    }

    @Test(arguments: [Action.edit, .categorize], [false, true])
    func anActionConfirmedOnALockedRowIsUndoableUntilAnotherDeviceReconcilesAgain(
        _ action: Action,
        recordedByAnOlderVersion: Bool
    ) async throws {
        let bundle = try await makeBundle()
        try await reconcile(bundle.store)
        let before = try await state(bundle)
        try await perform(action, store: bundle.store)
        if recordedByAnOlderVersion { try await reopenAsRecordedByAnOlderVersion(bundle) }
        let record = try #require(try await undoCandidate(bundle.store))
        #expect(try await preview(record, bundle.store).isUndoable)

        // The row was locked before and still is; only the account's date shows the newer one.
        try await peerReconciles(bundle, locking: [])
        try await expectRefused(record, .transactionReconciled, bundle: bundle)

        try await peerWrites(bundle, [("accounts", "checking", "last_reconciled", before.lastReconciled.map(LocalFirstSyncValue.string) ?? .null)])
        try await undo(record, bundle.store)
        #expect(try await state(bundle).rows == before.rows)
    }

    enum PeerChange: String, CaseIterable, Sendable {
        case reconciledAgain, unlockedARow
    }

    @Test(arguments: PeerChange.allCases, [ReconciliationBudgetOperation.date, .lock])
    func aChangeFromAnotherDeviceStopsTheReconciliationStep(
        _ change: PeerChange,
        step: ReconciliationBudgetOperation
    ) async throws {
        let bundle = try await makeBundle()
        try await reconcile(bundle.store)
        if step == .lock { try await undo(try #require(try await undoCandidate(bundle.store)), bundle.store) }
        let record = try #require(try await undoCandidate(bundle.store))
        guard case .reconciliation(let summary) = record.summary else {
            Issue.record("expected a reconciliation step")
            return
        }
        #expect(summary.operation == step)
        #expect(try await preview(record, bundle.store).isUndoable)

        switch change {
        case .reconciledAgain:
            try await peerReconciles(bundle, locking: [])
        case .unlockedARow:
            try await peerWrites(bundle, [("transactions", "txn", "reconciled", .bool(false))])
        }

        if change == .unlockedARow, step == .date {
            // The date step wrote no row, so another device's unlock is no conflict for it.
            try await undo(record, bundle.store)
            #expect(try await state(bundle).lastReconciled == nil)
        } else {
            try await expectRefused(record, .reconciliationChanged, bundle: bundle)
        }
    }

    enum PeerRowChange: String, CaseIterable, Sendable {
        case movedAndReconciledThere, movedStillLocked, removed, split
    }

    /// Checking's own date is the one the step expects in each of these, so only the row tells.
    @Test(arguments: PeerRowChange.allCases)
    func aLockedRowAnotherDeviceMovedOrRemovedStopsTheUnlock(_ change: PeerRowChange) async throws {
        let bundle = try await makeBundle()
        try await reconcile(bundle.store)
        try await undo(try #require(try await undoCandidate(bundle.store)), bundle.store)
        let record = try #require(try await undoCandidate(bundle.store))
        #expect(try await preview(record, bundle.store).isUndoable)

        switch change {
        case .movedAndReconciledThere:
            try await peerWrites(bundle, [
                ("transactions", "txn", "reconciled", .bool(false)), ("transactions", "txn", "acct", .string("savings")),
            ])
            try await peerReconciles(bundle, locking: ["txn"], accountID: "savings")
        case .movedStillLocked:
            try await peerWrites(bundle, [("transactions", "txn", "acct", .string("savings"))])
        case .removed:
            try await peerWrites(bundle, [("transactions", "txn", "tombstone", .bool(true))])
        case .split:
            try await peerSplits("txn", into: ["line-a", "line-b"], locked: true, bundle)
        }

        try await expectRefused(record, .reconciliationChanged, bundle: bundle)
    }

    // MARK: Undoing an unlock

    /// The editor's cleared switch leaves only a display row in History, so the unlock stays the
    /// newest undo. Locking the row again while it is uncleared would lock what no reconciliation counted.
    @Test(arguments: [Action.edit, .split])
    func clearingARowOffAfterItsUnlockStopsTheRelockUntilItIsClearedAgain(_ rows: Action) async throws {
        let bundle = try await makeBundle()
        var id = "txn"
        if rows == .split {
            try await perform(.split, store: bundle.store)
            id = try #require(try await splitParentID(bundle))
            try await setCleared(true, id: id, bundle)
        }
        try await reconcile(bundle.store)
        try await unlock(id, bundle.store)
        let record = try #require(try await undoCandidate(bundle.store))
        let unlocked = try await state(bundle)
        #expect(try await preview(record, bundle.store).isUndoable)

        try await setCleared(false, id: id, bundle)
        #expect(try await undoCandidate(bundle.store)?.id == record.id)
        try await expectRefused(record, .reconciliationChanged, bundle: bundle)

        try await setCleared(true, id: id, bundle)
        #expect(try await state(bundle).rows == unlocked.rows)
        try await undo(record, bundle.store)
        #expect(try await state(bundle).rows.allSatisfy { $0.contains("|1|1|") })
    }

    enum PeerUnlockedChange: String, CaseIterable, Sendable {
        case uncleared, amount, moved, removed, split, reconciledWithoutIt, note
    }

    @Test(arguments: PeerUnlockedChange.allCases)
    func aChangeFromAnotherDeviceToAnUnlockedRowStopsTheRelock(_ change: PeerUnlockedChange) async throws {
        let bundle = try await makeBundle()
        try await reconcile(bundle.store)
        try await unlock("txn", bundle.store)
        let record = try #require(try await undoCandidate(bundle.store))
        #expect(try await preview(record, bundle.store).isUndoable)

        switch change {
        case .uncleared: try await peerWrites(bundle, [("transactions", "txn", "cleared", .bool(false))])
        case .amount: try await peerWrites(bundle, [("transactions", "txn", "amount", .int(-1))])
        case .moved: try await peerWrites(bundle, [("transactions", "txn", "acct", .string("savings"))])
        case .removed: try await peerWrites(bundle, [("transactions", "txn", "tombstone", .bool(true))])
        case .split: try await peerSplits("txn", into: ["line-a", "line-b"], locked: false, bundle)
        case .reconciledWithoutIt: try await peerReconciles(bundle, locking: [])
        case .note: try await peerWrites(bundle, [("transactions", "txn", "notes", .string("elsewhere"))])
        }

        if change == .note {
            try await undo(record, bundle.store)
            #expect(try await state(bundle).rows == ["txn|-12345|groceries|1|1|0"])
        } else {
            try await expectRefused(record, .reconciliationChanged, bundle: bundle)
        }
    }

    // MARK: Untouched rows

    /// Actual's undo also writes back the account's name and the other leg of each locked transfer,
    /// as they were before, and loses a change another device made to them since.
    @Test func undoingAReconciliationKeepsAnotherDevicesAccountNameAndTransferLeg() async throws {
        let bundle = try await makeBundle(additionalSQL: """
            INSERT INTO transactions (id, acct, date, amount, category, tombstone, description, cleared, reconciled, transferred_id)
                VALUES ('leg-a', 'checking', 20260705, -700, NULL, 0, 'xfer-credit', 1, 0, 'leg-b'),
                       ('leg-b', 'credit', 20260705, 700, NULL, 0, 'xfer-checking', 1, 0, 'leg-a');
            """)
        try await reconcile(bundle.store)
        try await peerWrites(bundle, [
            ("accounts", "checking", "name", .string("Renamed elsewhere")),
            ("transactions", "leg-b", "amount", .int(650)), ("transactions", "leg-b", "notes", .string("elsewhere")),
        ])
        for _ in 0..<2 { try await undo(try #require(try await undoCandidate(bundle.store)), bundle.store) }

        let kept = try await bundle.store.requireDatabase(for: budgetID).queue.read { db in
            [
                try String.fetchOne(db, sql: "SELECT name FROM accounts WHERE id = 'checking'"),
                try String.fetchOne(db, sql: "SELECT amount || ' ' || notes FROM transactions WHERE id = 'leg-b'"),
                try String.fetchOne(db, sql: "SELECT GROUP_CONCAT(reconciled) FROM transactions"),
            ]
        }
        #expect(kept == ["Renamed elsewhere", "650 elsewhere", "0,0,0"])
    }

    /// Changing only one leg's date leaves the other leg alone, so its lock does not matter.
    @Test func aLockOnTheUntouchedLegOfATransferDoesNotStopTheUndo() async throws {
        let bundle = try await makeBundle(additionalSQL: """
            INSERT INTO transactions (id, acct, date, amount, category, tombstone, description, cleared, reconciled, transferred_id)
                VALUES ('leg-a', 'checking', 20260705, -700, NULL, 0, 'xfer-credit', 1, 0, 'leg-b'),
                       ('leg-b', 'credit', 20260705, 700, NULL, 0, 'xfer-checking', 1, 0, 'leg-a');
            """)
        let row = try #require(try await bundle.store.transactions.fetchTransaction(budgetID: budgetID, id: "leg-a"))
        let draft = TransactionDraft(
            accountID: "checking", date: try support.makeDate(year: 2026, month: 7, day: 9), amountMinorUnits: -700,
            payeeID: "xfer-credit", payeeName: "", categoryID: nil, notes: nil, cleared: true, isTransfer: true
        )
        _ = try await bundle.store.transactions.updateTransactionAndRefresh(
            "leg-a", with: draft, budgetID: budgetID, originalAccountID: "checking", originalMonth: "2026-07", baseline: row
        ) {}
        let record = try #require(try await undoCandidate(bundle.store))
        #expect(record.inverse.transactionIDs.sorted() == ["leg-a", "leg-b"])

        try await peerReconciles(bundle, locking: ["leg-b"], accountID: "credit")
        try await undo(record, bundle.store)
        #expect(try await date(of: "leg-a", bundle) == 20_260_705)

        // The leg the edit did change is protected.
        _ = try await bundle.store.transactions.updateTransactionAndRefresh(
            "leg-a", with: draft, budgetID: budgetID, originalAccountID: "checking", originalMonth: "2026-07",
            reconciliationAuthorization: try await bundle.store.reconciliation
                .reconciledMutationReview(budgetID: budgetID, transactionID: "leg-a")?.authorization
        ) {}
        let second = try #require(try await undoCandidate(bundle.store))
        try await peerReconciles(bundle, locking: ["leg-a"])
        try await expectRefused(second, .transactionReconciled, bundle: bundle)
    }

    // MARK: Older versions

    /// An older version kept no lock with an action and recorded no reconciliation.
    @Test(arguments: [Action.adjustment, .edit, .categorize])
    func anActionRecordedByAnOlderVersionIsRefusedOnlyWhileARowIsLocked(_ action: Action) async throws {
        let bundle = try await makeBundle()
        let balanceBefore = try await bundle.store.reconciliation
            .accountReconciliationSnapshot(budgetID: budgetID, accountID: "checking").clearedBalance
        let ids = try await perform(action, store: bundle.store)
        let record = try #require(try await undoCandidate(bundle.store))
        try await sql(bundle, "UPDATE actualist_action_log SET lock_baseline_json = NULL")
        // Text is not how Actual writes a lock, but every other reader accepts it.
        try await peerWrites(bundle, [("transactions", ids[0], "reconciled", .string("true"))])
        try await expectRefused(record, .transactionReconciled, bundle: bundle)

        // Reconciling now adds steps above it; undoing them brings the unlocked row back.
        try await peerWrites(bundle, [("transactions", ids[0], "reconciled", .bool(false))])
        try await reconcile(bundle.store)
        for _ in 0..<2 { try await undo(try #require(try await undoCandidate(bundle.store)), bundle.store) }
        #expect(try await undoCandidate(bundle.store)?.id == record.id)
        try await undo(record, bundle.store)
        #expect(try await state(bundle).clearedBalance == balanceBefore)
    }

    enum BatchAction: String, CaseIterable, Sendable {
        case categorize, delete
    }

    /// A batch confirmed on a locked row before the update. The stored changes tell which date the
    /// account had then, so a later reconciliation from another device is seen, and this device's
    /// own later one does not count once it is undone.
    @Test(arguments: BatchAction.allCases)
    func aBatchRecordedByAnOlderVersionIsRefusedAfterANewerReconciliation(_ action: BatchAction) async throws {
        let bundle = try await makeBundle()
        try await reconcile(bundle.store)
        let before = try await state(bundle)
        try await performBatch(action, bundle)
        try await reopenAsRecordedByAnOlderVersion(bundle)
        let record = try #require(try await undoCandidate(bundle.store))
        #expect(record.kind == .transactionBatch && record.lockBaseline == nil)
        #expect(try await preview(record, bundle.store).isUndoable)

        try await peerReconciles(bundle, locking: [])
        try await expectRefused(record, .transactionReconciled, bundle: bundle)
        try await peerWrites(bundle, [("accounts", "checking", "last_reconciled", before.lastReconciled.map(LocalFirstSyncValue.string) ?? .null)])

        try await reconcile(bundle.store)
        try await undo(try #require(try await undoCandidate(bundle.store)), bundle.store)
        #expect(try await undoCandidate(bundle.store)?.id == record.id)
        try await undo(record, bundle.store)
        #expect(try await state(bundle).rows == before.rows)
    }

    /// An unlocked row of an old batch is not the newer reconciliation's business.
    @Test func anOlderBatchOnUnlockedRowsSurvivesAReconciliationThatLeftThemOut() async throws {
        let bundle = try await makeBundle()
        try await performBatch(.categorize, bundle)
        #expect(try await state(bundle).rows == ["txn|-12345|utilities|1|0|0"])
        try await reopenAsRecordedByAnOlderVersion(bundle)
        let record = try #require(try await undoCandidate(bundle.store))
        try await peerReconciles(bundle, locking: [])
        try await undo(record, bundle.store)
        #expect(try await state(bundle).rows == ["txn|-12345|groceries|1|0|0"])
    }

    /// A log table created before the baseline column gains it, and its rows still read.
    @Test func aLogWithoutTheLockColumnKeepsItsRowsAndRecordsNewOnes() async throws {
        let bundle = try await makeBundle()
        try await perform(.edit, store: bundle.store)
        let old = try #require(try await undoCandidate(bundle.store))
        try await reopenAsRecordedByAnOlderVersion(bundle)

        let read = try #require(try await undoCandidate(bundle.store))
        #expect(read.id == old.id && read.lockBaseline == nil)
        try await reconcile(bundle.store)
        #expect(try await bundle.store.history.recentBudgetActions(budgetID: budgetID).count == 3)
        try await perform(.categorize, store: bundle.store)
        #expect(try await undoCandidate(bundle.store)?.lockBaseline?.locks.keys.sorted() == ["txn"])
    }

    // MARK: Atomicity

    /// Done is one commit: when its second History row cannot be written, nothing is.
    @Test func doneWritesNothingWhenItsHistoryCannotBeWritten() async throws {
        let bundle = try await makeBundle()
        try await perform(.adjustment, store: bundle.store)
        let before = try await state(bundle)
        try await sql(bundle, """
            CREATE TRIGGER refuse_date BEFORE INSERT ON actualist_action_log
            WHEN NEW.summary_json LIKE '%"operation":"date"%'
            BEGIN SELECT RAISE(ABORT, 'injected'); END;
            """)
        await #expect(throws: (any Error).self) { try await reconcile(bundle.store) }
        #expect(try await state(bundle) == before)

        try await sql(bundle, "DROP TRIGGER refuse_date")
        try await reconcile(bundle.store)
        let after = try await state(bundle)
        #expect(after.history == ["reconciliation|applied", "reconciliation|applied", "createTransaction|applied"])
        #expect(after.lastReconciled != nil)
    }

    // MARK: Presentation

    @Test func historyNamesEachStepAndItsReview() throws {
        let day = Date(timeIntervalSince1970: 1_786_000_000)
        func stored(_ date: Date) -> String { String(Int64(date.timeIntervalSince1970 * 1_000)) }
        func record(
            _ operation: ReconciliationBudgetOperation, before: String? = nil, after: String? = nil
        ) -> BudgetActionRecord {
            BudgetActionRecord(
                id: operation.rawValue, createdAt: day, kind: .reconciliation, status: .applied, month: nil,
                summary: .reconciliation(ReconciliationBudgetAction(
                    operation: operation, accountID: "checking", accountName: "Checking", transactionCount: 2
                )),
                inverse: .reconciliation(ReconciliationActionInverse(
                    operation: operation, accountID: "checking", transactionIDs: [], otherLineIDs: [], unlockedRows: [:],
                    lastReconciled: BudgetCellChange(before: before, after: after)
                )),
                affectedCategoryIDs: [], forwardTimestampStart: nil, forwardTimestampEnd: nil, source: .ui
            )
        }
        func review(_ record: BudgetActionRecord, privacy: Bool = false) throws -> [String] {
            let review = HistoryRowPresentation.undoReview(
                from: BudgetActionUndoPreview(actionID: record.id, month: "", entries: []), records: [record],
                fallbackSummary: "", categoryNames: [:], currency: .usd, privacyEnabled: privacy, now: day
            )
            let entry = try #require(review.entries.first)
            return [review.gestureSummary, entry.name, entry.currentText, entry.proposedText]
        }
        let rows = HistoryRowPresentation.rows(
            from: [record(.date), record(.lock), record(.unlock)], categoryNames: [:], undoableActionID: "date",
            currency: .usd, privacyEnabled: false, now: day
        )
        #expect(rows.map(\.title) == ["Updated reconciliation date", "Locked 2 transactions", "Unlocked 2 transactions"])
        #expect(rows.allSatisfy { $0.detail.hasPrefix("Checking · ") && $0.visual == .reconciliation })
        #expect(rows.map(\.canUndo) == [true, false, false])

        #expect(try review(record(.lock)) == ["Locked 2 transactions · Checking", "Checking", "Locked", "Unlocked"])
        #expect(try review(record(.unlock))[2...] == ["Unlocked", "Locked"])
        let earlier = day.addingTimeInterval(-40 * 86_400)
        let dated = try review(record(.date, before: stored(earlier), after: stored(day)))
        #expect(dated[1] == "Last reconciled")
        #expect(dated[3] == earlier.formatted(date: .abbreviated, time: .omitted))
        #expect(try review(record(.date, after: stored(day)))[3] == "Never")
        let sameDay = try review(record(
            .date, before: stored(earlier), after: stored(earlier.addingTimeInterval(20))
        ))
        #expect(sameDay[2] != sameDay[3] && sameDay[3] == earlier.formatted(date: .omitted, time: .standard))

        let hidden = try review(record(.date, before: stored(earlier), after: stored(day)), privacy: true)
        #expect(hidden[2...] == ["Hidden", "Hidden"])
        #expect(try review(record(.lock), privacy: true).allSatisfy { !$0.contains("Checking") })
    }

    // MARK: Steps

    private typealias Bundle = LocalFirstActualStoreTests.OpenedWritableStoreBundle

    private func makeBundle(additionalSQL: String = "") async throws -> Bundle {
        try await support.makeOpenedWritableStoreBundle(additionalFixtureSQL: """
            ALTER TABLE accounts ADD COLUMN last_reconciled TEXT;
            ALTER TABLE transactions ADD COLUMN reconciled INTEGER DEFAULT 0;
            UPDATE transactions SET cleared = 1 WHERE id = 'txn';
            \(additionalSQL)
            """)
    }

    /// Returns the rows the action wrote. An edit or categorization of a locked row is confirmed.
    @discardableResult
    private func perform(_ action: Action, store: LocalFirstActualStore) async throws -> [String] {
        let day = try support.makeDate(year: 2026, month: 7, day: 3)
        switch action {
        case .adjustment:
            return try await store.reconciliation.createReconciliationAdjustmentAndRefresh(
                budgetID: budgetID, accountID: "checking", targetBalance: -10_000
            ).changed.transactions
        case .split:
            var draft = makeSimpleDraft(date: day, amount: -1_000, categoryID: nil)
            draft.splits = [
                TransactionSplitDraft(id: "split-a", categoryID: "groceries", categoryName: "Groceries", amountMinorUnits: -400),
                TransactionSplitDraft(id: "split-b", categoryID: "utilities", categoryName: "Utilities", amountMinorUnits: -600),
            ]
            _ = try await store.transactions.createTransactionAndRefresh(draft, budgetID: budgetID) {}
            return try #require(try await undoCandidate(store)).inverse.transactionIDs
        case .edit, .categorize:
            let row = try #require(try await store.transactions.fetchTransaction(budgetID: budgetID, id: "txn"))
            let authorization = try await store.reconciliation
                .reconciledMutationReview(budgetID: budgetID, transactionID: "txn")?.authorization
            if action == .categorize {
                _ = try await store.transactions.categorizeTransactionAndRefresh(
                    row, categoryID: "utilities", budgetID: budgetID,
                    reconciliationAuthorizations: authorization.map { ["txn": $0] } ?? [:]
                ) {}
                return ["txn"]
            }
            var draft = TransactionDraft(
                accountID: "checking", date: day, amountMinorUnits: -9_999, payeeID: nil, payeeName: "",
                categoryID: row.category, notes: nil, cleared: true, isTransfer: false
            )
            draft.reconciled = row.reconciled
            _ = try await store.transactions.updateTransactionAndRefresh(
                "txn", with: draft, budgetID: budgetID, originalAccountID: "checking", originalMonth: "2026-07",
                reconciliationAuthorization: authorization
            ) {}
            return ["txn"]
        }
    }

    private func reconcile(_ store: LocalFirstActualStore) async throws {
        let snapshot = try await store.reconciliation.accountReconciliationSnapshot(budgetID: budgetID, accountID: "checking")
        _ = try await store.reconciliation.finishReconciliationAndRefresh(
            budgetID: budgetID, accountID: "checking", targetBalance: snapshot.clearedBalance
        )
    }

    private func unlock(_ id: String, _ store: LocalFirstActualStore) async throws {
        _ = try await store.reconciliation.unlockReconciledTransactionAndRefresh(
            budgetID: budgetID, accountID: "checking", transactionID: id
        )
    }

    /// The editor's Cleared switch and Update.
    private func setCleared(_ cleared: Bool, id: String, _ bundle: Bundle) async throws {
        let defaults = try #require(UserDefaults(suiteName: "ReconciledRowUndoTests.\(UUID().uuidString)"))
        let settings = AppSettingsStore(defaults: defaults)
        settings.save(AppSettings(selectedBudgetID: budgetID))
        let appState = AppState(settingsStore: settings, keychain: bundle.keychain, localFirstStore: bundle.store)
        let row = try #require(try await bundle.store.transactions.fetchTransaction(budgetID: budgetID, id: id))
        let model = TransactionEditorViewModel(editing: row, payeeName: row.payeeName)
        await model.load(using: appState, prefilledAccount: nil)
        await model.requestClearedChange(cleared, using: appState)
        #expect(model.isCleared == cleared)
        #expect(await model.submit(budgetID: budgetID, repository: bundle.store.transactions), Comment(rawValue: model.errorMessage ?? ""))
    }

    /// The selection toolbar's action on the seeded row, with its reconciled warning confirmed.
    private func performBatch(_ action: BatchAction, _ bundle: Bundle) async throws {
        let commands = bundle.store.transactionCommands
        let review = try await commands.reviewTransactionBatch(
            context: TransactionSelectionContext(
                budgetID: budgetID, sessionGeneration: bundle.store.budgetSessionGeneration,
                scope: .spending, querySignature: TransactionFeedQuery().signature
            ),
            intent: action == .delete ? .delete : .categorize(categoryID: "utilities"),
            selections: [try #require(TransactionSelectionIdentity(transactionID: "txn", familyRootID: "txn", role: .root))]
        )
        _ = try await commands.commitTransactionBatch(review: review, authorization: review.authorization)
    }

    /// The log as an older version left it, opened by this one.
    private func reopenAsRecordedByAnOlderVersion(_ bundle: Bundle) async throws {
        try await sql(bundle, "ALTER TABLE actualist_action_log DROP COLUMN lock_baseline_json")
        bundle.store.closeOpenBudget()
        _ = try await bundle.store.openCachedBudget(bundle.budget)
    }

    private func splitParentID(_ bundle: Bundle) async throws -> String? {
        try await bundle.store.requireDatabase(for: budgetID).queue.read { db in
            try String.fetchOne(db, sql: "SELECT id FROM transactions WHERE is_parent = 1 AND tombstone = 0")
        }
    }

    /// Another client's split of a simple row; the lines take the row's cleared and locked state.
    private func peerSplits(_ id: String, into lines: [String], locked: Bool, _ bundle: Bundle) async throws {
        try await peerWrites(bundle, [("transactions", id, "is_parent", .bool(true)), ("transactions", id, "category", .null)]
            + lines.flatMap { line -> [(dataset: String, row: String, column: String, value: LocalFirstSyncValue)] in [
                ("transactions", line, "acct", .string("checking")), ("transactions", line, "date", .int(20_260_703)),
                ("transactions", line, "amount", .int(-6_000)), ("transactions", line, "isChild", .bool(true)),
                ("transactions", line, "parent_id", .string(id)), ("transactions", line, "cleared", .bool(true)),
                ("transactions", line, "reconciled", .bool(locked)),
            ] })
    }

    /// Another client's Done, as its messages arrive in a sync.
    private func peerReconciles(_ bundle: Bundle, locking ids: [String], accountID: String = "checking") async throws {
        let date = String(Int64(Date().timeIntervalSince1970 * 1_000) + 1)
        try await peerWrites(
            bundle,
            ids.map { ("transactions", $0, "reconciled", .bool(true)) }
                + [("accounts", accountID, "last_reconciled", .string(date))]
        )
    }

    /// Another client's cells, as they arrive in a sync.
    func peerWrites(
        _ bundle: LocalFirstActualStoreTests.OpenedWritableStoreBundle,
        _ cells: [(dataset: String, row: String, column: String, value: LocalFirstSyncValue)]
    ) async throws {
        // Later than anything stored, so the peer's write wins as a newer one does.
        let database = try bundle.store.requireDatabase(for: budgetID)
        let newest = try await database.queue.read { db in
            try String.fetchOne(db, sql: "SELECT MAX(timestamp) FROM messages_crdt")
        }
        let stored = newest.flatMap { SyncTimestamp.wallTimeDate(from: String($0.prefix(24))) } ?? .distantPast
        let wallTime = SyncTimestamp.wallTimeString(for: max(Date(), stored).addingTimeInterval(1))
        let messages = cells.enumerated().map { index, cell in
            ActualSyncDecodedMessage(
                timestamp: "\(wallTime)-\(String(format: "%04X", index))-00000000000000ff",
                dataset: cell.dataset, row: cell.row, column: cell.column, serializedValue: cell.value.serialized
            )
        }
        let result = try await database.applyRemoteSyncMessagesTrackingInserts(messages)
        try #require(result.appliedMessageCount == cells.count)
    }

    private func undoCandidate(_ store: LocalFirstActualStore) async throws -> BudgetActionRecord? {
        BudgetActionUndoOrder.undoCandidate(in: try await store.history.recentBudgetActions(budgetID: budgetID))
    }

    private func preview(_ record: BudgetActionRecord, _ store: LocalFirstActualStore) async throws -> BudgetActionUndoPreview {
        try await store.history.budgetActionUndoPreview(actionID: record.id, budgetID: budgetID)
    }

    private func undo(_ record: BudgetActionRecord, _ store: LocalFirstActualStore) async throws {
        try await store.history.undoBudgetActionAndRefresh(actionID: record.id, budgetID: budgetID)
    }

    /// The review and the commit both refuse, and nothing is written.
    private func expectRefused(_ record: BudgetActionRecord, _ block: BudgetActionUndoBlock, bundle: Bundle) async throws {
        let before = try await state(bundle)
        #expect(try await preview(record, bundle.store).block == block)
        await #expect(throws: LocalFirstError.actionUndoBlocked(block.userFacingReason)) {
            try await undo(record, bundle.store)
        }
        #expect(try await state(bundle) == before)
    }

    // MARK: State

    private struct StoredState: Equatable {
        /// id, amount, category, cleared, reconciled, tombstone.
        let rows: [String]
        let clearedBalance: Int
        let lastReconciled: String?
        let history: [String]
        let messages: Int
        let outbox: Int
        let clock: HybridLogicalClock?
    }

    private func state(_ bundle: Bundle) async throws -> StoredState {
        let database = try bundle.store.requireDatabase(for: budgetID)
        let clearedBalance = try await bundle.store.reconciliation.accountReconciliationSnapshot(
            budgetID: budgetID, accountID: "checking"
        ).clearedBalance
        let history = try await bundle.store.history.recentBudgetActions(budgetID: budgetID)
            .map { "\($0.kind.rawValue)|\($0.status.rawValue)" }
        let clock = await database.localClock
        return try await database.queue.read { db in
            StoredState(
                rows: try String.fetchAll(db, sql: """
                    SELECT id || '|' || amount || '|' || COALESCE(category, '-') || '|' || COALESCE(cleared, 0) || '|'
                           || COALESCE(reconciled, 0) || '|' || COALESCE(tombstone, 0)
                    FROM transactions ORDER BY id
                    """),
                clearedBalance: clearedBalance,
                lastReconciled: try String.fetchOne(db, sql: "SELECT last_reconciled FROM accounts WHERE id = 'checking'"),
                history: history,
                messages: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM messages_crdt") ?? 0,
                outbox: try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM actualist_outbox") ?? 0,
                clock: clock
            )
        }
    }

    private func date(of id: String, _ bundle: Bundle) async throws -> Int? {
        try await bundle.store.requireDatabase(for: budgetID).queue.read { db in
            try Int.fetchOne(db, sql: "SELECT date FROM transactions WHERE id = ?", arguments: [id])
        }
    }

    private func sql(_ bundle: Bundle, _ statement: String) async throws {
        try await bundle.store.requireDatabase(for: budgetID).queue.write { db in try db.execute(sql: statement) }
    }
}
