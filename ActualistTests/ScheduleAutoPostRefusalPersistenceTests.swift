import Foundation
import GRDB
import Testing
@testable import Actualist

@MainActor
@Suite("Schedule auto-post refusal persistence")
struct ScheduleAutoPostRefusalPersistenceTests {
    private let helpers = ScheduleAdvancementTests()
    private static let today = "2026-09-30"
    private static let budgetID = "budget"
    private static let deletingActions = #"[{"op":"link-schedule","value":"rent"},{"op":"delete-transaction","value":""}]"#

    private func refusedFixture() async throws -> (url: URL, database: BudgetDatabase) {
        try await helpers.makeDatabase(
            extraSQL: helpers.oneTimeScheduleSQL(
                scheduleID: "rent", dayID: Self.today, amount: -10_000, actionsJSON: Self.deletingActions
            )
        )
    }

    private func refusal(
        _ id: String = "rent", day: String = "2026-09-30", _ reason: SchedulePostingRefusal = .ruleDeletesTransaction
    ) -> ScheduleAutoPostRefusal {
        ScheduleAutoPostRefusal(scheduleID: id, scheduleName: id, occurrenceDayID: day, refusal: reason)
    }

    @Test func aFinishedRunStoresRefusalsAndAReopenedDatabaseReadsThem() async throws {
        let fixture = try await refusedFixture()

        let result = try await SchedulePostingSQL.advanceSchedules(budgetID: Self.budgetID, today: Self.today, in: fixture.database)

        #expect(result.refusalsReplaced)
        #expect(try await SchedulePostingSQL.scheduleAutoPostRefusals(in: fixture.database) == [refusal()])
        let reopened = try await TestDatabaseFixtures.openedDatabase(at: fixture.url, localNodeID: "reopened-node")
        #expect(try await SchedulePostingSQL.scheduleAutoPostRefusals(in: reopened) == [refusal()])
    }

    @Test func aNewSuccessfulRunReplacesTheStoredSet() async throws {
        let fixture = try await refusedFixture()
        _ = try await SchedulePostingSQL.advanceSchedules(budgetID: Self.budgetID, today: Self.today, in: fixture.database)

        // The next day's run refuses the same missed occurrence again; the set is replaced, not appended.
        _ = try await SchedulePostingSQL.advanceSchedules(budgetID: Self.budgetID, today: "2026-10-01", in: fixture.database)

        #expect(try await SchedulePostingSQL.scheduleAutoPostRefusals(in: fixture.database) == [refusal(day: "2026-09-30")])

        // With no remaining schedule the next run reaches replacement without a posting commit.
        try await fixture.database.queue.write { db in
            try db.execute(sql: "UPDATE schedules SET tombstone = 1 WHERE id = 'rent'")
        }
        fixture.database.invalidateSessionWrites()
        let retired = try await SchedulePostingSQL.advanceSchedules(
            budgetID: Self.budgetID, today: "2026-10-02", in: fixture.database
        )
        #expect(!retired.refusalsReplaced)
        #expect(try await SchedulePostingSQL.scheduleAutoPostRefusals(in: fixture.database) == [refusal()])
        await SchedulePostingSQL.allowScheduleAutoPostingAgainToday(in: fixture.database)
        #expect(try helpers.metadataObject(beside: fixture.url)["lastScheduleRun"] as? String == "2026-10-01")
    }

    @Test func aFailedSyncRunKeepsTheStoredRefusals() async throws {
        let fixture = try await refusedFixture()
        _ = try await SchedulePostingSQL.advanceSchedules(budgetID: Self.budgetID, today: Self.today, in: fixture.database)

        _ = try await SchedulePostingSQL.advanceSchedules(
            budgetID: Self.budgetID, today: "2026-10-01", postingAllowed: false,
            in: fixture.database
        )

        #expect(try await SchedulePostingSQL.scheduleAutoPostRefusals(in: fixture.database) == [refusal()])
    }

