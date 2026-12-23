import Foundation
import GRDB
import Testing
@testable import Actualist

@MainActor
@Suite("Budget database schedule posting")
struct BudgetDatabaseSchedulePostingTests {
    private let support = LocalFirstActualStoreTests()

    @Test func scheduledPostPersistsScheduleIdentityOutboxAndHistoryInOneCommit() async throws {
        let fixture = try await makeFixture()
        let review = try await ScheduleReviewSQL.scheduleMutationReview(budgetID: "budget", scheduleID: "rent", in: fixture.database)

        let receipt = try await SchedulePostingSQL.postScheduleOccurrence(
            review: review,
            draft: draft(),
            transactionID: "posted",
            postedDayID: Self.today,
            asOf: Self.today,
            now: Self.noon,
            in: fixture.database
        ).outcome

        #expect(receipt.transactionID == "posted")
        #expect(receipt.appliedMessageCount > 0)
        #expect(try readInt("SELECT COUNT(*) FROM transactions WHERE id = 'posted'", fixture.url) == 1)
        #expect(try readInt("SELECT COUNT(*) FROM transactions WHERE id = 'posted' AND schedule = 'rent'", fixture.url) == 1)
        #expect(try readInt("SELECT COUNT(*) FROM actualist_outbox", fixture.url) == receipt.appliedMessageCount)
        #expect(try await ScheduleSQL.fetchSchedules(budgetID: "budget", today: Self.today, in: fixture.database)
            .detail(id: "rent")?.status == .paid)

