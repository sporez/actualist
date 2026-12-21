import Foundation
import GRDB
import Testing
@testable import Actualist

/// Concurrency 5.4 (audit CA-17): a read that outlives its session, or that a
/// write reload superseded, must not publish into the caches. The read
/// publication hook parks each read after its database fetch.
extension LocalFirstActualStoreTests {
    @MainActor
    private final class ReadGate {
        let entered = TestLatch()
        let release = TestLatch()
        var armed = true

        func install(on store: LocalFirstActualStore, site: ReadPublicationSite) {
            store.seams.readPublicationHook = { [self] reached in
                guard reached == site, armed else { return }
                armed = false
                entered.trip()
                #expect(await release.wait(timeout: TestWait.defaultTimeout))
            }
        }
    }

    /// Starts `read`, parks it after its fetch, runs `whileParked`, then releases it.
    func parkedRead<T: Sendable>(
        _ site: ReadPublicationSite,
        on store: LocalFirstActualStore,
        read: @escaping @MainActor () async throws -> T,
        whileParked: () async throws -> Void
    ) async throws -> Result<T, any Error> {
        let gate = ReadGate()
        gate.install(on: store, site: site)
        let task = Task { try await read() }
        let parked = await gate.entered.wait(timeout: .seconds(20)) { gate.release.trip() }
        #expect(parked, "the read never reached its publication point")
        do {
            try await whileParked()
        } catch {
            gate.release.trip()
            _ = await task.result
            throw error
        }
        gate.release.trip()
        return await task.result
    }

    func reopenSameBudget(_ bundle: OpenedWritableStoreBundle) async throws {
        bundle.store.reset()
        #expect(try await bundle.store.openCachedBudget(bundle.budget))
    }

    @Test func reportsDashboardReadFromAClosedSessionIsNotPublished() async throws {
        let bundle = try await makeOpenedWritableStoreBundle()
        let range = ReportDateRange.dashboard(through: Date())
        let reader = bundle.store.reports
        let other = try installCachedBudget(in: bundle, fileID: "file-2", groupID: "group-2")
        let result = try await parkedRead(.reportsDashboard, on: bundle.store, read: {
            try await reader.refreshReportsDashboard(budgetID: "group-1", range: range)
        }, whileParked: {
            try await reopenSameBudget(bundle)
            #expect(reader.cachedDashboardCount == 0)
            try #require(try await bundle.store.openCachedBudget(other))
            _ = try await reader.refreshReportsDashboard(budgetID: other.syncID, range: range)
            #expect(reader.cachedReportsDashboard(budgetID: "group-1", range: range) == nil)
            try #require(try await bundle.store.openCachedBudget(bundle.budget))
        })

        #expect(throws: CancellationError.self) { try result.get() }
        #expect(reader.cachedDashboardCount == 0)
        #expect(reader.cachedReportsDashboard(budgetID: "group-1", range: range) == nil)
    }

    @Test func availableMonthsReadFromAClosedSessionIsNotPublished() async throws {
        let bundle = try await makeOpenedWritableStoreBundle(additionalFixtureSQL: """
            DELETE FROM transactions;
            DELETE FROM zero_budgets;
            """)
        let store = bundle.store
        let other = try installCachedBudget(in: bundle, fileID: "file-2", groupID: "group-2")
        let database = try #require(store.database)
        store.installTestSession(database: database, budgetID: "group-1")
        let opening = try #require(store.session)
        #expect(store.budget.cachedMonthCounts.budgets == 0)
        let result = try await parkedRead(.availableMonths, on: store, read: {
            try await store.budget.availableMonths(in: opening)
        }, whileParked: {
            try await reopenSameBudget(bundle)
            #expect(store.budget.cachedMonthCounts.budgets == 1)
            #expect(store.budget.cachedMonthCounts.months == 0)
            try #require(try await store.openCachedBudget(other))
            #expect(store.cachedBudgetMonth(budgetID: "group-1") == nil)
            #expect(store.budgetCurrency(budgetID: "group-1") == .usd)
            try #require(try await store.openCachedBudget(bundle.budget))
            let current = try #require(store.database)
            store.installTestSession(database: current, budgetID: "group-1")
        })

        #expect(throws: CancellationError.self) { try result.get() }
        #expect(store.budget.cachedMonthCounts.budgets == 0)
        let reopened = try #require(store.session)
        #expect(try await store.budget.availableMonths(in: reopened).isEmpty)
        #expect(store.budget.cachedMonthCounts.budgets == 1)
    }

