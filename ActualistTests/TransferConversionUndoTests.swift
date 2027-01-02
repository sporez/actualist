import Foundation
import GRDB
import Testing
@testable import Actualist

/// History undo of an edit that turned a plain transaction into a transfer, for what the oracle cannot
/// see: another device's changes, a bank match on the added row, deleted references, records an older
/// version left and a reopened budget. `UndoOracleReplayTests` compares the undo itself with Actual's.
@MainActor
struct TransferConversionUndoTests {
    private typealias Bundle = LocalFirstActualStoreTests.OpenedWritableStoreBundle

    private let support = LocalFirstActualStoreTests()
    private let peer = ReconciledRowUndoTests()
    private let budgetID = "group-1"

    enum LaterChange: String, CaseIterable, Sendable {
        case addedRowMatchedByBank, addedRowAmount, addedRowDeleted, addedRowSplit, addedRowReconciled
        case note, unlinked, rescheduled, categoryDeleted, accountDeleted

        var block: BudgetActionUndoBlock {
            switch self {
            case .addedRowDeleted: .alreadyTombstoned
            case .addedRowReconciled: .transactionReconciled
            case .categoryDeleted, .accountDeleted: .referencedRowMissing
            case .addedRowMatchedByBank, .addedRowAmount, .addedRowSplit, .note, .unlinked, .rescheduled:
                .transactionChanged
            }
        }
    }

    /// The change arrives after the review said the undo was safe, so the commit has to refuse by itself.
    /// Once it is taken back, the same undo goes through.
    @Test(arguments: LaterChange.allCases)
    func aChangeAfterTheReviewStopsTheUndoUntilItIsTakenBack(_ change: LaterChange) async throws {
        let bundle = try await makeBundle()
        let original = try await liveRows(bundle)
        // Moving the row as well makes the undo restore an account.
        let added = try await convert(bundle, movingTo: change == .accountDeleted ? "savings" : "checking")
        let record = try await newestRecord(bundle)
        #expect(try await preview(record, bundle).isUndoable)

        let cell: (String, String, String, LocalFirstSyncValue, LocalFirstSyncValue) = switch change {
        case .addedRowMatchedByBank: ("transactions", added, "financial_id", .string("bank-1"), .null)
        case .addedRowAmount: ("transactions", added, "amount", .int(1), .int(12_345))
        case .addedRowDeleted: ("transactions", added, "tombstone", .bool(true), .bool(false))
        case .addedRowSplit: ("transactions", added, "is_parent", .bool(true), .bool(false))
        case .addedRowReconciled: ("transactions", added, "reconciled", .bool(true), .bool(false))
        case .note: ("transactions", "txn", "notes", .string("elsewhere"), .null)
        case .unlinked: ("transactions", "txn", "transferred_id", .null, .string(added))
        case .rescheduled: ("transactions", "txn", "schedule", .string("rent"), .null)
        case .categoryDeleted: ("categories", "groceries", "tombstone", .bool(true), .bool(false))
        case .accountDeleted: ("accounts", "checking", "tombstone", .bool(true), .bool(false))
        }
        try await peer.peerWrites(bundle, [(cell.0, cell.1, cell.2, cell.3)])
        let changed = try await liveRows(bundle)

        #expect(try await preview(record, bundle).block == change.block)
        await #expect(throws: LocalFirstError.actionUndoBlocked(change.block.userFacingReason)) {
            try await undo(record, bundle)
        }
        #expect(try await liveRows(bundle) == changed)

