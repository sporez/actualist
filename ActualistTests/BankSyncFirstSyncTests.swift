import Foundation
import GRDB
import Testing
@testable import Actualist

@MainActor
struct BankSyncFirstSyncTests {
    enum PeerRow: CaseIterable, Sendable {
        case ordinary, opening, futureOpening, futureZeroOpening

        var day: Int64 { self == .futureOpening || self == .futureZeroOpening ? 20990105 : 20260701 }
        var amount: Int64 { self == .ordinary ? 275 : self == .futureZeroOpening ? 0 : 10_000 }
    }

    // Oracle gap: another device can populate an empty account while the provider is answering.
    @Test(arguments: [BankSyncProviderKind.simpleFIN, .enableBanking], PeerRow.allCases)
    func remoteRowDuringDownloadRequiresFreshSync(provider: BankSyncProviderKind, peer: PeerRow) async throws {
        let opening = peer != .ordinary
        let fixtures = LocalFirstActualStoreTests()
        let download = BankSyncAccountDownload(
            transactions: [], startingBalance: 10_000, errorType: nil, errorCode: nil
        )
        let simpleFIN = LocalFirstActualStoreTests.StubSimpleFINTransport(response: .init(
            downloads: ["remote": download], errorType: nil, errorCode: nil
        ))
        let enableBanking = EnableBankingTestSupport.StubTransport(["remote": .success(download)])
        let bundle = try await EnableBankingTestSupport.makeStore(
            support: fixtures, simpleFIN: simpleFIN, enableBanking: enableBanking
        )
        let store = bundle.store
        let database = try store.requireDatabase(for: "group-1")
        let gate = TestLatch()
        let entered: TestLatch
        switch provider {
        case .simpleFIN:
            try await store.bankSync.linkBankAccount("savings", to: fixtures.remoteAccount(id: "remote"), budgetID: "group-1")
            await simpleFIN.setAccountsGate(gate)
            entered = simpleFIN.accountsEntered
        case .enableBanking:
            try await EnableBankingTestSupport.link(store, accountID: "savings", remoteAccountID: "remote", bankName: nil)
            await enableBanking.setGate(gate)
            entered = enableBanking.entered
        }
        // Exercise both the single plan and the multi-account rematch.
        if !opening {
            try await store.bankSync.linkBankAccount("checking", to: fixtures.remoteAccount(id: "other"), budgetID: "group-1")
        }
        let task = Task {
            try await store.bankSyncPlans.downloadBankSyncRun(
                accountIDs: opening ? ["savings"] : ["savings", "checking"], budgetID: "group-1"
            )
        }
        defer { gate.trip() }
        try #require(await entered.wait(timeout: TestWait.defaultTimeout))
        let amount = peer.amount
        _ = try await database.applyRemoteSyncMessages([
            fixtures.remoteMessage(index: 1, row: "peer", column: "acct", value: .string("savings")),
            fixtures.remoteMessage(index: 2, row: "peer", column: "date", value: .int(peer.day)),
            fixtures.remoteMessage(index: 3, row: "peer", column: "amount", value: .int(amount)),
            fixtures.remoteMessage(index: 4, row: "peer", column: "starting_balance_flag", value: .int(opening ? 1 : 0))
        ])
        gate.trip()
        let run = try await task.value
        let initial = try #require(run.plans.first)
        let plan = try await run.reconcile?(initial) ?? initial
        let pending = try await database.pendingLocalSyncMessageCount()
        await #expect(throws: BankSyncWorkflows.BankSyncStoreError.staleGeneration) {
            try await store.bankSync.applyBankSyncPlan(plan, budgetID: "group-1")
        }
        #expect(store.session?.bankSync.generationByAccount["savings"] == nil)
        #expect(try await database.pendingLocalSyncMessageCount() == pending)