    @Test func removalDeletesOnlyTheExactOccurrence() async throws {
        let fixture = try await refusedFixture()
        _ = try await SchedulePostingSQL.advanceSchedules(budgetID: Self.budgetID, today: Self.today, in: fixture.database)

        try await SchedulePostingSQL.removeScheduleAutoPostRefusals([refusal(day: "2026-09-01")], in: fixture.database)
        #expect(try await SchedulePostingSQL.scheduleAutoPostRefusals(in: fixture.database) == [refusal()])
        fixture.database.invalidateSessionWrites()
        await #expect(throws: CancellationError.self) {
            try await SchedulePostingSQL.removeScheduleAutoPostRefusals([refusal()], in: fixture.database)
        }
        #expect(try await SchedulePostingSQL.scheduleAutoPostRefusals(in: fixture.database) == [refusal()])
        let reopened = try await TestDatabaseFixtures.openedDatabase(at: fixture.url, localNodeID: "reopened-node")
        try await SchedulePostingSQL.removeScheduleAutoPostRefusals([refusal()], in: reopened)
        #expect(try await SchedulePostingSQL.scheduleAutoPostRefusals(in: reopened).isEmpty)
    }

    @Test func aBudgetWithoutTheTableReadsNoRefusals() async throws {
        let fixture = try await helpers.makeDatabase()
        #expect(try await SchedulePostingSQL.scheduleAutoPostRefusals(in: fixture.database).isEmpty)
        try await SchedulePostingSQL.removeScheduleAutoPostRefusals([refusal()], in: fixture.database)
    }

    @Test func everyRefusalReasonRoundTripsThroughItsRawValue() {
        let all: [SchedulePostingRefusal] = [
            .invalidCommand, .unsupportedOccurrence, .accountUnavailable, .occurrenceUnavailable,
            .occurrenceDateMismatch, .draftMismatch, .ruleDeletesTransaction, .ruleChangedScheduleLink,
            .unsupportedBudgetSchema, .referencedRowUnavailable
        ]
        for reason in all {
            #expect(SchedulePostingRefusal(rawValue: reason.rawValue) == reason)
        }
    }

    // MARK: Reconciler

    private func loaded(
        nextDate: String?, status: ScheduleStatus, completed: Bool = false, present: Bool = true
    ) async throws -> LoadedSchedules {
        let fixture = try await helpers.makeDatabase(extraSQL: present ? helpers.oneTimeScheduleSQL(
            scheduleID: "rent", dayID: nextDate ?? Self.today, amount: -10_000, actionsJSON: Self.deletingActions
        ) + (completed ? "UPDATE schedules SET completed = 1 WHERE id = 'rent';" : "") : "")
        let schedules = try await ScheduleSQL.fetchSchedules(budgetID: Self.budgetID, today: Self.today, in: fixture.database)
        if present { #expect(schedules.detail(id: "rent")?.status == status) }
        return schedules
    }

    @Test func aRefusalStaysWhileTheSameOccurrenceIsStillDue() async throws {
        let schedules = try await loaded(nextDate: Self.today, status: .due)
        #expect(ScheduleAutoPostRefusalReconciler.retained([refusal()], in: schedules) == [refusal()])
    }

    @Test func aRefusalStaysWhileTheSameOccurrenceIsStillMissed() async throws {
        let schedules = try await loaded(nextDate: "2026-09-25", status: .missed)
        let stored = refusal(day: "2026-09-25")
        #expect(ScheduleAutoPostRefusalReconciler.retained([stored], in: schedules) == [stored])
    }

    @Test func aRefusalEndsWhenTheNextDateMoved() async throws {
        let schedules = try await loaded(nextDate: "2026-09-25", status: .missed)
        #expect(ScheduleAutoPostRefusalReconciler.retained([refusal(day: "2026-09-20")], in: schedules).isEmpty)
    }

    @Test func aRefusalEndsWhenTheScheduleIsCompletedOrDeleted() async throws {
        let completed = try await loaded(nextDate: Self.today, status: .completed, completed: true)
        #expect(ScheduleAutoPostRefusalReconciler.retained([refusal()], in: completed).isEmpty)
        let missing = try await loaded(nextDate: nil, status: .due, present: false)
        #expect(ScheduleAutoPostRefusalReconciler.retained([refusal()], in: missing).isEmpty)
    }

    @Test func aRefusalEndsWhenTheOccurrenceIsPosted() async throws {
        let fixture = try await helpers.makeDatabase(
            extraSQL: helpers.oneTimeScheduleSQL(scheduleID: "rent", dayID: Self.today, amount: -10_000)
                + "INSERT INTO transactions (id, acct, date, amount, schedule) VALUES ('t', 'checking', 20260930, -10000, 'rent');"
        )
        let schedules = try await ScheduleSQL.fetchSchedules(budgetID: Self.budgetID, today: Self.today, in: fixture.database)
        #expect(schedules.detail(id: "rent")?.status == .paid)
        #expect(ScheduleAutoPostRefusalReconciler.retained([refusal()], in: schedules).isEmpty)
    }
}

@MainActor
@Suite("Schedule auto-post refusals in the store")
struct ScheduleAutoPostRefusalStoreTests {
    private let support = LocalFirstActualStoreTests()

