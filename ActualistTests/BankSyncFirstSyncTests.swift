import GRDB
import Testing
@testable import Actualist

@MainActor
struct BankSyncFirstSyncTests {
    // Oracle gap: another device can populate an empty account while the provider is answering.
    @Test(arguments: [BankSyncProviderKind.simpleFIN, .enableBanking], [false, true])
    func remoteRowDuringDownloadRequiresFreshSync(provider: BankSyncProviderKind, opening: Bool) async throws {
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
        let amount: Int64 = opening ? 10_000 : 275
        _ = try await database.applyRemoteSyncMessages([
            fixtures.remoteMessage(index: 1, row: "peer", column: "acct", value: .string("savings")),
            fixtures.remoteMessage(index: 2, row: "peer", column: "date", value: .int(20260701)),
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
}
