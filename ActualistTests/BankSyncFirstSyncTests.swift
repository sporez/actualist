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

        /// The server's answer for one booked row, read by the production decoders.
        @MainActor func answer(balance: String, amount: String, id: String, payee: String, day: String = "2099-01-05") async throws {
            let row = """
                {"transactionId":"\(id)","date":"\(day)","postedDate":"\(day)","payeeName":"\(payee)","booked":true,
                 "transactionAmount":{"amount":"\(amount)","currency":"USD"}}
                """
            let cents = try #require(BankSyncAmounts.minorUnits(fromDecimal: balance))
            let account = """
                {"transactions":{"all":[\(row)],"booked":[\(row)],"pending":[]},"startingBalance":\(cents),
                 "balances":[{"balanceType":"CLAV","balanceAmount":{"amount":"\(balance)","currency":"USD"}}]}
                """
            switch provider {
            case .simpleFIN:
                await simpleFIN.setResponse(try SimpleFINDownloadDecoder.decodeTransactionsResponse(
                    from: Data(#"{"status":"ok","data":{"remote":\#(account)}}"#.utf8)
                ))
            case .enableBanking:
                await enableBanking.setAnswer(.success(try ActualServerEnableBankingClient.decodeTransactionsResponse(
                    from: Data(#"{"status":"ok","data":\#(account)}"#.utf8)
                )), for: "remote")
            }
        }

        @MainActor @discardableResult func sync() async throws -> BankSyncReview.ApplyResult {
            let plan = try await store.downloadBankSyncPlan(accountID: "savings", budgetID: "group-1")
            return try await store.bankSync.applyBankSyncPlan(plan, budgetID: "group-1")
        }

        /// Every live row as its day, amount and opening flag, then the stored status and bank balance.
        @MainActor func state() async throws -> [String] {
            let queue = try await store.requireDatabase(for: "group-1").queue
            return try await queue.read { db in
                try String.fetchAll(db, sql: """
                    SELECT coalesce(date, 'undated') || ' ' || amount || ' ' || coalesce(starting_balance_flag, 0)
                    FROM transactions WHERE acct = 'savings' AND tombstone = 0 ORDER BY date, amount, starting_balance_flag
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
        try await feed.answer(balance: balance, amount: "25.00", id: anonymous ? "" : "ahead", payee: anonymous ? "" : "Scheduled Credit")

        let first = try await feed.sync()
        #expect(first.openingBalanceMinorUnits == opening)
        let opened = try await feed.state()
        #expect(opened.sorted() == ["20990105 2500 0", "20990105 \(opening) 1", "ok \(opening + 2_500)"].sorted())

        switch state {
        case .zeroOpeningAfterFailure:
            await feed.enableBanking.setAnswer(.failure(.transport(.timedOut)), for: "remote")
            _ = try? await feed.sync()
            #expect(try await feed.state().last == "timed-out 2500")
            try await feed.answer(balance: balance, amount: "25.00", id: "", payee: "")
        case .zeroOpeningRelinked:
            try await feed.store.bankSync.unlinkBankAccount("savings", budgetID: "group-1")
            #expect(try await feed.state().last == "none none")
            try await feed.store.bankSync.linkBankAccount(
                "savings", to: LocalFirstActualStoreTests().remoteAccount(id: "remote"), budgetID: "group-1"
            )
        case .zeroOpeningOtherRow:
            try await feed.answer(balance: "65.00", amount: "40.00", id: "ahead-2", payee: "Second Credit")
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
        try await feed.answer(balance: "125.00", amount: "25.00", id: "ahead", payee: "Scheduled Credit")

        #expect(try await feed.sync().openingBalanceMinorUnits == 10_000)
        let opened = try await feed.state()
        #expect(opened.sorted() == (before + ["20990105 2500 0", "20990105 10000 1", "ok 12500"]).sorted())
        #expect(try await !feed.sync().openingBalanceInserted)
        #expect(try await feed.state() == opened)
    }
}