    private static var refusalSchedulesSQL: String {
        // Delete rule: automatic posting refuses it on every run.
        ScheduleAdvancementTests.storeScheduleSQL
            .replacingOccurrences(
                of: #"'[{"op":"link-schedule","value":"rent"}]'"#,
                with: #"'[{"op":"link-schedule","value":"rent"},{"op":"delete-transaction","value":""}]'"#
            )
    }

    @Test func refusalsSurviveARelaunchTheSameDayAndReloadOnRefresh() async throws {
        let bundle = try await support.makeOpenedWritableStoreBundle(
            syncTransportFactory: { _ in MerkleAwareSyncTransport() }, additionalFixtureSQL: Self.refusalSchedulesSQL
        )
        let store = bundle.store
        store.openedServerURLString = "https://sync.example.com"
        let lane = try #require(store.syncLane)
        let database = try #require(store.database)
        let today = TestLocalDay.today()

        let before = try #require(store.cacheCoherence.revision(of: [.schedules], budgetID: "group-1"))
        let entered = TestLatch()
        let release = TestLatch()
        store.seams.scheduleReadHook = { [weak store] _, _ in
            store?.seams.scheduleReadHook = nil
            entered.trip()
            #expect(await release.wait(timeout: TestWait.defaultTimeout))
        }
        let older = Task { try await store.schedules.refreshSchedules(budgetID: "group-1", asOf: today) }
        #expect(await entered.wait(timeout: TestWait.defaultTimeout) { release.trip() })

        // Account groups refresh before schedules and do not themselves invalidate schedules.
        store.cacheCoherence.recordPending(
            BudgetDataChange(tables: ["account_groups"], scope: .tables),
            database: database, budgetID: "group-1", generation: store.budgetSessionGeneration
        )
        let advancement = try await support.parkedRead(.accountGroups, on: store, read: {
            // A flush requested inside a running flush sets the lane's retry flag.
            try await lane.run(.flush) { _ in
                await store.schedules.advanceSchedulesAfterSync(
                    budgetID: "group-1", database: database, generation: store.budgetSessionGeneration
                )
            }
        }, whileParked: {
            release.trip()
            await #expect(throws: CancellationError.self) { try await older.value }
            #expect(store.schedules.scheduleAutoPostRefusals.map(\.scheduleID) == ["rent"])
        })
        try advancement.get()
        #expect(!lane.flushRequestedAgain)
        let after = try #require(store.cacheCoherence.revision(of: [.schedules], budgetID: "group-1"))
        #expect(after > before)
        #expect(store.schedules.cachedSchedules(budgetID: "group-1")?.detail(id: "rent")?.status == .due)
        #expect(store.schedules.scheduleAutoPostRefusals.map(\.scheduleID) == ["rent"])

        // A relaunch loses the in-memory copy, and today's run is skipped by the marker.
        store.schedules.invalidateScheduleCache(budgetID: "group-1")
        #expect(store.schedules.scheduleAutoPostRefusals.map(\.scheduleID) == ["rent"])
        try await support.reopenSameBudget(bundle)
        let reopened = try #require(store.database)
        await store.schedules.advanceSchedulesAfterSync(
            budgetID: "group-1", database: reopened, generation: store.budgetSessionGeneration
        )
        #expect(store.schedules.scheduleAutoPostRefusals.isEmpty)

        _ = try await store.schedules.refreshSchedules(budgetID: "group-1", asOf: today)
        #expect(store.schedules.scheduleAutoPostRefusals.map(\.scheduleID) == ["rent"])
        #expect(store.schedules.scheduleAutoPostRefusals.first?.refusal == .ruleDeletesTransaction)

        // Yesterday's refusal is still due, but automatic posting has since been disabled.
        let helpers = ScheduleAdvancementTests()
        let url = try bundle.fileManager.databaseURL(fileID: "file-1")
        var metadata = try helpers.metadataObject(beside: url)
        let yesterday = try #require(ActualDateOnly.shiftedDayID(today, byDays: -1))
        metadata["lastScheduleRun"] = yesterday
        try JSONSerialization.data(withJSONObject: metadata).write(to: bundle.fileManager.metadataURL(fileID: "file-1"))
        try await reopened.queue.write { db in
            try db.execute(sql: "UPDATE schedules SET posts_transaction = 0 WHERE id = 'rent'")
        }
        try await support.reopenSameBudget(bundle)
        let next = try #require(store.database)
        #expect(store.schedules.scheduleAutoPostRefusals.isEmpty)
        #expect(try await SchedulePostingSQL.scheduleAutoPostRefusals(in: next).map(\.scheduleID) == ["rent"])
        let priorRevision = try #require(store.cacheCoherence.revision(of: [.schedules], budgetID: "group-1"))
        // Suspend the old read after it fetched the refusal, through today's replacement.
        store.seams.scheduleReadHook = { [weak store] budgetID, _ in
            guard let store else { return }
            store.seams.scheduleReadHook = nil
            await store.schedules.advanceSchedulesAfterSync(
                budgetID: budgetID, database: next, generation: store.budgetSessionGeneration
            )
        }
        await #expect(throws: CancellationError.self) {
            try await store.schedules.refreshSchedules(budgetID: "group-1", asOf: today)
        }
        let clearedRevision = try #require(store.cacheCoherence.revision(of: [.schedules], budgetID: "group-1"))
        #expect(clearedRevision > priorRevision)
        #expect(try helpers.scheduleTransactionCount("rent", url) == 0)
        #expect(try await SchedulePostingSQL.scheduleAutoPostRefusals(in: next).isEmpty)
        #expect(store.schedules.scheduleAutoPostRefusals.isEmpty)