        await #expect(throws: SchedulePostingRefusal.self) {
            try await SchedulePostingSQL.postScheduleOccurrence(
                review: review,
                draft: draft(),
                transactionID: "duplicate",
                postedDayID: Self.today,
                asOf: Self.today,
                now: Self.noon,
                in: fixture.database
            )
        }
        #expect(try readInt("SELECT COUNT(*) FROM transactions WHERE schedule = 'rent'", fixture.url) == 1)
    }

    @Test func alreadyPaidAndStaleReviewedRuleAreRejectedWithoutWrites() async throws {
        let paid = try await makeFixture(extraSQL: """
            INSERT INTO transactions (id, acct, date, amount, category, tombstone, schedule)
            VALUES ('peer-posted', 'checking', \(Self.packedToday), -10000, NULL, 0, 'rent');
            """)
        let paidReview = try await ScheduleReviewSQL.scheduleMutationReview(budgetID: "budget", scheduleID: "rent", in: paid.database)
        let before = try readInt("SELECT COUNT(*) FROM messages_crdt", paid.url)
        await #expect(throws: SchedulePostingRefusal.self) {
            try await SchedulePostingSQL.postScheduleOccurrence(
                review: paidReview, draft: draft(), transactionID: "duplicate",
                postedDayID: Self.today, asOf: Self.today, now: Self.noon,
                in: paid.database
            )
        }
        #expect(try readInt("SELECT COUNT(*) FROM messages_crdt", paid.url) == before)
        #expect(try readInt("SELECT COUNT(*) FROM transactions WHERE id = 'duplicate'", paid.url) == 0)

        let stale = try await makeFixture()
        let review = try await ScheduleReviewSQL.scheduleMutationReview(budgetID: "budget", scheduleID: "rent", in: stale.database)
        try execute(stale.url, sql: "UPDATE rules SET actions = '[{\"op\":\"link-schedule\",\"value\":\"rent\",\"remote\":true}]' WHERE id = 'rent-rule'")
        let staleBefore = try readInt("SELECT COUNT(*) FROM messages_crdt", stale.url)
        await #expect(throws: ScheduleMutationCommandError.self) {
            try await SchedulePostingSQL.postScheduleOccurrence(
                review: review, draft: draft(), transactionID: "stale",
                postedDayID: Self.today, asOf: Self.today, now: Self.noon,
                in: stale.database
            )
        }
        #expect(try readInt("SELECT COUNT(*) FROM messages_crdt", stale.url) == staleBefore)
    }

    @Test func draftDateMismatchThrowsTypedRefusalWithoutInternalText() async throws {
        let fixture = try await makeFixture()
        let review = try await ScheduleReviewSQL.scheduleMutationReview(budgetID: "budget", scheduleID: "rent", in: fixture.database)
        var mismatched = draft()
        mismatched = TransactionDraft(
            accountID: mismatched.accountID,
            date: Calendar.current.date(byAdding: .day, value: -1, to: Self.date)!,
            amountMinorUnits: mismatched.amountMinorUnits,
            payeeID: nil, payeeName: "", categoryID: nil, notes: nil,
            cleared: false, isTransfer: false, scheduleID: "rent"
        )
        let before = try readInt("SELECT COUNT(*) FROM messages_crdt", fixture.url)

        await #expect(throws: SchedulePostingRefusal.draftMismatch) {
            try await SchedulePostingSQL.postScheduleOccurrence(
                review: review, draft: mismatched, transactionID: "mismatch",
                postedDayID: Self.today, asOf: Self.today, now: Self.noon,
                in: fixture.database
            )
        }

        #expect(SchedulePostingRefusal.draftMismatch.errorDescription?.contains("local-first write") == false)
        #expect(try readInt("SELECT COUNT(*) FROM messages_crdt", fixture.url) == before)
    }

    /// A rule that points at a deleted category is a liveness failure the user can
    /// fix, not a budget-layout gap.
    @Test func ruleSettingTombstonedCategoryRefusesAsReferencedRowUnavailable() async throws {
        let fixture = try await makeFixture(extraSQL: """
            INSERT INTO categories VALUES ('gone', 'Gone', 'group', 0, 0, 1, 2);
            INSERT INTO rules VALUES (
                'gone-category-rule', 'normal',
                '[{"op":"is","field":"account","value":"checking"},{"op":"is","field":"amount","value":-10000}]',
                '[{"op":"set","field":"category","value":"gone","type":"id"}]', 'and', 0
            );
            """)
        let review = try await ScheduleReviewSQL.scheduleMutationReview(budgetID: "budget", scheduleID: "rent", in: fixture.database)
        let messagesBefore = try readInt("SELECT COUNT(*) FROM messages_crdt", fixture.url)

        await #expect(throws: SchedulePostingRefusal.referencedRowUnavailable) {
            try await SchedulePostingSQL.postScheduleOccurrence(
                review: review, draft: draft(), transactionID: "gone-category",
                postedDayID: Self.today, asOf: Self.today, now: Self.noon,
                in: fixture.database
            )
        }

        #expect(try readInt("SELECT COUNT(*) FROM messages_crdt", fixture.url) == messagesBefore)
        #expect(try readInt("SELECT COUNT(*) FROM transactions WHERE id = 'gone-category'", fixture.url) == 0)
    }

    // The bank oracle checks destination visibility. Scheduled posts also attach the occurrence.
    @Test(arguments: [true, false])
    func scheduledTransferRequiresALiveDestination(deleted: Bool) async throws {
        let fixture = try await makeFixture(extraSQL: deleted
            ? "UPDATE accounts SET tombstone = 1 WHERE id = 'credit';"
            : "UPDATE accounts SET closed = 1 WHERE id = 'credit';")
        let review = try await ScheduleReviewSQL.scheduleMutationReview(budgetID: "budget", scheduleID: "rent", in: fixture.database)
        let transfer = TransactionDraft(
            accountID: "checking", date: Self.date, amountMinorUnits: -10_000,
            payeeID: "xfer-credit", payeeName: "", categoryID: nil, notes: nil,
            cleared: false, isTransfer: true, scheduleID: "rent"
        )
        _ = try await SchedulePostingSQL.postScheduleOccurrence(
            review: review, draft: transfer, transactionID: "source",
            postedDayID: Self.today, asOf: Self.today, now: Self.noon, in: fixture.database
        )
        #expect(try readInt("SELECT COUNT(*) FROM transactions WHERE id = 'source' AND description = 'xfer-credit' AND schedule = 'rent'", fixture.url) == 1)
        #expect(try readInt("SELECT COUNT(*) FROM transactions WHERE transferred_id = 'source' AND schedule = 'rent'", fixture.url) == (deleted ? 0 : 1))
    }

    @Test func referencedRowRefusalCopyIsActionableAndHidesInternalText() {
        let message = SchedulePostingRefusal.referencedRowUnavailable.errorDescription ?? ""
        #expect(message.contains("rule") && message.contains("account"))
        #expect(!message.contains("local-first write"))
    }

    @Test func concurrentSameClientPostsCommitAtMostOneOccurrence() async throws {
        let fixture = try await makeFixture()
        let review = try await ScheduleReviewSQL.scheduleMutationReview(budgetID: "budget", scheduleID: "rent", in: fixture.database)
        let first = Task {
            try await SchedulePostingSQL.postScheduleOccurrence(
                review: review, draft: draft(), transactionID: "first",
                postedDayID: Self.today, asOf: Self.today, now: Self.noon,
                in: fixture.database
            )
        }
        let second = Task {
            try await SchedulePostingSQL.postScheduleOccurrence(
                review: review, draft: draft(), transactionID: "second",
                postedDayID: Self.today, asOf: Self.today, now: Self.noon,
                in: fixture.database
            )
        }
        let firstSucceeded = (try? await first.value) != nil
        let secondSucceeded = (try? await second.value) != nil

        #expect(firstSucceeded != secondSucceeded)
        #expect(try readInt("SELECT COUNT(*) FROM transactions WHERE schedule = 'rent'", fixture.url) == 1)
    }

    @Test func commitUsesLatestMatchingRuleAndKeepsOccurrenceSeparateFromRuleChangedMonth() async throws {
        let shiftedDate = Self.nextMonthDay
        let fixture = try await makeFixture(extraSQL: """
            INSERT INTO categories VALUES ('utilities', 'Utilities', 'group', 0, 0, 0, 2);
            INSERT INTO rules VALUES (
                'date-shift-rule', 'normal',
                '[{"op":"is","field":"account","value":"checking"},{"op":"is","field":"amount","value":-10000}]',
                '[{"op":"set","field":"date","value":"\(shiftedDate)"}]', 'and', 0
            );
            INSERT INTO rules VALUES (
                'mutable-category-rule', 'normal',
                '[{"op":"is","field":"account","value":"checking"},{"op":"is","field":"amount","value":-10000}]',
                '[{"op":"set","field":"category","value":"groceries","type":"id"}]', 'and', 0
            );
            """)
        let review = try await ScheduleReviewSQL.scheduleMutationReview(budgetID: "budget", scheduleID: "rent", in: fixture.database)
        let baseDraft = draft()
        let oldPreview = try await RulePreviewSQL.previewRules(for: baseDraft, in: fixture.database)
        #expect(oldPreview.categoryID == "groceries")
        #expect(oldPreview.date.map(Self.dayID) == shiftedDate)
        try execute(
            fixture.url,
            sql: "UPDATE rules SET actions = '[{\"op\":\"set\",\"field\":\"category\",\"value\":\"utilities\",\"type\":\"id\"}]' WHERE id = 'mutable-category-rule'"
        )

        let receipt = try await SchedulePostingSQL.postScheduleOccurrence(
            review: review, draft: baseDraft, transactionID: "rule-changed",
            postedDayID: Self.today, asOf: Self.today, now: Self.noon,
            in: fixture.database
        ).outcome

        #expect(receipt.occurrenceDayID == Self.today)
        #expect(receipt.postedDayID == shiftedDate)
        #expect(receipt.affectedMonthIDs == [String(shiftedDate.prefix(7))])
        let packedShiftedDate = Int(shiftedDate.replacingOccurrences(of: "-", with: ""))!
        #expect(try readInt("SELECT COUNT(*) FROM transactions WHERE id = 'rule-changed' AND category = 'utilities' AND date = \(packedShiftedDate)", fixture.url) == 1)
        // Actual's schedule status query uses a lower date bound, not an
        // occurrence-date upper bound; a rule-shifted later transaction pays it.
        #expect(try await ScheduleSQL.fetchSchedules(budgetID: "budget", today: Self.today, in: fixture.database)
            .detail(id: "rent")?.status == .paid)
    }

    @Test(arguments: [false, true])
    func earlyOneTimePostCompletesAndCanBeUndone(onScheduledDate: Bool) async throws {
        let occurrence = Self.dayID(afterToday: 3)
        let fixture = try await makeFixture(extraSQL: Self.moveNextDateSQL(to: occurrence))
        let review = try await ScheduleReviewSQL.scheduleMutationReview(budgetID: "budget", scheduleID: "rent", in: fixture.database)
        let historyBefore = try readOptionalTableCount("actualist_action_log", fixture.url) ?? 0

        let postDay = onScheduledDate ? occurrence : Self.today
        let receipt = try await SchedulePostingSQL.postScheduleOccurrence(
            review: review, draft: draft(on: postDay), transactionID: "early-post",
            postedDayID: postDay, asOf: Self.today, now: Self.noon,
            in: fixture.database
        ).outcome

        #expect(receipt.occurrenceDayID == occurrence)
        #expect(receipt.postedDayID == postDay)
        #expect(try readInt("SELECT COUNT(*) FROM transactions WHERE id = 'early-post' AND schedule = 'rent'", fixture.url) == 1)
        #expect(try readInt("SELECT COUNT(*) FROM actualist_outbox", fixture.url) == receipt.appliedMessageCount)
        #expect(try readOptionalTableCount("actualist_action_log", fixture.url) == historyBefore + 1)
        #expect(try await ScheduleSQL.fetchSchedules(budgetID: "budget", today: Self.today, in: fixture.database)
            .detail(id: "rent")?.status == .completed)

        let saved = try await ActionLogStorageSQL.actionLogRecord(id: "early-post", in: fixture.database)
        let record = try #require(saved)
        _ = try await fixture.database.commitActionUndo(record: record, now: Self.noon)
        #expect(try readInt("SELECT tombstone FROM transactions WHERE id = 'early-post'", fixture.url) == 1)
        #expect(try await ScheduleSQL.fetchSchedules(budgetID: "budget", today: Self.today, in: fixture.database)
            .detail(id: "rent")?.status == .upcoming)
    }

    @Test func farFuturePostRefusesStaleRepeatAndUndoAfterScheduleEdit() async throws {
        let occurrence = Self.dayID(afterToday: 40)
        let fixture = try await makeFixture(extraSQL: Self.moveNextDateSQL(to: occurrence))
        let initial = try await ScheduleSQL.fetchSchedules(budgetID: "budget", today: Self.today, in: fixture.database)
        #expect(initial.detail(id: "rent")?.status == .scheduled)
        let review = try await ScheduleReviewSQL.scheduleMutationReview(budgetID: "budget", scheduleID: "rent", in: fixture.database)

        let today = try await SchedulePostingSQL.postScheduleOccurrence(
            review: review, draft: draft(), transactionID: "far-today",
            postedDayID: Self.today, asOf: Self.today, now: Self.noon,
            in: fixture.database
        ).outcome
        #expect(today.postedDayID == Self.today)
        #expect(try await ScheduleSQL.fetchSchedules(budgetID: "budget", today: Self.today, in: fixture.database)
            .detail(id: "rent")?.status == .completed)

        await #expect(throws: ScheduleMutationCommandError.reviewChanged) {
            try await SchedulePostingSQL.postScheduleOccurrence(
                review: review, draft: draft(on: occurrence), transactionID: "far-date",
                postedDayID: occurrence, asOf: Self.today, now: Self.noon, in: fixture.database
            )
        }
        let completedReview = try await ScheduleReviewSQL.scheduleMutationReview(budgetID: "budget", scheduleID: "rent", in: fixture.database)
        await #expect(throws: SchedulePostingRefusal.occurrenceUnavailable) {
            try await SchedulePostingSQL.postScheduleOccurrence(
                review: completedReview, draft: draft(), transactionID: "completed",
                postedDayID: Self.today, asOf: Self.today, now: Self.noon,
                in: fixture.database
            )
        }
        #expect(try readInt("SELECT COUNT(*) FROM transactions WHERE schedule = 'rent'", fixture.url) == 1)

        let saved = try await ActionLogStorageSQL.actionLogRecord(id: "far-today", in: fixture.database)
        let record = try #require(saved)
        try execute(fixture.url, sql: Self.moveNextDateSQL(to: Self.dayID(afterToday: 50)))
        let preview = try await ActionLogSQL.actionUndoPreview(record: record, in: fixture.database)
        #expect(preview.block == .transactionCommandChanged)
        await #expect(throws: LocalFirstError.self) {
            try await fixture.database.commitActionUndo(record: record, now: Self.noon)
        }
        #expect(try readInt("SELECT tombstone FROM transactions WHERE id = 'far-today'", fixture.url) == 0)
    }

    @Test func approximateManualPostingAtTwoDayLookbackBoundaryIsAccepted() async throws {
        let occurrence = Self.dayID(afterToday: 2)
        let fixture = try await makeFixture(extraSQL: Self.approximateDateSQL(occurrence: occurrence))
        let review = try await ScheduleReviewSQL.scheduleMutationReview(budgetID: "budget", scheduleID: "rent", in: fixture.database)

        let receipt = try await SchedulePostingSQL.postScheduleOccurrence(
            review: review, draft: draft(), transactionID: "approximate-boundary",
            postedDayID: Self.today, asOf: Self.today, now: Self.noon,
            in: fixture.database
        ).outcome

        #expect(receipt.occurrenceDayID == occurrence)
        #expect(receipt.postedDayID == Self.today)
        #expect(try await ScheduleSQL.fetchSchedules(budgetID: "budget", today: Self.today, in: fixture.database)
            .detail(id: "rent")?.status == .completed)

        let messagesAfterPost = try readInt("SELECT COUNT(*) FROM messages_crdt", fixture.url)
        await #expect(throws: ScheduleMutationCommandError.reviewChanged) {
            try await SchedulePostingSQL.postScheduleOccurrence(
                review: review, draft: draft(), transactionID: "approximate-repeat",
                postedDayID: Self.today, asOf: Self.today, now: Self.noon,
                in: fixture.database
            )
        }
        #expect(try readInt("SELECT COUNT(*) FROM transactions WHERE schedule = 'rent'", fixture.url) == 1)
        #expect(try readInt("SELECT COUNT(*) FROM messages_crdt", fixture.url) == messagesAfterPost)
    }

    @Test func splitGraphAndTransferScheduleCoverageArePreserved() async throws {
        let splitFixture = try await makeFixture(extraSQL: """
            INSERT INTO categories VALUES ('utilities', 'Utilities', 'group', 0, 0, 0, 2);
            """)
        let splitReview = try await ScheduleReviewSQL.scheduleMutationReview(budgetID: "budget", scheduleID: "rent", in: splitFixture.database)
        let split = TransactionDraft(
            accountID: "checking", date: Self.date, amountMinorUnits: -10_000,
            payeeID: nil, payeeName: "", categoryID: nil, notes: "memo",
            cleared: false, isTransfer: false, isParent: true,
            splits: [TransactionSplitDraft(id: nil, categoryID: "groceries", categoryName: nil, amountMinorUnits: -4_000),
                     TransactionSplitDraft(id: nil, categoryID: "utilities", categoryName: nil, amountMinorUnits: -6_000)],
            scheduleID: "rent"
        )
        _ = try await SchedulePostingSQL.postScheduleOccurrence(
            review: splitReview, draft: split, transactionID: "split-parent",
            postedDayID: Self.today, asOf: Self.today, now: Self.noon,
            in: splitFixture.database
        )
        #expect(try readInt("SELECT COUNT(*) FROM transactions WHERE id = 'split-parent' AND schedule = 'rent'", splitFixture.url) == 1)
        #expect(try readInt("SELECT COUNT(*) FROM transactions WHERE parent_id = 'split-parent' AND schedule IS NOT NULL", splitFixture.url) == 0)

        let transferFixture = try await makeFixture()
        let transferReview = try await ScheduleReviewSQL.scheduleMutationReview(budgetID: "budget", scheduleID: "rent", in: transferFixture.database)
        let transfer = TransactionDraft(
            accountID: "checking", date: Self.date, amountMinorUnits: -10_000,
            payeeID: "xfer-credit", payeeName: "Credit Card", categoryID: nil, notes: nil,
            cleared: false, isTransfer: true, scheduleID: "rent"
        )
        _ = try await SchedulePostingSQL.postScheduleOccurrence(
            review: transferReview, draft: transfer, transactionID: "transfer-source",
            postedDayID: Self.today, asOf: Self.today, now: Self.noon,
            in: transferFixture.database
        )
        #expect(try readInt("SELECT COUNT(*) FROM transactions WHERE id = 'transfer-source' AND schedule = 'rent'", transferFixture.url) == 1)
        #expect(try readInt("SELECT COUNT(*) FROM transactions WHERE transferred_id = 'transfer-source' AND schedule = 'rent'", transferFixture.url) == 1)

        let reassignedTransferFixture = try await makeFixture(extraSQL: """
            INSERT INTO rules VALUES (
                'unowned-counterpart-relink', 'post',
                '[{"op":"is","field":"account","value":"credit"},{"op":"is","field":"amount","value":10000},{"op":"is","field":"date","value":"\(Self.today)"}]',
                '[{"op":"link-schedule","value":"counterpart-schedule"}]', 'and', 0
            );
            """)
        // Another live schedule's rule is skipped for an attached transaction.
        // An unowned post-stage rule instead relinks after rent's forced rule.
        let reassignedReview = try await ScheduleReviewSQL.scheduleMutationReview(budgetID: "budget", scheduleID: "rent", in: reassignedTransferFixture.database)
        let transferMessagesBefore = try readInt("SELECT COUNT(*) FROM messages_crdt", reassignedTransferFixture.url)
        let transferRowsBefore = try readInt("SELECT COUNT(*) FROM transactions", reassignedTransferFixture.url)
        let transferOutboxBefore = try readOptionalTableCount("actualist_outbox", reassignedTransferFixture.url)
        let transferHistoryBefore = try readOptionalTableCount("actualist_action_log", reassignedTransferFixture.url)
        let transferClockBefore = await reassignedTransferFixture.database.localClock
        let errorMessage = try await rejectionMessage {
            try await SchedulePostingSQL.postScheduleOccurrence(
                review: reassignedReview, draft: transfer, transactionID: "reassigned-transfer",
                postedDayID: Self.today, asOf: Self.today, now: Self.noon,
                in: reassignedTransferFixture.database
            ).outcome
        }
        #expect(errorMessage.contains("changed the transaction's schedule link"))
        #expect(try readInt("SELECT COUNT(*) FROM messages_crdt", reassignedTransferFixture.url) == transferMessagesBefore)
        #expect(try readInt("SELECT COUNT(*) FROM transactions WHERE id = 'reassigned-transfer'", reassignedTransferFixture.url) == 0)
        #expect(try readInt("SELECT COUNT(*) FROM transactions", reassignedTransferFixture.url) == transferRowsBefore)
        #expect(try readOptionalTableCount("actualist_outbox", reassignedTransferFixture.url) == transferOutboxBefore)
        #expect(try readOptionalTableCount("actualist_action_log", reassignedTransferFixture.url) == transferHistoryBefore)
        #expect(await reassignedTransferFixture.database.localClock == transferClockBefore)
    }

    @Test func graphFailureRollsBackTransactionMessagesOutboxAndHistory() async throws {
        let fixture = try await makeFixture()
        let review = try await ScheduleReviewSQL.scheduleMutationReview(budgetID: "budget", scheduleID: "rent", in: fixture.database)
        try execute(fixture.url, sql: """
            CREATE TRIGGER reject_schedule_post BEFORE INSERT ON transactions
            WHEN NEW.id = 'posted'
            BEGIN SELECT RAISE(ABORT, 'post rejected'); END;
            """)
        let before = try readInt("SELECT COUNT(*) FROM messages_crdt", fixture.url)

        await #expect(throws: LocalFirstError.self) {
            try await SchedulePostingSQL.postScheduleOccurrence(
                review: review, draft: draft(), transactionID: "posted",
                postedDayID: Self.today, asOf: Self.today, now: Self.noon,
                in: fixture.database
            )
        }

        #expect(try readInt("SELECT COUNT(*) FROM messages_crdt", fixture.url) == before)
        #expect(try readInt("SELECT COUNT(*) FROM transactions WHERE id = 'posted'", fixture.url) == 0)
        #expect(try readInt("SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = 'actualist_outbox'", fixture.url) == 0)
    }

    private struct Fixture {
        let url: URL
        let database: BudgetDatabase
    }

    private func makeFixture(extraSQL: String = "") async throws -> Fixture {
        let scheduleSQL = """
            ALTER TABLE transactions ADD COLUMN schedule TEXT;
            ALTER TABLE transactions ADD COLUMN description TEXT;
            ALTER TABLE transactions ADD COLUMN notes TEXT;
            ALTER TABLE transactions ADD COLUMN cleared INTEGER;
            ALTER TABLE transactions ADD COLUMN transferred_id TEXT;
            ALTER TABLE transactions ADD COLUMN isChild INTEGER;
            INSERT INTO accounts VALUES ('credit', 'Credit Card', 0, 0, 0, 2);
            CREATE TABLE payees (id TEXT PRIMARY KEY, name TEXT, transfer_acct TEXT, tombstone INTEGER);
            INSERT INTO payees VALUES ('xfer-credit', '', 'credit', 0);
            INSERT INTO payees VALUES ('xfer-checking', '', 'checking', 0);
            CREATE TABLE rules (
                id TEXT PRIMARY KEY, stage TEXT, conditions TEXT, actions TEXT,
                conditions_op TEXT DEFAULT 'and', tombstone INTEGER DEFAULT 0
            );
            CREATE TABLE schedules (
                id TEXT PRIMARY KEY, rule TEXT, name TEXT, completed INTEGER DEFAULT 0,
                posts_transaction INTEGER DEFAULT 0, custom_upcoming_length TEXT,
                sort_order REAL, tombstone INTEGER DEFAULT 0
            );
            CREATE TABLE schedules_next_date (
                id TEXT PRIMARY KEY, schedule_id TEXT, local_next_date INTEGER,
                local_next_date_ts INTEGER, base_next_date INTEGER, base_next_date_ts INTEGER,
                tombstone INTEGER DEFAULT 0
            );
            CREATE TABLE preferences (id TEXT PRIMARY KEY, value TEXT);
            INSERT INTO preferences VALUES ('upcomingScheduledTransactionLength', '7');
            INSERT INTO rules VALUES (
                'rent-rule', 'normal',
                '[{"op":"is","field":"account","value":"checking"},{"op":"is","field":"amount","value":-10000},{"op":"is","field":"date","value":"\(Self.today)"}]',
                '[{"op":"link-schedule","value":"rent"}]', 'and', 0
            );
            INSERT INTO schedules VALUES ('rent', 'rent-rule', 'Rent', 0, 0, NULL, 1, 0);
            INSERT INTO schedules_next_date VALUES ('rent-next', 'rent', \(Self.packedToday), 100, \(Self.packedToday), 100, 0);
            \(extraSQL)
            """
        let url = try support.makeSQLiteFixture(extraSQL: scheduleSQL)
        return Fixture(url: url, database: try await TestDatabaseFixtures.openedDatabase(at: url, localNodeID: "schedule-post-node"))
    }

    private func draft(on dayID: String = Self.today) -> TransactionDraft {
        TransactionDraft(
            accountID: "checking", date: Self.date(of: dayID), amountMinorUnits: -10_000,
            payeeID: nil, payeeName: "", categoryID: nil, notes: nil,
            cleared: false, isTransfer: false, scheduleID: "rent"
        )
    }

    private static var date: Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        let parts = today.split(separator: "-").compactMap { Int($0) }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))!
    }

    private static var packedToday: Int { Int(today.replacingOccurrences(of: "-", with: ""))! }
    private static var today: String { TestLocalDay.today() }
    private static var noon: Date { date }

    private static func dayID(_ date: Date) -> String {
        TestLocalDay.dayID(date)
    }

    private static var nextMonthDay: String {
        let calendar = Calendar.actualScheduleGregorian
        let date = ActualScheduleRecurrence.date(from: today, calendar: calendar)!
        let next = calendar.date(byAdding: .month, value: 1, to: date)!
        return ActualScheduleRecurrence.dayID(from: next, calendar: calendar)
    }

    private static func dayID(afterToday offset: Int) -> String {
        let calendar = Calendar.actualScheduleGregorian
        let date = ActualScheduleRecurrence.date(from: today, calendar: calendar)!
        let shifted = calendar.date(byAdding: .day, value: offset, to: date)!
        return ActualScheduleRecurrence.dayID(from: shifted, calendar: calendar)
    }

    private static func packedDay(_ dayID: String) -> Int {
        Int(dayID.replacingOccurrences(of: "-", with: ""))!
    }

    private static func moveNextDateSQL(to occurrence: String) -> String {
        """
        UPDATE schedules_next_date
        SET local_next_date = \(packedDay(occurrence)), base_next_date = \(packedDay(occurrence))
        WHERE schedule_id = 'rent';
        UPDATE rules SET conditions = REPLACE(conditions, '\(today)', '\(occurrence)') WHERE id = 'rent-rule';
        """
    }

    private static func date(of dayID: String) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .autoupdatingCurrent
        let parts = dayID.split(separator: "-").compactMap { Int($0) }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: 12))!
    }

    private static func approximateDateSQL(occurrence: String) -> String {
        """
        UPDATE rules SET conditions = '[{"op":"is","field":"account","value":"checking"},{"op":"is","field":"amount","value":-10000},{"op":"isapprox","field":"date","value":"\(occurrence)"}]'
        WHERE id = 'rent-rule';
        UPDATE schedules_next_date
        SET local_next_date = \(packedDay(occurrence)), base_next_date = \(packedDay(occurrence))
        WHERE schedule_id = 'rent';
        """
    }

    private func execute(_ url: URL, sql: String) throws {
        let queue = try DatabaseQueue(path: url.path)
        try queue.write { db in try db.execute(sql: sql) }
    }

    private func readInt(_ sql: String, _ url: URL) throws -> Int {
        let queue = try DatabaseQueue(path: url.path)
        return try queue.readSync { db in try Int.fetchOne(db, sql: sql) ?? -1 }
    }

    private func readOptionalTableCount(_ table: String, _ url: URL) throws -> Int? {
        guard try readInt(
            "SELECT COUNT(*) FROM sqlite_master WHERE type = 'table' AND name = '\(table)'", url
        ) > 0 else { return nil }
        return try readInt("SELECT COUNT(*) FROM \(table)", url)
    }

    private func rejectionMessage(
        operation: () async throws -> SchedulePostingWriteReceipt
    ) async throws -> String {
        do {
            _ = try await operation()
        } catch let refusal as SchedulePostingRefusal {
            return try #require(refusal.errorDescription)
        }
        throw SchedulePostingTestFailure.expectedRejection
    }
}

private enum SchedulePostingTestFailure: Error {
    case expectedRejection
}
