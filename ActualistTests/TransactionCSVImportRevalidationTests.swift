import Foundation
import GRDB
import Testing
@testable import Actualist

/// CSV import apply must revalidate its review against the live budget: the
/// session, and every matched row, at commit time. Any mismatch rejects the
/// whole import and writes nothing.
@MainActor
struct TransactionCSVImportRevalidationTests {
    private typealias Bundle = LocalFirstActualStoreTests.OpenedWritableStoreBundle

    static let fixtureSQL = """
        ALTER TABLE transactions ADD COLUMN imported_id TEXT;
        ALTER TABLE transactions ADD COLUMN imported_description TEXT;
        INSERT INTO payees VALUES ('to-savings', 'To Savings', 'savings', 0);
        INSERT INTO payee_mapping VALUES ('to-savings', 'to-savings');
        """

    private func makeBundle(preferences: Bool = true) async throws -> Bundle {
        let table = preferences ? "CREATE TABLE preferences (id TEXT PRIMARY KEY, value TEXT);" : ""
        return try await LocalFirstActualStoreTests().makeOpenedWritableStoreBundle(additionalFixtureSQL: Self.fixtureSQL + table)
    }

    /// Matches the fixture row `txn` (-123.45 on 2026-07-03, no payee) and
    /// inserts one new row, so a stale match must also discard the insert.
    private let matchAndInsertCSV = Data("""
        Date,Payee,Notes,Amount
        2026-07-03,Coffee Shop,,-123.45
        2026-07-20,Brand New Payee,,-9.99

        """.utf8)

    private func review(
        _ bundle: Bundle, _ data: Data, settings: ImportSettings? = nil, fileName: String = "import.csv"
    ) async throws -> TransactionCSVImportReview {
        try await bundle.store.transactionCSV.prepareTransactionCSVImport(
            TransactionCSVImportPreparationRequest(
                budgetID: "group-1",
                accountID: "checking",
                data: data,
                fileName: fileName,
                settings: settings
            )
        )
    }

    private func applyRequest(
        _ review: TransactionCSVImportReview,
        generation: Int? = nil
    ) -> TransactionCSVImportApplyRequest {
        TransactionCSVImportApplyRequest(
            budgetID: "group-1",
            accountID: "checking",
            sessionGeneration: generation ?? review.sessionGeneration,
            rows: review.rows.filter { $0.outcome.writes },
            settings: review.settings
        )
    }

