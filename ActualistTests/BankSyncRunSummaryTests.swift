import Foundation
import Testing
@testable import Actualist

/// The bank oracles verify imports and durable statuses, not local run copy.
struct BankSyncRunSummaryTests {
    @Test(arguments: [
        (1, 0, 0, 0, false, "1 account synced\nNo changes"),
        (6, 0, 3, 2, false, "6 accounts synced\n3 added · 2 updated"),
        (5, 1, 0, 0, false, "5 of 6 accounts synced\nNo changes · 1 needs attention"),
        (0, 2, 0, 0, false, "No accounts synced\n2 need attention"),
        (1, 0, 0, 0, true, "1 account synced\n1 opening balance added")
    ])
    func counts(synced: Int, failed: Int, added: Int, updated: Int, opening: Bool, expected: String) {
        var tally = BankSyncRunTally()
        for index in 0..<synced {
            tally.record(.init(
                insertedCount: index == 0 ? added : 0, updatedCount: index == 0 ? updated : 0,
                openingBalanceMinorUnits: opening ? 100 : nil, insertedTransactionIDsByAccount: [:]
            ), skipped: false)
        }
        for _ in 0..<failed { tally.recordSkipped() }
        #expect(tally.presentation().text == expected)
    }

    @Test(arguments: ["stopped", "thrown", "wallet", "paced"])
    func combinedRun(scenario: String) {
        let matched = BankSyncReview.ApplyResult(
            insertedCount: 0, updatedCount: 0, openingBalanceMinorUnits: nil, insertedTransactionIDsByAccount: [:]
        )
        var remote = BankSyncRunTally()
        var wallet = BankSyncRunTally()
        wallet.record(matched, skipped: false)
        switch scenario {
        case "stopped":
            remote.record(matched, skipped: false)
            remote.recordSkipped()
            let stopped = remote.stopped(total: 5, cancelled: true)?.includingWallet(wallet)
            #expect(stopped?.presentation().text == "Stopped after 3 of 6 accounts\nNo changes · 1 needs attention")
        case "wallet":
            remote.record(matched, skipped: false)
            wallet.recordSkipped()
            #expect(remote.includingWallet(wallet).presentation().text == "2 of 3 accounts synced\nNo changes · 1 needs attention")
        case "thrown":
            let thrown = remote.stopped(total: 5, cancelled: false, simpleFIN: true)
            #expect(thrown?.includingWallet(wallet).presentation().text == "1 account synced\nNo changes · SimpleFIN accounts were not synced.")
        default:
            let old = BankSyncLastRun(finishedAt: Date(), trigger: .background, summary: "SimpleFIN accounts were not synced.")
            wallet.keepSimpleFINFailure(of: old)
            let paced = wallet.lastRun(trigger: .background)
            #expect(paced.summary == "1 account synced\nNo changes · SimpleFIN accounts were not synced.")
        }
    }

    // The server oracle cannot exercise malformed device-local SQLite records.
    @MainActor
    @Test(arguments: ["negative", "overflow", "excessive", "inconsistent", "opening", "integer"])
    func malformedTallyKeepsPlainSummary(scenario: String) async throws {
        let synced = scenario == "overflow" ? Int.max : 1
        let updated = scenario == "negative" ? -1 : (scenario == "excessive" ? 100_000_000 : 0)
        let attempted = scenario == "inconsistent" ? 1 : 3
        let opening = scenario == "opening" ? 2 : 0
        let json = """
            {"finishedAt":1,"tally":{"syncedCount":\(synced),"skippedCount":1,"insertedCount":0,
            "updatedCount":\(updated),"openingBalanceCount":\(opening),"skippedUnsupportedRule":false,
            "stoppedTotal":\(attempted)}}
            """
        let value = scenario == "integer" ? "42" : "CAST('\(json)' AS BLOB)"
        let url = try LocalFirstActualStoreTests().makeSQLiteFixture(extraSQL: """
            CREATE TABLE actualist_bank_sync_last_run (id INTEGER PRIMARY KEY, finished_at REAL, trigger TEXT, summary TEXT, tally BLOB);
            INSERT INTO actualist_bank_sync_last_run VALUES (1, 1, 'manual', 'Original result', \(value));
            """)
        let database = try await TestDatabaseFixtures.openedDatabase(at: url)
        let run = try #require(try await BankSyncRunSQL.bankSyncLastRun(in: database))
        #expect(run.tally == nil && run.summary == "Original result")
    }
}