        try await peer.peerWrites(bundle, [(cell.0, cell.1, cell.2, cell.4)])
        try await undo(record, bundle)
        #expect(try await liveRows(bundle) == original)
    }

    /// The undo survives the app closing in between, happens once, and frees the older steps behind it.
    @Test func theUndoWorksAfterReopeningAndFreesTheStepBeforeIt() async throws {
        let bundle = try await makeBundle()
        try await support.assignGroceries(bundle.store, budgeted: 61_000)
        let original = try await liveRows(bundle)
        _ = try await convert(bundle)
        let record = try await newestRecord(bundle)
        bundle.store.closeOpenBudget()
        _ = try await bundle.store.openCachedBudget(bundle.budget)

        try await undo(record, bundle)
        #expect(try await liveRows(bundle) == original)
        await #expect(throws: (any Error).self) { try await undo(record, bundle) }
        #expect(try await liveRows(bundle) == original)
        #expect(try await newestRecord(bundle).kind == .assign)
    }

    /// The oracle's edits change only the payee; this one changes every field the editor can.
    @Test func everythingElseTheEditChangedGoesBackToo() async throws {
        let bundle = try await makeBundle()
        let original = try await liveRows(bundle)
        try await edit(
            bundle, accountID: "savings", day: 9, amount: 70_000, payeeID: "xfer-credit", notes: "moved",
            cleared: false, isTransfer: true, scheduleID: "rent"
        )
        #expect(try await strings(bundle, """
            SELECT acct || '|' || date || '|' || amount || '|' || notes || '|' || cleared || '|' || schedule
            FROM transactions WHERE id = 'txn'
            """) == ["savings|20260709|70000|moved|0|rent"])

        try await undo(newestRecord(bundle), bundle)
        #expect(try await liveRows(bundle) == original)
    }

    /// An older version recorded the rows but not the schedule. Without one now the undo is complete; with
    /// one, nothing tells whether the edit linked it.
    @Test(arguments: [nil, "rent"])
    func aRecordFromAnOlderVersionIsUndoableUnlessTheRowHasASchedule(scheduleID: String?) async throws {
        let bundle = try await makeBundle()
        let original = try await liveRows(bundle)
        _ = try await convert(bundle, scheduleID: scheduleID)
        try await bundle.store.requireDatabase(for: budgetID).queue.write { db in
            try db.execute(sql: """
                UPDATE actualist_action_log
                SET inverse_json = json_remove(inverse_json, '$.payload.payload.transferConversion')
                """)
        }
        let record = try await newestRecord(bundle)
        guard case .editTransaction(let edit) = record.inverse else {
            Issue.record("expected an edit")
            return
        }
        #expect(edit.transferConversion == nil)

        guard scheduleID == nil else {
            #expect(try await preview(record, bundle).block == .editNotReversible)
            return
        }
        try await undo(record, bundle)
        #expect(try await liveRows(bundle) == original)
    }

    /// Editing a transfer back into a plain transaction deletes a row, which History does not reverse.
    @Test func turningATransferBackIntoAPlainTransactionIsNotOffered() async throws {
        let bundle = try await makeBundle()
        _ = try await convert(bundle)
        try await edit(bundle, payeeID: "coffee", isTransfer: false)
        #expect(try await preview(newestRecord(bundle), bundle).block == .editNotReversible)
    }

    @Test(arguments: [false, true])
    func historyNamesTheOriginalPayeeAndTheRowThatGoes(privacyEnabled: Bool) async throws {
        let bundle = try await makeBundle()
        _ = try await convert(bundle)
        let record = try await newestRecord(bundle)
        let row = try #require(HistoryRowPresentation.rows(
            from: [record], categoryNames: [:], undoableActionID: record.id, currency: .usd, privacyEnabled: privacyEnabled
        ).first)
        #expect(row.canUndo)
        #expect(!row.detail.contains("Cannot undo"))

        let entries = HistoryRowPresentation.undoReview(
            from: try await preview(record, bundle), records: [record], fallbackSummary: "", categoryNames: [:],
            currency: .usd, privacyEnabled: privacyEnabled
        ).entries
        #expect(entries.map(\.proposedText) == ["Not a transfer", "Deleted"])
        #expect(entries.map(\.name) == [
            privacyEnabled ? PrivacyDisplay.sampleName(for: .payee, id: "Coffee Shop") : "Coffee Shop", "Matching transaction",
        ])
        #expect(entries.map(\.detail) == (privacyEnabled
            ? ["checking", "credit"].map { PrivacyDisplay.sampleName(for: .account, id: $0) } : ["Checking", "Credit Card"]))
        #expect(entries.last?.currentText.contains("123.45") == !privacyEnabled)
    }

    // MARK: Actions

    private func makeBundle() async throws -> Bundle {
        try await support.makeOpenedWritableStoreBundle(additionalFixtureSQL: """
            ALTER TABLE accounts ADD COLUMN last_reconciled TEXT;
            ALTER TABLE transactions ADD COLUMN reconciled INTEGER DEFAULT 0;
            ALTER TABLE transactions ADD COLUMN financial_id TEXT;
            ALTER TABLE transactions ADD COLUMN imported_description TEXT;
            \(LocalFirstActualStoreTests.rentScheduleFixtureSQL(dayID: "2026-09-01"))
            UPDATE transactions SET description = 'coffee', imported_description = 'COFFEE 42', cleared = 1 WHERE id = 'txn';
            """)
    }

    /// Picks Credit Card as the payee of the seeded Coffee Shop row. Returns the added row's ID.
    private func convert(_ bundle: Bundle, movingTo accountID: String = "checking", scheduleID: String? = nil) async throws -> String {
        try await edit(bundle, accountID: accountID, payeeID: "xfer-credit", isTransfer: true, scheduleID: scheduleID)
        return try #require(try await strings(bundle, "SELECT transferred_id FROM transactions WHERE id = 'txn'").first)
    }

    private func edit(
        _ bundle: Bundle, accountID: String = "checking", day: Int = 3, amount: Int? = nil, payeeID: String,
        notes: String? = nil, cleared: Bool = true, isTransfer: Bool, scheduleID: String? = nil
    ) async throws {
        let baseline = try #require(try await bundle.store.transactions.fetchTransaction(budgetID: budgetID, id: "txn"))
        var draft = TransactionDraft(
            accountID: accountID, date: try support.makeDate(year: 2026, month: 7, day: day),
            amountMinorUnits: try amount ?? #require(baseline.amount), payeeID: payeeID, payeeName: "",
            categoryID: nil, notes: notes, cleared: cleared, isTransfer: isTransfer
        )
        draft.scheduleID = scheduleID
        _ = try await bundle.store.transactions.updateTransactionAndRefresh(
            "txn", with: draft, budgetID: budgetID, originalAccountID: baseline.account, originalMonth: "2026-07",
            baseline: baseline, didUpdate: {}
        )
    }

    private func newestRecord(_ bundle: Bundle) async throws -> BudgetActionRecord {
        try #require(BudgetActionUndoOrder.undoCandidate(
            in: try await bundle.store.history.recentBudgetActions(budgetID: budgetID)
        ))
    }

    private func preview(_ record: BudgetActionRecord, _ bundle: Bundle) async throws -> BudgetActionUndoPreview {
        try await bundle.store.history.budgetActionUndoPreview(actionID: record.id, budgetID: budgetID)
    }

    private func undo(_ record: BudgetActionRecord, _ bundle: Bundle) async throws {
        try await bundle.store.history.undoBudgetActionAndRefresh(actionID: record.id, budgetID: budgetID)
    }

    // MARK: State

    /// Every live transaction, whole.
    private func liveRows(_ bundle: Bundle) async throws -> [String] {
        try await bundle.store.requireDatabase(for: budgetID).queue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM transactions WHERE COALESCE(tombstone, 0) = 0 ORDER BY id").map(\.description)
        }
    }

    private func strings(_ bundle: Bundle, _ sql: String) async throws -> [String] {
        try await bundle.store.requireDatabase(for: budgetID).queue.read { try String.fetchAll($0, sql: sql) }
    }
}