    private func mutate(_ bundle: Bundle, _ sql: String) throws {
        let url = try bundle.fileManager.databaseURL(fileID: #require(bundle.budget.budgetID))
        try DatabaseQueue(path: url.path).write { db in try db.execute(sql: sql) }
    }

    private func pendingCount(_ bundle: Bundle) async throws -> Int {
        let database = try #require(bundle.store.database)
        return try await database.pendingLocalSyncMessageCount()
    }

    private func transactionCount(_ bundle: Bundle) async throws -> Int {
        let url = try bundle.fileManager.databaseURL(fileID: #require(bundle.budget.budgetID))
        let queue = try DatabaseQueue(path: url.path)
        return try await queue.read {
            try Int.fetchOne($0, sql: "SELECT COUNT(*) FROM transactions") ?? 0
        }
    }

    private func expectRejected(_ bundle: Bundle, _ request: TransactionCSVImportApplyRequest) async throws {
        let pendingBefore = try await pendingCount(bundle)
        let countBefore = try await transactionCount(bundle)
        await #expect(throws: TransactionCSVImportError.matchChanged(line: 1)) {
            _ = try await bundle.store.transactionCSV.applyTransactionCSVImport(request)
        }
        #expect(try await pendingCount(bundle) == pendingBefore)
        #expect(try await transactionCount(bundle) == countBefore)
        let database = try #require(bundle.store.database)
        let keys = ImportSettings.preferenceKeys(accountID: "checking") + ["import-notes-checking-csv"]
        #expect(try await database.importPreferences(keys: keys).isEmpty)
    }

    // Oracle gap: another device can add an uncleared line while the review is open.
    @Test(arguments: [0, 1])
    func addedLineChangesClearCascade(cleared: Int) async throws {
        let bundle = try await makeBundle()
        try mutate(bundle, """
            UPDATE transactions SET is_parent = 1, cleared = 0, isChild = 0 WHERE id = 'txn';
            INSERT INTO transactions (id, acct, date, amount, tombstone, parent_id, isChild, cleared)
                VALUES ('a', 'checking', 20260703, -12000, 0, 'txn', 1, \(cleared)),
                       ('c', 'checking', 20260703, -345, 0, 'txn', 1, 1);
            """)
        let csv = Data("Date,Payee,Amount,Cleared\n2026-07-03,Coffee Shop,-123.45,Cleared\n".utf8)
        let request = applyRequest(try await review(bundle, csv))
        guard case .update(let update, let existing)? = request.rows.first?.outcome else {
            Issue.record("Expected a split match")
            return
        }
        #expect(existing.isParent && update.cleared && !existing.cleared)
        #expect(update.childIDs == (cleared == 0 ? ["a"] : []))
        try mutate(bundle, """
            INSERT INTO transactions (id, acct, date, amount, tombstone, parent_id, isChild, cleared)
                VALUES ('b', 'checking', 20260703, 0, 0, 'txn', 1, 0);
            """)
        try await expectRejected(bundle, request)
    }

    // Oracle gap: the signed amount, bank ID and account-specific XML preference through the shared write.
    @Test func camtSavesItsOwnSwapPreferenceAndRecognizesTheBankReference() async throws {
        let bundle = try await makeBundle()
        let database = try #require(bundle.store.database)
        try mutate(bundle, """
            INSERT INTO preferences VALUES ('csv-mappings-checking', 'invalid'),
                ('csv-in-out-mode-checking', 'true'), ('ofx-swap-payee-memo-checking', 'true'),
                ('camt-swap-payee-memo-savings', 'true');
            """)
        let data = Data("""
            <Document><BkToCstmrStmt><Stmt><Ntry>
            <Amt Ccy="USD">19.25</Amt><CdtDbtInd>DBIT</CdtDbtInd><AcctSvcrRef>sample-reference</AcctSvcrRef>
            <ValDt><DtTm>2026-08-21T23:45:00-07:00</DtTm></ValDt><BookgDt><Dt>2026-08-22</Dt></BookgDt>
            <NtryDtls><TxDtls><RltdPties><Cdtr><Pty><Nm>Sample Shop</Nm></Pty></Cdtr></RltdPties>
            <RmtInf><Ustrd>CORNER</Ustrd><Ustrd>MARKET</Ustrd></RmtInf></TxDtls></NtryDtls>
            </Ntry></Stmt></BkToCstmrStmt></Document>
            """.utf8)
        let initial = try await review(bundle, data, fileName: "sample.053.XML")
        let row = try #require(initial.rows.first?.row)
        #expect(row.payeeName == "Sample Shop" && row.dateText == "2026-08-21")
        #expect(row.amountMinorUnits == -1925 && row.importedID == "sample-reference")
        var choices = try #require(initial.settings)
        #expect(choices.format == .camt && !choices.swapPayeeAndMemo)
        choices.swapPayeeAndMemo = true
        let edited = try await review(bundle, data, settings: choices, fileName: "sample.xml")
        let request = applyRequest(edited)
        let result = try await bundle.store.transactionCSV.applyTransactionCSVImport(request)
        #expect(result.insertedCount == 1)
        let saved = try await TransactionReadSQL.fetchTransactions(accountID: "checking", in: database)
        let stored = try #require(saved.first { $0.importedPayee == "CORNER MARKET" })
        #expect(stored.amount == -1925 && stored.notes == "Sample Shop")
        let messages = try await database.pendingLocalSyncMessages().map(\.message)
        let keys = Set(messages.filter { $0.dataset == "preferences" }.map(\.row))
        #expect(keys == ["camt-swap-payee-memo-checking", "import-reimport-deleted-checking"])
        await #expect(throws: TransactionCSVImportError.reviewChanged) {
            _ = try await bundle.store.transactionCSV.applyTransactionCSVImport(request)
        }
        try mutate(bundle, "UPDATE transactions SET date = 20240101 WHERE imported_id = 'sample-reference'")
        let reopened = try await review(bundle, data, fileName: "again.xml")
        #expect(reopened.settings == choices && reopened.rows.first?.outcome.kind == .unchanged)
    }