        // A non-object metadata file prevents saving the marker after the refusal commits.
        try await next.queue.write { db in
            try db.execute(sql: "UPDATE schedules SET posts_transaction = 1 WHERE id = 'rent'")
        }
        try Data("[]".utf8).write(to: bundle.fileManager.metadataURL(fileID: "file-1"))
        await store.schedules.advanceSchedulesAfterSync(
            budgetID: "group-1", database: next, generation: store.budgetSessionGeneration
        )
        #expect(try await SchedulePostingSQL.scheduleAutoPostRefusals(in: next).map(\.scheduleID) == ["rent"])
        #expect(store.schedules.scheduleAutoPostRefusals.map(\.scheduleID) == ["rent"])
        let published = try #require(store.cacheCoherence.revision(of: [.schedules], budgetID: "group-1"))
        #expect(published > clearedRevision)
    }

    @Test func aRefreshDropsAndForgetsARefusalOnceTheScheduleIsDeletedElsewhere() async throws {
        let bundle = try await support.makeOpenedWritableStoreBundle(additionalFixtureSQL: Self.refusalSchedulesSQL)
        let store = bundle.store
        store.openedServerURLString = nil
        let database = try #require(store.database)
        await store.schedules.advanceSchedulesAfterSync(
            budgetID: "group-1", database: database, generation: store.budgetSessionGeneration
        )
        let url = try bundle.fileManager.databaseURL(fileID: "file-1")
        let queue = try DatabaseQueue(path: url.path)
        try await queue.write { db in try db.execute(sql: "UPDATE schedules SET tombstone = 1 WHERE id = 'rent'") }

        _ = try await store.schedules.refreshSchedules(budgetID: "group-1", asOf: TestLocalDay.today())

        #expect(store.schedules.scheduleAutoPostRefusals.isEmpty)
        #expect(try await SchedulePostingSQL.scheduleAutoPostRefusals(in: database).isEmpty)
    }

    @Test func resetClearsInMemoryRefusalsWithoutLeakingThemIntoAnotherBudget() async throws {
        let bundle = try await support.makeOpenedWritableStoreBundle(additionalFixtureSQL: Self.refusalSchedulesSQL)
        let store = bundle.store
        let other = try support.installCachedBudget(in: bundle, fileID: "file-2", groupID: "group-2")
        store.openedServerURLString = nil
        let database = try #require(store.database)
        await store.schedules.advanceSchedulesAfterSync(
            budgetID: "group-1", database: database, generation: store.budgetSessionGeneration
        )
        let refused = store.schedules.scheduleAutoPostRefusals
        #expect(!refused.isEmpty)

        store.reset()
        await #expect(throws: CancellationError.self) {
            try await SchedulePostingSQL.removeScheduleAutoPostRefusals(refused, in: database)
        }
        #expect(try await SchedulePostingSQL.scheduleAutoPostRefusals(in: database) == refused)

        #expect(store.schedules.scheduleAutoPostRefusals.isEmpty)
        // Another budget is another database file, which has no such table rows.
        try #require(try await store.openCachedBudget(other))
        let otherDatabase = try #require(store.database)
        #expect(try await SchedulePostingSQL.scheduleAutoPostRefusals(in: otherDatabase).isEmpty)
        #expect(store.schedules.scheduleAutoPostRefusals.isEmpty)
    }
}