        let retry = try await store.downloadBankSyncPlan(accountID: "savings", budgetID: "group-1")
        #expect(retry.openingBalance == nil)
        let result = try await store.bankSync.applyBankSyncPlan(retry, budgetID: "group-1")
        #expect(!result.openingBalanceInserted)
        let queue = await database.queue
        let ledger = try await queue.read { db in
            let row = try Row.fetchOne(db, sql: """
                SELECT COUNT(*), SUM(amount), SUM(starting_balance_flag)
                FROM transactions WHERE acct = 'savings' AND tombstone = 0
                """)
            return (count: row?[0] as Int?, balance: row?[1] as Int64?, openings: row?[2] as Int?)
        }
        #expect(ledger.count == 1)
        #expect(ledger.balance == amount)
        #expect(ledger.openings == (opening ? 1 : 0))
    }

    // MARK: - Downloads dated after today

    private struct Feed {
        let bundle: LocalFirstActualStoreTests.OpenedWritableStoreBundle
        let simpleFIN: LocalFirstActualStoreTests.StubSimpleFINTransport
        let enableBanking: EnableBankingTestSupport.StubTransport
        let provider: BankSyncProviderKind
        var store: LocalFirstActualStore { bundle.store }

        struct Row {
            var id = "ahead"
            var amount = "25.00"
            var payee = "Coffee Shop"
            var day = "2099-01-05"
        }

        /// The server's answer for these booked rows, read by the production decoders. The second bank
        /// account answers the same unless `other` names its row.
        @MainActor func answer(balance: String, _ rows: [Row], other: Row? = nil) async throws {
            let account = try Self.account(balance: balance, rows)
            let second = try other.map { try Self.account(balance: "75.00", [$0]) } ?? account
            switch provider {
            case .simpleFIN:
                await simpleFIN.setResponse(try SimpleFINDownloadDecoder.decodeTransactionsResponse(
                    from: Data(#"{"status":"ok","data":{"remote":\#(account),"other":\#(second)}}"#.utf8)
                ))
            case .enableBanking:
                for (remote, account) in [("remote", account), ("other", second)] {
                    await enableBanking.setAnswer(.success(try ActualServerEnableBankingClient.decodeTransactionsResponse(
                        from: Data(#"{"status":"ok","data":\#(account)}"#.utf8)
                    )), for: remote)
                }
            }
        }

        private static func account(balance: String, _ rows: [Row]) throws -> String {
            let row = rows.map { row in """
                {"transactionId":"\(row.id)","date":"\(row.day)","postedDate":"\(row.day)","payeeName":"\(row.payee)","booked":true,
                 "transactionAmount":{"amount":"\(row.amount)","currency":"USD"}}
                """
            }.joined(separator: ",")
            let cents = try #require(BankSyncAmounts.minorUnits(fromDecimal: balance))
            return """
                {"transactions":{"all":[\(row)],"booked":[\(row)],"pending":[]},"startingBalance":\(cents),
                 "balances":[{"balanceType":"CLAV","balanceAmount":{"amount":"\(balance)","currency":"USD"}}]}
                """
        }

        @MainActor @discardableResult func sync() async throws -> BankSyncReview.ApplyResult {
            let plan = try await store.downloadBankSyncPlan(accountID: "savings", budgetID: "group-1")
            return try await store.bankSync.applyBankSyncPlan(plan, budgetID: "group-1")
        }

        /// Every live row as its day, amount and opening flag, then the stored status and bank balance.
        @MainActor func state() async throws -> [String] {
            let queue = try await store.requireDatabase(for: "group-1").queue
            return try await queue.read { db in
                // An older budget has no opening flag.
                let hasFlag = try db.columns(in: "transactions").contains { $0.name == "starting_balance_flag" }
                return try String.fetchAll(db, sql: """
                    SELECT coalesce(date, 'undated') || ' ' || amount || ' ' || \(hasFlag ? "coalesce(starting_balance_flag, 0)" : "'-'")
                    FROM transactions WHERE acct = 'savings' AND tombstone = 0 ORDER BY 1
                    """) + String.fetchAll(db, sql: """
                    SELECT coalesce(bank_sync_status, 'none') || ' ' || coalesce(balance_current, 'none') FROM accounts WHERE id = 'savings'
                    """)
            }
        }
    }

    private func feed(_ provider: BankSyncProviderKind, history: String = "") async throws -> Feed {
        let fixtures = LocalFirstActualStoreTests()
        let simpleFIN = LocalFirstActualStoreTests.StubSimpleFINTransport()
        let enableBanking = EnableBankingTestSupport.StubTransport()
        let bundle = try await fixtures.makeBankSyncStore(
            transport: simpleFIN, enableBankingTransportFactory: { _ in enableBanking }, seededRowsSQL: history
        )
        switch provider {
        case .simpleFIN:
            try await bundle.store.bankSync.linkBankAccount("savings", to: fixtures.remoteAccount(id: "remote"), budgetID: "group-1")
        case .enableBanking:
            try await EnableBankingTestSupport.link(bundle.store, accountID: "savings", remoteAccountID: "remote", bankName: nil)
        }
        return Feed(bundle: bundle, simpleFIN: simpleFIN, enableBanking: enableBanking, provider: provider)
    }

    enum Repeat: CaseIterable, Sendable {
        case nonzeroOpening, zeroOpening
        /// A server older than Actual 26.12 sends no ID when the bank has none, and the bank can name nobody.
        case zeroOpeningWithoutIdentity
        case zeroOpeningAfterFailure, zeroOpeningRelinked, zeroOpeningOtherRow
    }

    // Oracle gap: a failed sync, a relink or another row between the two downloads, and the requested start date.
    @Test(arguments: Repeat.allCases)
    func futureOnlyDownloadOpensTheAccountOnce(state: Repeat) async throws {
        let anonymous = state == .zeroOpeningWithoutIdentity || state == .zeroOpeningAfterFailure
        let feed = try await feed(anonymous ? .enableBanking : .simpleFIN)
        let opening = state == .nonzeroOpening ? 10_000 : 0
        let balance = state == .nonzeroOpening ? "125.00" : "25.00"
        let row = Feed.Row(id: anonymous ? "" : "ahead", payee: anonymous ? "" : "Scheduled Credit")
        try await feed.answer(balance: balance, [row])

        let first = try await feed.sync()
        #expect(first.openingBalanceMinorUnits == opening)
        let opened = try await feed.state()
        #expect(opened.sorted() == ["20990105 2500 0", "20990105 \(opening) 1", "ok \(opening + 2_500)"].sorted())

        switch state {
        case .zeroOpeningAfterFailure:
            await feed.enableBanking.setAnswer(.failure(.transport(.timedOut)), for: "remote")
            _ = try? await feed.sync()
            #expect(try await feed.state().last == "timed-out 2500")
            try await feed.answer(balance: balance, [row])
        case .zeroOpeningRelinked:
            try await feed.store.bankSync.unlinkBankAccount("savings", budgetID: "group-1")
            #expect(try await feed.state().last == "none none")
            try await feed.store.bankSync.linkBankAccount(
                "savings", to: LocalFirstActualStoreTests().remoteAccount(id: "remote"), budgetID: "group-1"
            )
        case .zeroOpeningOtherRow:
            try await feed.answer(balance: "65.00", [.init(id: "ahead-2", amount: "40.00", payee: "Second Credit")])
        case .nonzeroOpening, .zeroOpening, .zeroOpeningWithoutIdentity: break
        }

        let second = try await feed.sync()
        #expect(!second.openingBalanceInserted)
        let repeated = try await feed.state()
        let expected = state == .zeroOpeningOtherRow ? opened.dropLast() + ["20990105 4000 0", "ok 6500"] : opened
        #expect(repeated.sorted() == expected.sorted())
        let starts = await feed.simpleFIN.transactionsRequests.map(\.startDates.first)
            + (await feed.enableBanking.requests.map(\.startDate))
        #expect(Set(starts).count == 1)
    }

    enum FutureHistory: CaseIterable, Sendable {
        case manual, fileImport, blankImport, undatedImport, undatedOpening, orphanedChild, deletedOpening, otherAccount

        /// `(id, acct, date, amount, tombstone, financial_id, imported_description, starting_balance_flag, isChild, parent_id)`
        var values: String {
            switch self {
            case .manual: "('h', 'savings', 20990220, -1000, 0, NULL, NULL, 0, 0, NULL)"
            case .fileImport: "('h', 'savings', 20990220, -1000, 0, 'statement-7', 'FILE PAYEE', 0, 0, NULL)"
            case .blankImport: "('h', 'savings', 20990220, -1000, 0, '  ', ' ', 0, 0, NULL)"
            case .undatedImport: "('h', 'savings', NULL, -1000, 0, 'statement-7', 'FILE PAYEE', 0, 0, NULL)"
            case .undatedOpening: "('h', 'savings', NULL, -1000, 0, NULL, NULL, 1, 0, NULL)"
            case .orphanedChild: "('p', 'savings', 20990220, -1000, 1, NULL, NULL, 0, 0, NULL), "
                + "('h', 'savings', 20990220, -1000, 0, 'statement-7', 'FILE PAYEE', 1, 1, 'p')"
            case .deletedOpening: "('h', 'savings', 20990220, -1000, 1, NULL, NULL, 1, 0, NULL)"
            case .otherAccount: "('h', 'credit', 20990220, -1000, 0, NULL, NULL, 1, 0, NULL)"
            }
        }
    }

    // Oracle gap: rows that did not come from this account's bank do not stand in for its first sync.
    @Test(arguments: FutureHistory.allCases, [false, true])
    func unrelatedFutureRowKeepsTheFirstOpening(history: FutureHistory, syncedEmptyBefore: Bool) async throws {
        let feed = try await feed(.simpleFIN, history: """
            INSERT INTO transactions (id, acct, date, amount, tombstone, financial_id, imported_description,
                                      starting_balance_flag, isChild, parent_id) VALUES \(history.values);
            """)
        if syncedEmptyBefore {
            // An earlier good sync that brought nothing leaves a status and a stamp, and no opening.
            let queue = try await feed.store.requireDatabase(for: "group-1").queue
            try await queue.write {
                try $0.execute(sql: "UPDATE accounts SET last_sync = '1000', bank_sync_status = 'ok', balance_current = 0 WHERE id = 'savings'")
            }
        }
        let before = try await feed.state().dropLast()
        try await feed.answer(balance: "125.00", [.init()])

        #expect(try await feed.sync().openingBalanceMinorUnits == 10_000)
        let opened = try await feed.state()
        #expect(opened.sorted() == (before + ["20990105 2500 0", "20990105 10000 1", "ok 12500"]).sorted())
        #expect(try await !feed.sync().openingBalanceInserted)
        #expect(try await feed.state() == opened)
    }

    // MARK: - When a zero opening is not written

    private static let keepsDeletedRows = """
        CREATE TABLE preferences (id TEXT PRIMARY KEY, value TEXT);
        INSERT INTO preferences VALUES ('sync-reimport-deleted-savings', 'false');
        """

    // Oracle gap: a first download that adds nothing opens nothing, so the account can still be opened later.
    @Test(arguments: [false, true])
    func downloadWithoutNewRowsLeavesTheAccountUnopened(suppressed: Bool) async throws {
        // Either the bank resends a deleted row, or both its rows are already entered ahead by hand.
        let feed = try await feed(.simpleFIN, history: suppressed ? Self.keepsDeletedRows + """
            INSERT INTO transactions (id, acct, date, amount, tombstone, financial_id) VALUES ('h', 'savings', 20260601, -700, 1, 'gone');
            """ : """
            INSERT INTO transactions (id, acct, date, amount, tombstone, description)
            VALUES ('h1', 'savings', 20990103, 4000, 0, 'coffee'), ('h2', 'savings', 20990103, -4000, 0, 'coffee');
            """)
        let known: [Feed.Row] = suppressed ? [.init(id: "gone", amount: "-7.00", day: "2026-06-01")]
            : [.init(id: "in", amount: "40.00", day: "2099-01-03"), .init(id: "out", amount: "-40.00", day: "2099-01-03")]
        try await feed.answer(balance: "0.00", known)
        #expect(try await feed.sync().openingBalanceMinorUnits == nil)
        #expect(try await !feed.state().contains { $0.hasSuffix(" 1") })

        try await feed.answer(balance: "125.00", known + [.init()])
        #expect(try await feed.sync().openingBalanceMinorUnits == 10_000)
        let queue = try await feed.store.requireDatabase(for: "group-1").queue
        #expect(try await queue.read {
            try Int.fetchOne($0, sql: "SELECT SUM(amount) FROM transactions WHERE acct = 'savings' AND tombstone = 0")
        } == 12_500)
    }

    // Oracle gap: a budget too old to mark a Starting Balance could never find a zero one again.
    @Test func schemaWithoutTheOpeningFlagGetsNoZeroRow() async throws {
        let feed = try await feed(.simpleFIN, history: "ALTER TABLE transactions DROP COLUMN starting_balance_flag;")
        try await feed.answer(balance: "25.00", [.init()])
        #expect(try await feed.sync().openingBalanceMinorUnits == nil)
        #expect(try await feed.state() == ["20990105 2500 -", "ok 2500"])
    }

    // Oracle gap: of two downloads in flight only the later one saves, and it opens the account once.
    @Test func overlappingFutureOnlyDownloadsOpenTheAccountOnce() async throws {
        let feed = try await feed(.simpleFIN)
        try await feed.answer(balance: "25.00", [.init()])
        let superseded = try await feed.store.downloadBankSyncPlan(accountID: "savings", budgetID: "group-1")
        let current = try await feed.store.downloadBankSyncPlan(accountID: "savings", budgetID: "group-1")
        await #expect(throws: BankSyncWorkflows.BankSyncStoreError.staleGeneration) {
            try await feed.store.bankSync.applyBankSyncPlan(superseded, budgetID: "group-1")
        }
        #expect(try await feed.store.bankSync.applyBankSyncPlan(current, budgetID: "group-1").openingBalanceMinorUnits == 0)
        let opened = try await feed.state()
        #expect(opened == ["20990105 0 1", "20990105 2500 0", "ok 2500"])
        #expect(try await !feed.sync().openingBalanceInserted)
        #expect(try await feed.state() == opened)
    }

    enum PeerChange: CaseIterable, Sendable {
        /// Another device imports the same bank row and deletes it.
        case importedAndDeleted
        /// Another device enters the row by hand.
        case entered
        /// Another device imports the row, then deletes it after the last match.
        case importedThenDeletedBeforeSaving
    }

    // Oracle gap: another device changes the only new row between this run's download and its save.
    @Test(arguments: PeerChange.allCases)
    func zeroOpeningNeedsItsRow(change: PeerChange) async throws {
        let fixtures = LocalFirstActualStoreTests()
        let feed = try await feed(.simpleFIN, history: Self.keepsDeletedRows)
        try await feed.store.bankSync.linkBankAccount("checking", to: fixtures.remoteAccount(id: "other"), budgetID: "group-1")
        try await feed.answer(balance: "25.00", [.init()])
        let database = try feed.store.requireDatabase(for: "group-1")
        // Two accounts, so each is matched again right before it saves.
        let run = try await feed.store.bankSyncPlans.downloadBankSyncRun(accountIDs: ["savings", "checking"], budgetID: "group-1")
        let initial = try #require(run.plans.first)
        #expect(initial.inserts.count == 1 && initial.openingBalance?.amountMinorUnits == 0)

        let imported = change != .entered
        _ = try await database.applyRemoteSyncMessages([
            fixtures.remoteMessage(index: 1, row: "peer", column: "acct", value: .string("savings")),
            fixtures.remoteMessage(index: 2, row: "peer", column: "date", value: .int(20990105)),
            fixtures.remoteMessage(index: 3, row: "peer", column: "amount", value: .int(2_500)),
            fixtures.remoteMessage(index: 4, row: "peer", column: "description", value: .string("coffee")),
            fixtures.remoteMessage(index: 5, row: "peer", column: "cleared", value: .int(1)),
            fixtures.remoteMessage(index: 6, row: "peer", column: "tombstone", value: .int(change == .importedAndDeleted ? 1 : 0))
        ] + (imported ? [
            fixtures.remoteMessage(index: 7, row: "peer", column: "financial_id", value: .string("ahead")),
            fixtures.remoteMessage(index: 8, row: "peer", column: "imported_description", value: .string("Coffee Shop"))
        ] : []))
        let reconcile = try #require(run.reconcile)
        let plan = try await reconcile(initial)
        #expect(plan.inserts.isEmpty)

        switch change {
        case .importedAndDeleted:
            // The row is gone, so the account is not opened, and the next good download can still open it.
            #expect(try await feed.store.bankSync.applyBankSyncPlan(plan, budgetID: "group-1").openingBalanceMinorUnits == nil)
            #expect(try await feed.state() == ["ok 2500"])
            #expect(try await feed.sync().openingBalanceMinorUnits == 2_500)
        case .entered:
            #expect(try await feed.store.bankSync.applyBankSyncPlan(plan, budgetID: "group-1").openingBalanceMinorUnits == 0)
            let opened = try await feed.state()
            #expect(opened == ["20990105 0 1", "20990105 2500 0", "ok 2500"])
            #expect(try await !feed.sync().openingBalanceInserted)
            #expect(try await feed.state() == opened)
        case .importedThenDeletedBeforeSaving:
            _ = try await database.applyRemoteSyncMessages([
                fixtures.remoteMessage(index: 9, row: "peer", column: "tombstone", value: .int(1))
            ])
            await #expect(throws: BankSyncWorkflows.BankSyncStoreError.staleGeneration) {
                try await feed.store.bankSync.applyBankSyncPlan(plan, budgetID: "group-1")
            }
            #expect(try await feed.state().count == 1)
        }
    }

    enum StaleZero: CaseIterable, Sendable {
        /// A debit entered by hand matches the bank's, then is deleted, so the debit is new too.
        case matchReleased
        /// The same with two bank rows that no ID, payee or amount tells apart.
        case identicalRowReleased
        /// One of two new rows is imported and deleted by another device.
        case oneRowDeleted
    }

    // Oracle gap: Sync All matches an account again after an earlier account saves, and another device
    // can change its rows in between. A zero opening worked out from the first match must not be saved.
    @Test(arguments: StaleZero.allCases)
    func syncAllRefusesAZeroOpeningItsRowsNoLongerSupport(change: StaleZero) async throws {
        let fixtures = LocalFirstActualStoreTests()
        let blank = change == .identicalRowReleased
        let entered = change == .matchReleased ? -2_500 : 2_500
        let feed = try await feed(blank ? .enableBanking : .simpleFIN, history: Self.keepsDeletedRows + (change == .oneRowDeleted ? "" : """
            INSERT INTO transactions (id, acct, date, amount, tombstone, cleared) VALUES ('h', 'savings', 20990105, \(entered), 0, 0);
            """))
        if blank {
            try await EnableBankingTestSupport.link(feed.store, accountID: "checking", remoteAccountID: "other", bankName: nil)
        } else {
            try await feed.store.bankSync.linkBankAccount("checking", to: fixtures.remoteAccount(id: "other"), budgetID: "group-1")
        }
        let (rows, balance): ([Feed.Row], Int) = switch change {
        case .matchReleased: ([.init(id: "in", payee: "New Payee"), .init(id: "out", amount: "-25.00", payee: "New Payee")], 2_500)
        case .identicalRowReleased: ([.init(id: "", payee: ""), .init(id: "", payee: "")], 2_500)
        case .oneRowDeleted: ([.init(id: "gone", payee: "New Payee"), .init(id: "kept", amount: "10.00", payee: "New Payee")], 3_500)
        }
        try await feed.answer(balance: balance == 2_500 ? "25.00" : "35.00", rows)
        let before = try await feed.state()

        // Checking saves first. The other device's change arrives while that save refreshes.
        let database = try feed.store.requireDatabase(for: "group-1")
        var arrived = false
        feed.store.seams.payeeSnapshotReadHook = { _ in
            guard !arrived else { return }
            arrived = true
            let row = change == .oneRowDeleted ? "peer" : "h"
            _ = try await database.applyRemoteSyncMessages((change == .oneRowDeleted ? [
                fixtures.remoteMessage(index: 1, row: row, column: "acct", value: .string("savings")),
                fixtures.remoteMessage(index: 2, row: row, column: "date", value: .int(20990105)),
                fixtures.remoteMessage(index: 3, row: row, column: "amount", value: .int(2_500)),
                fixtures.remoteMessage(index: 4, row: row, column: "financial_id", value: .string("gone"))
            ] : []) + [fixtures.remoteMessage(index: 5, row: row, column: "tombstone", value: .int(1))])
        }
        let model = BankSyncViewModel(store: feed.store, budgetID: "group-1", currency: .usd)
        await model.load()
        arrived = false
        await model.syncAll()
        feed.store.seams.payeeSnapshotReadHook = nil
        #expect(arrived)

        // Nothing of the second account is saved: no row, opening, status or balance.
        #expect(try await feed.state() == before.filter { $0 != "20990105 \(entered) 0" })
        #expect(model.lastRun?.summary.hasPrefix("Stopped after 1 of 2 accounts") == true)

        await model.syncAll()
        #expect(model.phase == .ready)
        let opened = try await feed.state()
        let live = opened.dropLast().compactMap { Int($0.split(separator: " ")[1]) }
        #expect(live.reduce(0, +) == balance, "\(opened)")
        #expect(opened.filter { $0.hasSuffix(" 1") } == ["20990105 \(change == .identicalRowReleased ? -2_500 : 2_500) 1"])
        #expect(opened.last == "ok \(balance)" && live.count == (change == .oneRowDeleted ? 2 : 3))

        await model.syncAll()
        #expect(try await feed.state() == opened)
    }

    // Oracle gap: the only new row can turn into a transfer leg this run just created. That still opens at zero.
    @Test func zeroOpeningKeepsATransferLegOfTheSameRun() async throws {
        let feed = try await feed(.simpleFIN, history: """
            CREATE TABLE rules (id TEXT PRIMARY KEY, conditions TEXT, actions TEXT, tombstone INTEGER);
            INSERT INTO rules VALUES ('out', '[{"field":"imported_payee","op":"is","value":"TO SAVINGS","type":"string"}]',
                '[{"field":"description","op":"set","value":"xfer-savings","type":"id"}]', 0);
            """)
        try await feed.store.bankSync.linkBankAccount(
            "checking", to: LocalFirstActualStoreTests().remoteAccount(id: "other"), budgetID: "group-1"
        )
        try await feed.answer(balance: "25.00", [.init()], other: .init(id: "debit", amount: "-25.00", payee: "TO SAVINGS"))
        let model = BankSyncViewModel(store: feed.store, budgetID: "group-1", currency: .usd)
        await model.load()
        await model.syncAll()

        #expect(model.phase == .ready)
        let opened = try await feed.state()
        #expect(opened == ["20990105 0 1", "20990105 2500 0", "ok 2500"])
        let queue = try await feed.store.requireDatabase(for: "group-1").queue
        #expect(try await queue.read {
            try String.fetchOne($0, sql: """
                SELECT a.financial_id FROM transactions a JOIN transactions b ON a.transferred_id = b.id AND b.transferred_id = a.id
                WHERE a.acct = 'savings' AND b.financial_id = 'debit'
                """)
        } == "ahead")
        await model.syncAll()
        #expect(try await feed.state() == opened)
    }
}
