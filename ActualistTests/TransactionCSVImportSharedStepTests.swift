import Foundation
import GRDB
import Testing
@testable import Actualist

/// CSV import runs the same rules and reconcile as Bank Sync: rules before
/// matching and upstream CSV defaults. Actual's modal sends every CSV row as
/// cleared and with no `imported_id`.
@MainActor
struct TransactionCSVImportSharedStepTests {
    private typealias Bundle = LocalFirstActualStoreTests.OpenedWritableStoreBundle

    private static let scheduleDay = "2026-09-30"

    /// `rent` is a posting schedule whose rule links it to a matching row.
    /// `rule-*` rows are user rules keyed on the imported payee text.
    private static let fixtureSQL = TransactionCSVImportRevalidationTests.fixtureSQL + """
        ALTER TABLE transactions ADD COLUMN schedule TEXT;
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
            '[{"op":"is","field":"account","value":"checking"},{"op":"is","field":"amount","value":-10000},{"op":"is","field":"date","value":"2026-09-30"}]',
            '[{"op":"link-schedule","value":"rent"}]', 'and', 0
        );
        INSERT INTO schedules VALUES ('rent', 'rent-rule', 'Rent', 0, 1, NULL, 1, 0);
        INSERT INTO schedules_next_date VALUES ('rent-next', 'rent', 20260930, 100, 20260930, 100, 0);
        INSERT INTO rules VALUES (
            'rule-rename', NULL,
            '[{"field":"imported_payee","op":"is","value":"Rule Cafe","type":"string"}]',
            '[{"field":"description","op":"set","value":"coffee","type":"id"},{"field":"category","op":"set","value":"groceries","type":"id"}]',
            'and', 0
        );
        INSERT INTO rules VALUES (
            'rule-delete', NULL,
            '[{"field":"imported_payee","op":"is","value":"Delete Me","type":"string"}]',
            '[{"op":"delete-transaction","value":""}]',
            'and', 0
        );
        INSERT INTO rules VALUES (
            'rule-move', NULL,
            '[{"field":"imported_payee","op":"is","value":"Move Me","type":"string"}]',
            '[{"field":"account","op":"set","value":"savings","type":"id"}]',
            'and', 0
        );
        """

    private func makeBundle() async throws -> Bundle {
        try await LocalFirstActualStoreTests().makeOpenedWritableStoreBundle(additionalFixtureSQL: Self.fixtureSQL)
    }

