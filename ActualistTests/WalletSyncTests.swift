import Foundation
import GRDB
import Testing
@testable import Actualist

/// The bank oracle doesn't cover device authorization, cutoff, link lifetime or alert delivery.
@MainActor
struct WalletSyncTests {
    @MainActor
    private struct Fixture {
        let store: LocalFirstActualStore
        let client = TestWalletClient()
        let repository: WalletImportWorkflows
        let queue: DatabaseQueue
        let link: WalletLink

        init(preferences: String = "") async throws {
            let bundle = try await LocalFirstActualStoreTests().makeOpenedWritableStoreBundle(
                additionalFixtureSQL: LocalFirstActualStoreTests.walletImportColumnsSQL + preferences
            )
            store = bundle.store
            store.openedServerURLString = "https://budget.example.com"
            let database = try store.requireDatabase(for: "group-1")
            queue = await database.queue
            repository = WalletImportWorkflows(store: store, client: client)
            link = WalletLink(source: client.shared[0], accountID: "savings", cutoff: Date().addingTimeInterval(-9_000_000))
            try await repository.link([link], budgetID: "group-1", generation: repository.generation)
            client.fields = [WalletTransactionFields(
                id: UUID(), amount: 8, creditDebitIndicator: .debit, merchantName: "Cafe",
                transactionDescription: "Coffee", transactionDate: link.cutoff, status: .booked,
                walletAccountID: link.source.id.uuidString.lowercased()
            )]
        }

        func stored() async throws -> WalletLink {
            let snapshot = try await repository.snapshot(budgetID: "group-1")
            return try #require(snapshot.links.first)
        }

        func sync(notificationID: String? = nil) async throws -> BankSyncReview.ApplyResult {
            try await repository.sync(stored(), budgetID: "group-1", notificationID: notificationID)
        }
    }

    @Test func authorizedIntervalOpeningBalanceAndNotificationCommitTogether() async throws {
        let fixture = try await Fixture()
        let client = fixture.client
        client.currentBalance = 1_000
        var other = client.fields[0]
        other.id = UUID()
        other.walletAccountID = UUID().uuidString.lowercased()
        var early = client.fields[0]
        early.id = UUID()
        early.transactionDate = fixture.link.cutoff.addingTimeInterval(-1)
        client.fields += [early, other]
        let saved = try await fixture.sync(notificationID: "alert")
        #expect(saved.insertedCount == 1 && saved.openingBalanceInserted)
        let database = try fixture.store.requireDatabase(for: "group-1")
        let pending = try await PendingNewTransactionSQL.pendingNewTransactionIDsByAccount(in: database)
        #expect(Set(pending["savings"] ?? []) == Set(saved.insertedTransactionIDs))
        let amounts = try await fixture.queue.read { db in
            try Int.fetchAll(db, sql: "SELECT amount FROM transactions WHERE acct = 'savings' ORDER BY amount")
        }
        #expect(amounts == [-800, 1_800])
        let again = try await fixture.sync()
        #expect(again.insertedCount == 0 && !again.openingBalanceInserted)
        #expect(client.balanceRequests == 1 && !client.requests.contains(true))
        #expect(try await fixture.stored().lastSync != nil)
    }

    @Test(arguments: [true, false])
    func oldPendingPurchaseCanPostAfterALongPause(importPending: Bool) async throws {
        let fixture = try await Fixture(preferences: importPending ? "" : """
            CREATE TABLE preferences (id TEXT PRIMARY KEY, value TEXT, tombstone INTEGER);
            INSERT INTO preferences VALUES ('sync-import-pending-savings', 'false', 0);
            """)
        fixture.client.fields[0].status = .pending
        let pending = try await fixture.sync()
        #expect(pending.insertedCount == (importPending ? 1 : 0))
        fixture.client.fields[0].amount = 9
        fixture.client.fields[0].status = .booked
        _ = try await fixture.sync()
        let amounts = try await fixture.queue.read { db in
            try Int.fetchAll(db, sql: "SELECT amount FROM transactions WHERE acct = 'savings' AND cleared = 1")
        }
        #expect(amounts == (importPending ? [-800] : [-900]))
        #expect(fixture.client.queries.allSatisfy { $0.0 == fixture.link.source.id && $0.1 == fixture.link.cutoff })
    }

    @Test func narrowedAccessDoesNotAdvanceAndRetryUsesTheSameCutoff() async throws {
        let fixture = try await Fixture()
        let client = fixture.client
        fixture.store.seams.walletImportBeforeCommitHook = { _ in client.shared = [] }
        await #expect(throws: WalletAccessError.accountChanged) { _ = try await fixture.sync() }
        let failed = try await fixture.stored()
        #expect(failed.lastSync == nil && failed.result != nil)
        fixture.store.seams.walletImportBeforeCommitHook = nil
        client.shared = [fixture.link.source]
        let retry = try await fixture.sync()
        #expect(retry.insertedCount == 1)
        #expect(client.queries.map(\.1) == [fixture.link.cutoff, fixture.link.cutoff])
    }

    @Test(arguments: ["unlink", "close", "switch"])
    func retiringALinkDuringImportRefusesTheWrite(reason: String) async throws {
        let fixture = try await Fixture()
        let repository = fixture.repository
        let link = fixture.link
        let queue = fixture.queue
        fixture.store.seams.walletImportBeforeCommitHook = { [weak store = fixture.store] _ in
            do {
                switch reason {
                case "unlink":
                    try await repository.unlink(link, budgetID: "group-1", generation: repository.generation)
                    var replacement = link
                    replacement.id = UUID()
                    try await repository.link([replacement], budgetID: "group-1", generation: repository.generation)
                case "close":
                    try await queue.write { db in try db.execute(sql: "UPDATE accounts SET closed = 1 WHERE id = 'savings'") }
                default: store?.reset()
                }
            } catch { Issue.record(error) }
        }
        await #expect(throws: (any Error).self) { _ = try await fixture.sync() }
        let count = try await queue.read { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM transactions WHERE acct = 'savings'")
        }
        #expect(count == 0)
        let current = repository.cachedLinks(budgetID: "group-1")?.links.first
        switch reason {
        case "unlink":
            let replacement = try #require(current)
            #expect(replacement.id != link.id && replacement.result == nil && replacement.lastSync == nil)
        case "close":
            #expect(current?.result == WalletAccessError.destinationChanged.errorDescription)
        default:
            #expect(current == nil)
        }
    }
}