    // Oracle gap: a remote edit can change the fallback during a suspended store read.
    @Test func fallbackMonthUsesTheSameListAsThePublishedSnapshot() async throws {
        let store = try await makeOpenedWritableStore()
        let database = try store.requireDatabase(for: "group-1")
        try await store.budget.refreshCaches([.monthList], after: .none, database: database, budgetID: "group-1")
        let result = try await parkedRead(.availableMonths, on: store, read: {
            try await store.budget.currentBudgetMonth(budgetID: "group-1", preferredMonth: "2026-06")
        }) {
            let applied = try await database.applyRemoteSyncMessagesTrackingInserts([ActualSyncDecodedMessage(
                timestamp: "2026-07-04T12:00:00.000Z-0000-peernode0000001",
                dataset: "transactions", row: "txn", column: "date", serializedValue: "N:20271204"
            )])
            try await store.cacheCoherence.apply(applied.change, database: database, budgetID: "group-1")
        }
        let loaded = try result.get()
        #expect(loaded.availableMonths.last == "2027-12")
        #expect(loaded.selectedMonth == loaded.availableMonths.last)
        #expect(loaded.month.month == loaded.selectedMonth)
        #expect(store.session?.budgetMonth.availableMonths == loaded.availableMonths)
        #expect(store.cachedBudgetMonth(budgetID: "group-1") == loaded)
    }

    /// A retained viewport reads through the same repository after switching
    /// away and back. Only the committed edit can cross that boundary.
    @Test func retainedBudgetRepositoryFollowsTheCurrentOpening() async throws {
        let bundle = try await makeOpenedWritableStoreBundle { _ in RecordingSyncTransport() }
        let store = bundle.store
        let repository = store.budget
        weak let firstOpening = store.session
        weak var otherOpening: BudgetSession?
        let budgetID = try #require(firstOpening?.budgetID)
        let generation = try #require(firstOpening?.generation)
        let other = try installCachedBudget(in: bundle, fileID: "file-2", groupID: "group-2")
        let month = "2026-07"
        let original = try await repository.budgetMonth(budgetID: budgetID, selectedMonth: month)
        try await repository.refreshCaches(
            [.monthList], after: .none, database: store.requireDatabase(for: budgetID), budgetID: budgetID
        )

        let result = try await parkedRead(.availableMonths, on: store, read: {
            try await repository.currentBudgetMonth(budgetID: budgetID, preferredMonth: month)
        }, whileParked: {
            let edited = try await repository.assignCategoryBudgetAndRefresh(
                categoryID: "groceries", budgeted: 62_500, budgetID: budgetID, month: month
            ) {}
            let committed = try #require(edited)
            #expect(committed.month != original.month)

            try #require(try await store.openCachedBudget(other))
            let second = try await repository.budgetMonth(budgetID: other.syncID, selectedMonth: month)
            #expect(second.month == original.month)
            otherOpening = store.session
            try #require(otherOpening?.budgetID == other.syncID)

            try #require(try await store.openCachedBudget(bundle.budget))
            let reopened = try #require(store.session)
            #expect(reopened !== firstOpening)
            #expect(reopened.generation > generation)
            #expect(store.budget === repository)
            let restored = try await repository.budgetMonth(budgetID: budgetID, selectedMonth: month)
            #expect(restored.month == committed.month)

            try bundle.keychain.saveActualSyncToken("token")
            try await store.openBudget(bundle.budget, serverURLString: "https://sync.example")
            #expect(store.session === reopened)
        })
        #expect(throws: CancellationError.self) { try result.get() }

        #expect(firstOpening == nil)
        #expect(otherOpening == nil)
        #expect(store.session?.budgetID == budgetID)

        let late = try await parkedRead(.budgetMonth, on: store, read: {
            try await repository.budgetMonth(budgetID: budgetID, selectedMonth: "2026-08")
        }) {
            try await reopenSameBudget(bundle)
            _ = try await repository.budgetMonth(budgetID: budgetID, selectedMonth: month)
        }
        #expect(throws: CancellationError.self) { try late.get() }
        #expect(store.cachedBudgetMonth(budgetID: budgetID)?.month.totalBudgeted == 62_500)

        let feeds = store.transactions
        let page = try await parkedRead(.transactionFeedPage, on: store, read: {
            try await feeds.refreshTransactions(budgetID: budgetID, scope: .account("checking"), query: .all)
        }) {
            let current = try #require(store.database)
            let applied = try await current.applyRemoteSyncMessagesTrackingInserts([ActualSyncDecodedMessage(
                timestamp: "2026-07-04T12:00:00.000Z-0000-peernode0000001",
                dataset: "transactions", row: "txn", column: "notes", serializedValue: "S:edited"
            )])
            try await store.cacheCoherence.apply(applied.change, database: current, budgetID: budgetID)
            try #require(try await store.openCachedBudget(other))
            try await feeds.refreshTransactions(budgetID: other.syncID, scope: .account("checking"), query: .all)
            let second = try #require(feeds.cachedTransactions(budgetID: other.syncID, scope: .account("checking"), query: .all))
            #expect(second.transactions.first?.notes != "edited")
            try #require(try await store.openCachedBudget(bundle.budget))
            #expect(feeds.cachedTransactions(budgetID: other.syncID, scope: .account("checking"), query: .all) == nil)
            try await feeds.refreshTransactions(budgetID: budgetID, scope: .account("checking"), query: .all)
        }
        #expect(throws: CancellationError.self) { try page.get() }
        let fresh = try #require(feeds.cachedTransactions(budgetID: budgetID, scope: .account("checking"), query: .all))
        #expect(fresh.transactions.first?.notes == "edited")
    }