    private func databaseURL(_ bundle: Bundle) throws -> URL {
        try bundle.fileManager.databaseURL(fileID: #require(bundle.budget.budgetID))
    }

    private func prepare(_ bundle: Bundle, _ csv: String, accountID: String = "checking") async throws -> TransactionCSVImportReview {
        try await bundle.store.transactionCSV.prepareTransactionCSVImport(
            TransactionCSVImportPreparationRequest(
                budgetID: "group-1",
                accountID: accountID,
                data: Data(csv.utf8)
            )
        )
    }

    /// Prepares and applies every row the review would import.
    @discardableResult
    private func importAll(
        _ bundle: Bundle, _ csv: String, accountID: String = "checking"
    ) async throws -> TransactionCSVImportApplyResult {
        let review = try await prepare(bundle, csv, accountID: accountID)
        return try await bundle.store.transactionCSV.applyTransactionCSVImport(
            TransactionCSVImportApplyRequest(
                budgetID: "group-1",
                accountID: accountID,
                sessionGeneration: review.sessionGeneration,
                rows: review.rows.filter { $0.outcome.writes }
            )
        )
    }

    private func scalar(_ bundle: Bundle, _ sql: String, _ arguments: StatementArguments = []) throws -> String? {
        let queue = try DatabaseQueue(path: databaseURL(bundle).path)
        return try queue.readSync { try String.fetchOne($0, sql: sql, arguments: arguments) }
    }

    private func exec(_ bundle: Bundle, _ sql: String) throws {
        let url = try databaseURL(bundle)
        try DatabaseQueue(path: url.path).write { db in try db.execute(sql: sql) }
    }

    private func count(_ bundle: Bundle, _ sql: String, _ arguments: StatementArguments = []) throws -> Int {
        try scalar(bundle, sql, arguments).flatMap(Int.init) ?? -1
    }

    // Oracle gap: a deleted rule destination must not advertise a transfer in the review.
    @Test func deletedTransferDestinationReviewsAsOrdinary() async throws {
        let bundle = try await makeBundle()
        try exec(bundle, """
            UPDATE accounts SET tombstone = 1 WHERE id = 'savings';
            UPDATE rules SET actions = '[{"field":"description","op":"set","value":"to-savings","type":"id"}]'
                WHERE id = 'rule-rename';
            """)
        let review = try await prepare(bundle, "Date,Payee,Amount\n2026-12-19,Rule Cafe,-12.00\n")
        guard case .insert(let candidate, let transfer)? = review.rows.first?.outcome else {
            Issue.record("Expected a new transaction")
            return
        }
        #expect(candidate.payeeID == "to-savings")
        #expect(!transfer)
    }

    // Oracle gap: the local clock must fit all pairs in one atomic commit.
    @Test func fullTransferImportFitsOneCommit() async throws {
        let bundle = try await makeBundle()
        try exec(bundle, """
            UPDATE rules SET actions = '[{"field":"description","op":"set","value":"to-savings","type":"id"}]'
                WHERE id = 'rule-rename';
            """)
        let csv = "Date,Payee,Amount\n" + String(repeating: "2026-12-19,Rule Cafe,-12.00\n", count: 2_500)
        let result = try await importAll(bundle, csv)
        #expect(result.insertedCount == 2_500)
        #expect(try count(bundle, "SELECT COUNT(*) FROM transactions WHERE transferred_id IS NOT NULL") == 5_000)
    }

    // MARK: Rules run before matching

    @Test func anImportedRowThatMatchesAPostingScheduleLinksItAndPaysIt() async throws {
        let bundle = try await makeBundle()
        let database = try #require(bundle.store.database)
        try await importAll(bundle, "Date,Payee,Notes,Amount\n\(Self.scheduleDay),Landlord,,-100.00\n")

        #expect(try scalar(bundle, "SELECT schedule FROM transactions WHERE imported_description = 'Landlord'") == "rent")
        let detail = try await ScheduleSQL.fetchSchedules(budgetID: "group-1", today: Self.scheduleDay, in: database).detail(id: "rent")
        #expect(detail?.status == .paid)

        let advancement = try await SchedulePostingSQL.advanceSchedules(budgetID: "group-1", today: Self.scheduleDay, in: database)
        #expect(advancement.receipts.isEmpty)
        #expect(try count(bundle, "SELECT COUNT(*) FROM transactions WHERE amount = -10000 AND acct = 'checking'") == 1)
    }

    // Oracle gap: the review must show the values that will reach SQLite.
    @Test func reviewShowsRuleValues() async throws {
        let bundle = try await makeBundle()
        try exec(bundle, """
            UPDATE rules SET actions = '[{"field":"amount","op":"set","value":-1900},{"field":"date","op":"set","value":"2026-12-02"},{"field":"notes","op":"set","value":"Final"}]'
            WHERE id = 'rule-rename'
            """)
        let review = try await prepare(bundle, "Date,Payee,Notes,Amount\n2026-12-19,Rule Cafe,Original,-12.00\n")
        let item = try #require(review.rows.first)
        let row = review.values(for: item, choice: .automatic)
        #expect(row.amountMinorUnits == -1900 && row.dateText == "2026-12-02" && row.notes == "Final")
        #expect(item.row.amountMinorUnits == -1200 && item.row.dateText == "2026-12-19")
        try exec(bundle, "UPDATE transactions SET date = 20261203, amount = -1900, notes = 'Kept' WHERE id = 'txn'")
        let matched = try await prepare(bundle, "Date,Payee,Notes,Amount\n2026-12-19,Rule Cafe,Original,-12.00\n")
        let match = try #require(matched.rows.first)
        let saved = matched.values(for: match, choice: .automatic)
        #expect(saved.notes == "Kept" && saved.dateText == "2026-12-03")
        #expect(matched.values(for: match, choice: .addAsNew).notes == "Final")
    }

    @Test func payeeAndCategoryRulesApplyToImportedRows() async throws {
        let bundle = try await makeBundle()
        try await importAll(bundle, "Date,Payee,Notes,Amount\n2026-09-12,Rule Cafe,,-5.00\n")

        #expect(try scalar(bundle, "SELECT description FROM transactions WHERE amount = -500") == "coffee")
        #expect(try scalar(bundle, "SELECT category FROM transactions WHERE amount = -500") == "groceries")
        // The rule renamed the row, so no payee was created for the file's text.
        #expect(try count(bundle, "SELECT COUNT(*) FROM payees WHERE name = 'Rule Cafe'") == 0)
    }

    @Test func aDeleteRuleSkipsTheRow() async throws {
        let bundle = try await makeBundle()
        try await importAll(
            bundle,
            "Date,Payee,Notes,Amount\n2026-09-12,Delete Me,,-3.00\n2026-09-13,Keep Me,,-4.00\n"
        )

        #expect(try count(bundle, "SELECT COUNT(*) FROM transactions WHERE amount = -300") == 0)
        #expect(try count(bundle, "SELECT COUNT(*) FROM transactions WHERE amount = -400") == 1)
    }

    // Oracle gap: disabling matching must still use Actualist's guarded transfer writer.
    @Test func mergeOffKeepsPairedTransfersAndHonorsDeleteRules() async throws {
        let bundle = try await makeBundle()
        let csv = """
            Date,Payee,Amount
            2026-07-03,To Savings,-123.45
            2026-07-04,Delete Me,-3.00
            2026-07-05,CITY MARKET,-4.50

            """
        let repository = bundle.store.transactionCSV
        let review = try await repository.prepareTransactionCSVImport(TransactionCSVImportPreparationRequest(
            budgetID: "group-1", accountID: "checking", data: Data(csv.utf8), settings: ImportSettings(mergeExisting: false)
        ))
        #expect(review.rows.map(\.outcome.kind) == [.insert, .skippedByRule, .insert])
        let result = try await repository.applyTransactionCSVImport(TransactionCSVImportApplyRequest(
            budgetID: "group-1", accountID: "checking", sessionGeneration: review.sessionGeneration,
            rows: review.rows.filter { $0.outcome.writes }, settings: review.settings
        ))
        #expect(result.insertedCount == 2 && result.updatedCount == 0)
        #expect(try scalar(bundle, "SELECT transferred_id FROM transactions WHERE id = 'txn'") == nil)
        #expect(try count(bundle, """
            SELECT COUNT(*) FROM transactions a JOIN transactions b ON a.transferred_id = b.id
            WHERE a.acct = 'checking' AND b.acct = 'savings' AND b.transferred_id = a.id AND a.amount = -12345
            """) == 1)
        #expect(try count(bundle, "SELECT COUNT(*) FROM transactions WHERE amount = -300") == 0)
        #expect(try count(bundle, "SELECT COUNT(*) FROM payees WHERE name = 'CITY MARKET'") == 1)
    }

    @Test func aRuleThatMovesTheRowToAnotherAccountRefusesTheWholeImport() async throws {
        let bundle = try await makeBundle()
        let before = try count(bundle, "SELECT COUNT(*) FROM transactions")
        await #expect(throws: TransactionCSVImportError.unsupportedAccountMove(line: 1)) {
            _ = try await self.prepare(
                bundle,
                "Date,Payee,Notes,Amount\n2026-09-12,Move Me,,-6.00\n2026-09-13,Keep Me,,-4.00\n"
            )
        }
        #expect(try count(bundle, "SELECT COUNT(*) FROM transactions") == before)
    }

    @Test func anOffBudgetImportKeepsRuleRenamesButNoCategory() async throws {
        let bundle = try await makeBundle()
        try await importAll(bundle, "Date,Payee,Notes,Amount\n2026-09-12,Rule Cafe,,-5.00\n", accountID: "tracking")

        #expect(try scalar(bundle, "SELECT description FROM transactions WHERE acct = 'tracking'") == "coffee")
        #expect(try scalar(bundle, "SELECT category FROM transactions WHERE acct = 'tracking'") == nil)
    }

    // MARK: - D5: upstream CSV defaults

    @Test func newPayeesAreTitleCased() async throws {
        let bundle = try await makeBundle()
        try await importAll(bundle, "Date,Payee,Notes,Amount\n2026-09-12,STARBUCKS COFFEE,,-4.50\n")

        #expect(try scalar(
            bundle,
            "SELECT p.name FROM transactions t JOIN payees p ON p.id = t.description WHERE t.amount = -450"
        ) == "Starbucks Coffee")
    }

    /// Actual's "Clear transactions on import" is on by default and its modal
    /// never reads a Cleared column, so every inserted row is cleared.
    @Test func everyInsertedRowIsClearedWhateverTheFileSays() async throws {
        let bundle = try await makeBundle()
        try await importAll(bundle, """
            Date,Payee,Notes,Amount,Cleared
            2026-09-12,No Column Value,,-4.50,
            2026-09-13,Said Not Cleared,,-4.60,Not Cleared

            """)

        #expect(try scalar(bundle, "SELECT cleared FROM transactions WHERE amount = -450") == "1")
        #expect(try scalar(bundle, "SELECT cleared FROM transactions WHERE amount = -460") == "1")
    }

    /// The modal sends `cleared: true`, and a matched update keeps
    /// `existing.cleared || trans.cleared`, so a match becomes cleared.
    @Test func aMatchedRowBecomesClearedLikeActual() async throws {
        let bundle = try await makeBundle()
        try await importAll(bundle, "Date,Payee,Notes,Amount\n2026-07-03,Coffee Shop,,-123.45\n")

        #expect(try scalar(bundle, "SELECT cleared FROM transactions WHERE id = 'txn'") == "1")
    }

    // MARK: - Stored values read the way upstream reads them

    /// A stored NULL `cleared` is `false` (`match.cleared === 1`, sync.ts ~700),
    /// so an import, which always sends cleared, clears the matched row. The
    /// deleted CSV-only matcher treated NULL as "never changes".
    @Test func aStoredNullClearedIsNotCleared() async throws {
        let bundle = try await makeBundle()
        #expect(try scalar(bundle, "SELECT cleared FROM transactions WHERE id = 'txn'") == nil)
        try await importAll(bundle, "Date,Payee,Notes,Amount\n2026-07-03,Coffee Shop,,-123.45\n")

        #expect(try scalar(bundle, "SELECT cleared FROM transactions WHERE id = 'txn'") == "1")
    }

    /// An empty stored notes value is falsy, like null, in upstream's change
    /// check (`existing.notes || trans.notes || null`), so re-importing the same
    /// row changes nothing. The row is already cleared, because every import
    /// sends cleared.
    @Test func anEmptyStoredNotesValueIsNoChange() async throws {
        let bundle = try await makeBundle()
        try exec(bundle, "UPDATE transactions SET notes = '', cleared = 1, description = 'coffee', imported_description = 'Coffee Shop' WHERE id = 'txn'")
        let review = try await prepare(bundle, "Date,Payee,Notes,Amount\n2026-07-03,Coffee Shop,,-123.45\n")

        #expect(review.rows.map(\.outcome.kind) == [.unchanged])
    }

    /// Upstream writes `imported_id: trans.imported_id || null` and
    /// `imported_payee: trans.imported_payee || null` on every matched update
    /// (sync.ts 685/688, for every import), so a CSV row without an
    /// id clears the stored one and the stored import text becomes the file's.
    @Test func aMatchedCSVRowWithoutAnImportedIDClearsTheStoredIdentity() async throws {
        let bundle = try await makeBundle()
        try exec(bundle, "UPDATE transactions SET imported_id = 'bank-1', imported_description = 'Old Text' WHERE id = 'txn'")

        try await importAll(bundle, "Date,Payee,Notes,Amount\n2026-07-03,Coffee Shop,,-123.45\n")

        #expect(try scalar(bundle, "SELECT imported_id FROM transactions WHERE id = 'txn'") == nil)
        #expect(try scalar(bundle, "SELECT imported_description FROM transactions WHERE id = 'txn'") == "Coffee Shop")
    }
}