    // Oracle gap: settings isolation and imported payee spelling through SQLite and the outbox.
    @Test func qifSettingsAndOriginalMemoSurviveTheSharedImport() async throws {
        let bundle = try await makeBundle()
        let database = try #require(bundle.store.database)
        try mutate(bundle, """
            INSERT INTO preferences VALUES ('csv-mappings-checking', 'invalid'),
                ('parse-date-checking-csv', 'mm dd yyyy'), ('parse-date-checking-qif', 'dd mm yyyy'),
                ('ofx-swap-payee-memo-checking', 'true');
            """)
        let data = Data("!Type:Bank\nD03/07/2026\nT-9.75\nPSample Payee\nMCORNER MARKET\nLFood:Groceries\n^\n".utf8)
        let first = try await review(bundle, data, fileName: "sample.QIF")
        let row = try #require(first.rows.first?.row)
        #expect(row.dateText == "2026-07-03" && row.payeeName == "Sample Payee")
        #expect(row.categoryName == "Groceries" && row.amountMinorUnits == -975)
        var settings = try #require(first.settings)
        settings.swapPayeeAndMemo = true
        settings.flipAmount = true
        settings.importNotes = false
        let edited = try await review(bundle, data, settings: settings, fileName: "sample.qif")
        let result = try await bundle.store.transactionCSV.applyTransactionCSVImport(applyRequest(edited))
        #expect(result.insertedCount == 1)
        let saved = try await TransactionReadSQL.fetchTransactions(accountID: "checking", in: database)
        let stored = try #require(saved.first { $0.importedPayee == "CORNER MARKET" })
        #expect(stored.amount == 975 && stored.category == "groceries" && stored.notes == nil)
        let messages = try await database.pendingLocalSyncMessages().map(\.message)
        let keys = Set(messages.filter { $0.dataset == "preferences" }.map(\.row))
        #expect(keys == ["flip-amount-checking-qif", "import-notes-checking-qif",
                         "qif-swap-payee-memo-checking", "import-reimport-deleted-checking"])
        let reopened = try await review(bundle, data, fileName: "sample.qif")
        // Actual saves the notes option but starts every new file with it on.
        settings.importNotes = true
        #expect(reopened.settings == settings)
        #expect(reopened.rows.first?.row.notes == "Sample Payee")
        #expect(reopened.rows.first?.outcome.kind != .insert)
    }

    private let statement = Data("""
        <OFX><BANKMSGSRSV1><STMTTRNRS><STMTRS><BANKTRANLIST>
        <STMTTRN><DTPOSTED>20260821</DTPOSTED><TRNAMT>-19.25</TRNAMT><FITID>Bank-9</FITID>
        <NAME>Shop</NAME><MEMO>MARKET</MEMO></STMTTRN>
        </BANKTRANLIST></STMTRS></STMTTRNRS></BANKMSGSRSV1></OFX>
        """.utf8)

    // Oracle gap: persisted account settings, ID ownership and repeat imports through the store.
    @Test func statementIDsAndMemoSettingsSurviveReopeningEitherFormat() async throws {
        let bundle = try await makeBundle()
        let database = try #require(bundle.store.database)
        try mutate(bundle, "INSERT INTO preferences VALUES ('csv-mappings-checking', 'invalid')")
        var choices = ImportSettings(reimportDeleted: false, fallbackMissingPayeeToMemo: false, swapPayeeAndMemo: true)
        let first = try await review(bundle, statement, settings: choices, fileName: "test.QFX")
        #expect(first.settings?.format == .qfx)
        #expect(first.rows.first?.row.payeeName == "MARKET")
        #expect(first.rows.first?.row.notes == "Shop")
        let repo = bundle.store.transactionCSV
        let result = try await repo.applyTransactionCSVImport(applyRequest(first))
        #expect(result.insertedCount == 1)
        let saved = try await TransactionReadSQL.fetchTransactions(accountID: "checking", in: database)
        #expect(saved.contains { $0.importedPayee == "MARKET" && $0.amount == -1925 })
        let messages = try await database.pendingLocalSyncMessages().map(\.message)
        let keys = messages.filter { $0.dataset == "preferences" }.map(\.row)
        #expect(Set(keys) == Set(ImportSettings.preferenceKeys(accountID: "checking", format: .ofx)))
        try mutate(bundle, "UPDATE transactions SET date = 20240101 WHERE imported_id = 'Bank-9'")
        let second = try await review(bundle, statement, fileName: "test.ofx")
        choices.format = .ofx
        #expect(second.settings == choices)
        let duplicate = try #require(second.rows.first)
        #expect(duplicate.outcome.kind == .unchanged)
        #expect(duplicate.importedIDOwners.count == 1)
        let separate = try #require(duplicate.resolved(for: .addAsNew))
        let copy = TransactionCSVImportApplyRequest(
            budgetID: "group-1", accountID: "checking", sessionGeneration: second.sessionGeneration,
            rows: [separate], settings: second.settings
        )
        let added = try await repo.applyTransactionCSVImport(copy)
        #expect(added.insertedCount == 1)
        await #expect(throws: TransactionCSVImportError.reviewChanged) {
            _ = try await repo.applyTransactionCSVImport(copy)
        }
        choices.mergeExisting = false
        let unmerged = try await review(bundle, statement, settings: choices, fileName: "test.ofx")
        let another = try await repo.applyTransactionCSVImport(applyRequest(unmerged))
        #expect(another.insertedCount == 1)
    }

    // Oracle gap: a remote import can arrive after local review, including a fuzzy match.
    @Test func statementRechecksIDsAndRespectsDeletedTransactions() async throws {
        let bundle = try await makeBundle()
        let initial = try await review(bundle, statement, fileName: "file.ofx")
        #expect(initial.rows.first?.outcome.kind == .insert)
        try mutate(bundle, "UPDATE transactions SET date = 20260821, amount = -1925 WHERE id = 'txn'")
        let matched = try await review(bundle, statement, fileName: "file.ofx")
        #expect(matched.rows.first?.outcome.kind == .update)
        // The exact ID arrives elsewhere while the matched local row stays unchanged.
        try mutate(bundle, """
            INSERT INTO transactions (id, acct, date, amount, imported_id)
            VALUES ('remote', 'checking', 20260821, -1925, 'Bank-9')
            """)
        for stale in [initial, matched] {
            await #expect(throws: TransactionCSVImportError.reviewChanged) {
                _ = try await bundle.store.transactionCSV.applyTransactionCSVImport(applyRequest(stale))
            }
        }
        #expect(try await pendingCount(bundle) == 0)
        try mutate(bundle, "UPDATE transactions SET tombstone = 1 WHERE id IN ('txn', 'remote')")
        let off = try await review(bundle, statement, settings: ImportSettings(reimportDeleted: false), fileName: "file.ofx")
        #expect(off.rows.first?.outcome.kind == .skippedDeleted)
        #expect(off.rows.first?.resolved(for: .addAsNew) == nil)
        let on = try await review(bundle, statement, fileName: "file.ofx")
        #expect(on.rows.first?.outcome.kind == .insert)
        let result = try await bundle.store.transactionCSV.applyTransactionCSVImport(applyRequest(on))
        #expect(result.insertedCount == 1)
    }

    @Test func reviewCarriesTheSessionItWasMatchedAgainst() async throws {
        let bundle = try await makeBundle()
        let reviewed = try await review(bundle, matchAndInsertCSV)
        #expect(reviewed.sessionGeneration == bundle.store.budgetSessionGeneration)
        #expect(reviewed.rows.count == 2)
        #expect(reviewed.rows[0].outcome.kind == .update, "expected the first row to match txn")
    }

    // Oracle gap: verify the review choices through SQLite and the normal outbox.
    @Test func separateInsertsLeaveTheReconciledOriginalAlone() async throws {
        let bundle = try await makeBundle()
        try mutate(bundle, "UPDATE transactions SET reconciled = 1, imported_id = 'source' WHERE id = 'txn'")
        let csv = Data("Date,Payee,Amount\n2026-07-03,CITY MARKET,-123.45\n".utf8)
        let matched = try await review(bundle, csv)
        let locked = try #require(matched.rows.first)
        #expect(locked.outcome.kind == .reconciled)
        #expect(locked.resolved(for: .automatic) == nil)
        let added = try #require(locked.resolved(for: .addAsNew))
        let before = try await transactionCount(bundle)
        let forced = TransactionCSVImportApplyRequest(
            budgetID: "group-1", accountID: "checking", sessionGeneration: matched.sessionGeneration,
            rows: [added], settings: matched.settings
        )
        let result = try await bundle.store.transactionCSV.applyTransactionCSVImport(forced)
        #expect(result.insertedCount == 1 && result.updatedCount == 0)
        let unmerged = try await review(bundle, csv, settings: ImportSettings(mergeExisting: false))
        #expect(unmerged.rows.first?.outcome.kind == .insert)
        let second = try await bundle.store.transactionCSV.applyTransactionCSVImport(applyRequest(unmerged))
        #expect(second.insertedCount == 1 && second.updatedCount == 0)
        #expect(try await transactionCount(bundle) == before + 2)
        #expect(try await storedImportedID(bundle) == "source")
        #expect(try await pendingCount(bundle) > 0)
    }

    @Test func staleSessionGenerationThrowsAndWritesNothing() async throws {
        let bundle = try await makeBundle()
        let reviewed = try await review(bundle, matchAndInsertCSV)
        let pendingBefore = try await pendingCount(bundle)
        let countBefore = try await transactionCount(bundle)
        await #expect(throws: CancellationError.self) {
            _ = try await bundle.store.transactionCSV.applyTransactionCSVImport(
                applyRequest(reviewed, generation: reviewed.sessionGeneration - 1)
            )
        }
        #expect(try await pendingCount(bundle) == pendingBefore)
        #expect(try await transactionCount(bundle) == countBefore)
    }

    @Test func applyAfterStoreResetThrows() async throws {
        let bundle = try await makeBundle()
        let reviewed = try await review(bundle, matchAndInsertCSV)
        let database = try #require(bundle.store.database)
        bundle.store.reset()
        await #expect(throws: (any Error).self) {
            _ = try await bundle.store.transactionCSV.applyTransactionCSVImport(applyRequest(reviewed))
        }
        #expect(try await database.pendingLocalSyncMessageCount() == 0)
    }

    @Test func matchTombstonedAfterReviewRejectsTheWholeImport() async throws {
        let bundle = try await makeBundle()
        let reviewed = try await review(bundle, matchAndInsertCSV)
        try mutate(bundle, "UPDATE transactions SET tombstone = 1 WHERE id = 'txn'")
        try await expectRejected(bundle, applyRequest(reviewed))
    }

    @Test func matchMovedToAnotherAccountRejects() async throws {
        let bundle = try await makeBundle()
        let reviewed = try await review(bundle, matchAndInsertCSV)
        try mutate(bundle, "UPDATE transactions SET acct = 'savings' WHERE id = 'txn'")
        try await expectRejected(bundle, applyRequest(reviewed))
    }

    @Test func matchReconciledAfterReviewRejectsWithTheTypedError() async throws {
        let bundle = try await makeBundle()
        let reviewed = try await review(bundle, matchAndInsertCSV)
        try mutate(bundle, "UPDATE transactions SET reconciled = 1 WHERE id = 'txn'")
        try await expectRejected(bundle, applyRequest(reviewed))
    }

    // Oracle gap: another device edits a reviewed match before this client submits.
    @Test(arguments: ["amount = -1", "date = 20260601", "description = 'coffee'"])
    func reviewedMatchChangedBeforeCreatingPayee(change: String) async throws {
        let bundle = try await makeBundle()
        let csv = Data("Date,Payee,Amount\n2026-07-03,Unknown Cafe,-123.45\n2026-07-20,Other,-1.00\n".utf8)
        let reviewed = try await review(bundle, csv)
        try mutate(bundle, "UPDATE transactions SET \(change) WHERE id = 'txn'")
        try await expectRejected(bundle, applyRequest(reviewed))
    }

    @Test func payeeFilledBySyncAfterReviewRejects() async throws {
        let bundle = try await makeBundle()
        let reviewed = try await review(bundle, matchAndInsertCSV)
        try mutate(bundle, "UPDATE transactions SET description = 'coffee' WHERE id = 'txn'")
        try await expectRejected(bundle, applyRequest(reviewed))
    }

    /// A matched CSV update writes `imported_id: null` (the modal sends no
    /// id), so an id synced onto the match after review must not be cleared
    /// by the stale review.
    @Test func importedIDSetBySyncAfterReviewRejects() async throws {
        let bundle = try await makeBundle()
        let csv = Data("Date,Payee,Notes,Amount\n2026-07-03,Coffee Shop,,-123.45\n".utf8)
        let reviewed = try await review(bundle, csv)
        #expect(reviewed.rows.map(\.outcome.kind) == [.update])
        try mutate(bundle, "UPDATE transactions SET imported_id = 'bank-9' WHERE id = 'txn'")

        try await expectRejected(bundle, applyRequest(reviewed))
        #expect(try await storedImportedID(bundle) == "bank-9")
    }

    private func storedImportedID(_ bundle: Bundle) async throws -> String? {
        let url = try bundle.fileManager.databaseURL(fileID: #require(bundle.budget.budgetID))
        return try await DatabaseQueue(path: url.path).read {
            try String.fetchOne($0, sql: "SELECT imported_id FROM transactions WHERE id = 'txn'")
        }
    }

    @Test func untouchedMatchStillAppliesAfterRevalidation() async throws {
        let bundle = try await makeBundle(preferences: false)
        let reviewed = try await review(bundle, matchAndInsertCSV)
        let result = try await bundle.store.transactionCSV.applyTransactionCSVImport(applyRequest(reviewed))
        #expect(result.updatedCount == 1)
        #expect(result.insertedCount == 1)
    }

    // Oracle gap: the review's resolved settings must reach SQLite and the outbox only with selected rows.
    @Test func selectedRowsSaveOnlyChangedAccountSettingsForTheNextImport() async throws {
        let bundle = try await makeBundle()
        let database = try #require(bundle.store.database)
        try mutate(bundle, "INSERT INTO preferences VALUES ('csv-encoding-checking', 'windows-1252')")
        let csv = Data("Preamble\n27/09/2026;Sample;12.50;Memo;D\nFooter".utf8)
        let options = ImportSettings(
            delimiter: ";", encoding: "windows-1252", hasHeaderRow: false, skipStartLines: 1, skipEndLines: 1,
            inOutMode: true, outValue: "D", flipAmount: true, multiplier: "2", importNotes: false, clearTransactions: false,
            mergeExisting: false, reimportDeleted: false, startDate: "2026-09-27"
        )
        let reviewed = try await review(bundle, csv, settings: options)
        _ = try await bundle.store.transactionCSV.applyTransactionCSVImport(TransactionCSVImportApplyRequest(
            budgetID: "group-1", accountID: "checking", sessionGeneration: reviewed.sessionGeneration,
            rows: [], settings: reviewed.settings
        ))
        #expect(try await pendingCount(bundle) == 0)

        let result = try await bundle.store.transactionCSV.applyTransactionCSVImport(applyRequest(reviewed))
        #expect(result.insertedCount == 1)
        let expected = [
            "csv-delimiter-checking": ";", "csv-encoding-checking": "windows-1252", "csv-has-header-checking": "false",
            "csv-skip-start-lines-checking": "1", "csv-skip-end-lines-checking": "1",
            "csv-in-out-mode-checking": "true", "csv-out-value-checking": "D", "flip-amount-checking-csv": "true",
            "import-notes-checking-csv": "false", "parse-date-checking-csv": "dd mm yyyy",
            "import-reimport-deleted-checking": "false",
            "csv-mappings-checking": #"{"date":"0","amount":"2","payee":"1","notes":"3","inOut":"4","category":null}"#,
        ]
        #expect(try await database.importPreferences(keys: Array(expected.keys)) == expected)
        let pending = try await database.pendingLocalSyncMessages().map(\.message).filter { $0.dataset == "preferences" }
        #expect(pending.map(\.row).sorted() == expected.keys.filter { $0 != "csv-encoding-checking" }.sorted())
        let reopened = try await review(bundle, csv)
        var restored = try #require(reviewed.settings)
        restored.mergeExisting = true
        restored.startDate = nil
        restored.importNotes = true
        restored.clearTransactions = true
        restored.multiplier = ""
        #expect(reopened.settings == restored)

        // A web client can save the same fields in another order between review and commit.
        let webMapping = #"{"amount":"2","date":"0","payee":"1","notes":"3","inOut":"4","category":null}"#
        try mutate(bundle, "UPDATE preferences SET value = '\(webMapping)' WHERE id = 'csv-mappings-checking'")
        let next = try await bundle.store.transactionCSV.applyTransactionCSVImport(applyRequest(reopened))
        #expect(next.insertedCount == 1)
        let saved = try await database.importPreferences(keys: ["csv-mappings-checking", "import-notes-checking-csv"])
        #expect(saved == ["csv-mappings-checking": webMapping, "import-notes-checking-csv": "true"])

        // Swift string equality alone would retain the first header even after selecting the second.
        let accents = Data("Date,Amount,Café,Cafe\u{301}\n2026-11-08,18.33,First,Second\n".utf8)
        var custom = ImportSettings()
        custom.mapping = .saved(ImportFieldMapping([.date: .column("Date"), .amount: .column("Amount"),
                                                    .payee: .column("Cafe\u{301}")]))
        let revised = try await review(bundle, accents, settings: custom)
        try mutate(bundle, """
            UPDATE preferences SET value = '{"date":"Date","amount":"Amount","payee":"Café"}'
            WHERE id = 'csv-mappings-checking'
            """)
        _ = try await bundle.store.transactionCSV.applyTransactionCSVImport(applyRequest(revised))
        let reread = try await review(bundle, accents)
        #expect(reread.rows.first?.row.payeeName == "Second")
    }

    // Oracle gap: a failure writing preferences must roll back the imported rows and all queued messages.
    @Test func preferenceFailureRollsBackTheWholeImport() async throws {
        let bundle = try await makeBundle()
        let reviewed = try await review(bundle, matchAndInsertCSV)
        let before = try await transactionCount(bundle)
        try mutate(bundle, """
            CREATE TRIGGER reject_import_setting BEFORE INSERT ON preferences
            WHEN NEW.id = 'import-notes-checking-csv'
            BEGIN SELECT RAISE(ABORT, 'injected import preference failure'); END;
            """)
        await #expect(throws: LocalFirstError.self) {
            _ = try await bundle.store.transactionCSV.applyTransactionCSVImport(applyRequest(reviewed))
        }
        #expect(try await transactionCount(bundle) == before)
        #expect(try await pendingCount(bundle) == 0)
        let database = try #require(bundle.store.database)
        #expect(try await database.importPreferences(keys: ImportSettings.preferenceKeys(accountID: "checking")).isEmpty)
    }
}