    @Test func templateBrowserReadFromAClosedSessionIsNotPublished() async throws {
        let bundle = try await makeOpenedWritableStoreBundle()
        let reader = bundle.store.templates
        let other = try installCachedBudget(in: bundle, fileID: "file-2", groupID: "group-2")
        let result = try await parkedRead(.templateBrowser, on: bundle.store, read: {
            try await reader.categoryTemplateBrowserSnapshot(budgetID: "group-1")
        }, whileParked: {
            try await reopenSameBudget(bundle)
            #expect(bundle.store.session?.templateBrowser.snapshot == nil)
            try #require(try await bundle.store.openCachedBudget(other))
            _ = try await reader.categoryTemplateBrowserSnapshot(budgetID: other.syncID)
            #expect(bundle.store.session?.templateBrowser.snapshot != nil)
            try #require(try await bundle.store.openCachedBudget(bundle.budget))
        })

        #expect(throws: CancellationError.self) { try result.get() }
        #expect(bundle.store.session?.templateBrowser.snapshot == nil)
    }

    @Test func olderCategoryFeedReadCannotOverwriteAWriteReload() async throws {
        let bundle = try await makeOpenedWritableStoreBundle()
        let store = bundle.store
        try await store.transactions.refreshCategoryTransactions(budgetID: "group-1", categoryID: "groceries", month: "2026-07")
        let database = try #require(store.database)

        let result = try await parkedRead(.categoryFeed, on: store, read: {
            try await store.transactions.refreshCategoryTransactions(
                budgetID: "group-1", categoryID: "groceries", month: "2026-07"
            )
        }, whileParked: {
            let applied = try await database.applyRemoteSyncMessagesTrackingInserts([ActualSyncDecodedMessage(
                timestamp: "2026-07-04T12:00:00.000Z-0000-peernode0000001",
                dataset: "transactions", row: "txn", column: "notes", serializedValue: "S:newer"
            )])
            try await store.cacheCoherence.apply(applied.change, database: database, budgetID: "group-1")
        })

        _ = try result.get()
        let cached = try #require(store.transactions.cachedCategoryTransactions(
            budgetID: "group-1", categoryID: "groceries", month: "2026-07"
        ))
        #expect(cached.transactions.first { $0.id == "txn" }?.notes == "newer")

        let unread = try await parkedRead(.categoryFeed, on: store, read: {
            try await store.transactions.refreshCategoryTransactions(
                budgetID: "group-1", categoryID: "utilities", month: "2026-07"
            )
        }) {
            let applied = try await database.applyRemoteSyncMessagesTrackingInserts([ActualSyncDecodedMessage(
                timestamp: "2026-07-04T12:01:00.000Z-0000-peernode0000001",
                dataset: "transactions", row: "txn", column: "category", serializedValue: "S:utilities"
            )])
            try await store.cacheCoherence.apply(applied.change, database: database, budgetID: "group-1")
        }
        try unread.get()
        let retry = try #require(store.transactions.cachedCategoryTransactions(
            budgetID: "group-1", categoryID: "utilities", month: "2026-07"
        ))
        #expect(retry.transactions.first?.id == "txn")
    }

    @Test func olderUncategorizedFeedReadCannotOverwriteAWriteReload() async throws {
        let bundle = try await makeOpenedWritableStoreBundle(additionalFixtureSQL: """
            INSERT INTO transactions (id, acct, date, amount, tombstone, notes)
            VALUES ('loose', 'checking', 20260704, -100, 0, 'old');
            """)
        let store = bundle.store
        _ = try await store.transactions.uncategorizedTransactions(budgetID: "group-1", month: "2026-07")
        let database = try #require(store.database)

        let result = try await parkedRead(.uncategorizedFeed, on: store, read: {
            try await store.transactions.uncategorizedTransactions(budgetID: "group-1", month: "2026-07")
        }, whileParked: {
            let applied = try await database.applyRemoteSyncMessagesTrackingInserts([ActualSyncDecodedMessage(
                timestamp: "2026-07-04T12:00:00.000Z-0000-peernode0000001",
                dataset: "transactions", row: "loose", column: "notes", serializedValue: "S:newer"
            )])
            try await store.cacheCoherence.apply(applied.change, database: database, budgetID: "group-1")
        })

        let returned = try result.get()
        let cached = try #require(store.transactions.cachedUncategorizedTransactions(budgetID: "group-1", month: "2026-07"))
        #expect(cached.transactions.first { $0.id == "loose" }?.notes == "newer")
        #expect(returned == cached)
    }

    @Test func launchWarmupDoesNotOverwriteANewerPendingCountWithAnOlderRead() async throws {
        let bundle = try await makeOpenedWritableStoreBundle()
        let store = bundle.store
        let database = try #require(store.database)

        try await database.saveLocalSyncCheckpoint(.init(
            lastSyncedAt: .distantPast, lastAppliedMessageCount: 3, lastUploadedMessageCount: 4
        ))
        let result: Result<Void, any Error> = try await parkedRead(.launchWarmupSyncStatus, on: store, read: {
            await store.budgetLaunch.warmLaunchCaches(budgetID: "group-1")
        }, whileParked: {
            var builder = LocalFirstSyncMessageBuilder()
            let draft = try builder.makeMessage(
                dataset: "accounts", row: "warm-write", column: "name", value: .string("Warm")
            )
            #expect(try await database.commitLocalSyncMessagesAndEnqueue([draft]).appliedCount == 1)
            await store.recordSyncStatus(budgetID: "group-1", uploadedCount: 1, appliedCount: 2, error: nil)
        })

        try result.get()
        let status = try #require(store.syncStatus(budgetID: "group-1"))
        #expect(status.pendingLocalMessageCount == 1)
        #expect(status.lastAppliedMessageCount == 2)
        #expect(status.lastUploadedMessageCount == 1)
        #expect(status.lastSyncedAt != .distantPast)
    }

    @Test func launchSeedIgnoresASnapshotWhoseRevisionAdvancedWhileItWasBeingRead() async throws {
        let bundle = try await makeOpenedWritableStoreBundle()
        let store = bundle.store
        let original = try #require(store.cachedBudgetMonth(budgetID: "group-1"))
        let files = try bundle.fileManager.launchSnapshotFiles(fileID: "file-1")
        store.reset()
        let queue = try DatabaseQueue(path: bundle.fileManager.databaseURL(fileID: "file-1").path)

        let gate = ReadGate()
        gate.install(on: store, site: .launchSeed)
        let reopen = Task { try await store.openCachedBudget(bundle.budget) }
        let parked = await gate.entered.wait(timeout: .seconds(20)) { gate.release.trip() }
        #expect(parked)
        // A write advances the persistent revision while the snapshot is in hand.
        _ = try files.advanceRevision()
        try await queue.write { db in
            try db.execute(
                sql: "UPDATE zero_budgets SET amount = 88888 WHERE month = 202607 AND category = 'groceries'"
            )
        }
        gate.release.trip()
        #expect(try await reopen.value)

        let seeded = try #require(store.cachedBudgetMonth(budgetID: "group-1"))
        #expect(seeded.month != original.month)
        #expect(store.session?.budgetMonth.availableMonths == seeded.availableMonths)
        #expect(store.budgetCurrency(budgetID: "group-1") == seeded.currency)
        #expect(try files.readRevisionAndSnapshot().snapshot?.month == seeded.month)
    }
}
