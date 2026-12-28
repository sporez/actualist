import Foundation
import SwiftProtobuf
import Testing
@testable import Actualist

@MainActor
@Suite("Local-first schedule posting")
struct LocalFirstActualStoreSchedulePostingTests {
    private let support = LocalFirstActualStoreTests()

    @Test func successfulSyncThenPostCreatesScheduledTransactionAndOutboxAtomically() async throws {
        let transport = RecordingSyncTransport()
        let bundle = try await makeBundle(transport: transport)
        try bundle.keychain.saveActualSyncToken("synthetic-token")
        let store = bundle.store
        let database = try #require(store.database)
        let review = try await store.schedules.schedulePostingReview(budgetID: "group-1", scheduleID: "rent")
        let outboxObservation = SchedulePostingOutboxObservation()
        store.seams.scheduleMutationAfterCommitHook = {
            await outboxObservation.capturePendingCount(database: database)
        }
        defer { store.seams.scheduleMutationAfterCommitHook = nil }

        let receipt = try await store.schedules.postSchedule(review: review, date: .scheduled)

        #expect(receipt.scheduleID == "rent")
        #expect(receipt.postedDayID == Self.today())
        #expect(!receipt.refreshPending)
        let posted = try #require(try await TransactionReadSQL.fetchTransaction(id: receipt.transactionID, in: database))
        #expect(posted.schedule == "rent")
        #expect(posted.amount == -10_000)
        #expect(posted.cleared == false)
        #expect((outboxObservation.pendingCount ?? 0) > 0)
        #expect(try await ScheduleSQL.fetchSchedules(budgetID: "group-1", today: Self.today(), in: database)
            .detail(id: "rent")?.status == .paid)
    }

    @Test func failedRemoteSyncLeavesOccurrenceAndOutboxUntouched() async throws {
        let transport = RecordingSyncTransport(shouldFail: true)
        let bundle = try await makeBundle(transport: transport)
        try bundle.keychain.saveActualSyncToken("synthetic-token")
        let store = bundle.store
        let database = try #require(store.database)
        let review = try await store.schedules.schedulePostingReview(budgetID: "group-1", scheduleID: "rent")
        let pendingBefore = try await database.pendingLocalSyncMessageCount()

        await #expect(throws: LocalFirstTestSyncError.self) {
            try await store.schedules.postSchedule(review: review, date: .scheduled)
        }

        #expect(try await database.pendingLocalSyncMessageCount() == pendingBefore)
        #expect(try await ScheduleSQL.fetchSchedules(budgetID: "group-1", today: Self.today(), in: database)
            .detail(id: "rent")?.status == .due)
    }

    @Test func occurrencePaidByPeerDuringSyncIsRejectedFromFreshStatus() async throws {
        let fixtureSupport = LocalFirstActualStoreTests()
        let messages = [
            fixtureSupport.remoteMessage(index: 1, row: "peer-posted", column: "acct", value: .string("checking")),
            fixtureSupport.remoteMessage(index: 2, row: "peer-posted", column: "date", value: .int(Int64(Self.packedToday))),
            fixtureSupport.remoteMessage(index: 3, row: "peer-posted", column: "amount", value: .int(-10_000)),
            fixtureSupport.remoteMessage(index: 4, row: "peer-posted", column: "schedule", value: .string("rent")),
            fixtureSupport.remoteMessage(index: 5, row: "peer-posted", column: "tombstone", value: .bool(false))
        ]
        let transport = SchedulePostingResponseTransport(messages: try messages.map {
            try LocalFirstSyncMessageBuilder.envelope(for: $0)
        })
        let bundle = try await makeBundle(transport: transport, fixtureSupport: fixtureSupport)
        try bundle.keychain.saveActualSyncToken("synthetic-token")
        let store = bundle.store
        let database = try #require(store.database)
        let review = try await store.schedules.schedulePostingReview(budgetID: "group-1", scheduleID: "rent")

        await #expect(throws: SchedulePostingError.occurrenceNoLongerPostable) {
            try await store.schedules.postSchedule(review: review, date: .scheduled)
        }

        #expect(try await TransactionReadSQL.fetchTransaction(id: "peer-posted", in: database)?.schedule == "rent")
        #expect(try await TransactionReadSQL.fetchTransaction(id: "peer-posted", in: database)?.amount == -10_000)
        #expect(try await database.pendingLocalSyncMessageCount() == 0)
    }

    @Test func cancellationAfterCommitStillReturnsDurablePostReceipt() async throws {
        let transport = RecordingSyncTransport()
        let bundle = try await makeBundle(transport: transport)
        try bundle.keychain.saveActualSyncToken("synthetic-token")
        let store = bundle.store
        let database = try #require(store.database)
        let review = try await store.schedules.schedulePostingReview(budgetID: "group-1", scheduleID: "rent")
        let gate = SchedulePostingCommitGate()
        let outboxObservation = SchedulePostingOutboxObservation()
        store.seams.scheduleMutationAfterCommitHook = {
            await outboxObservation.capturePendingCount(database: database)
            await gate.pause()
        }
        defer {
            store.seams.scheduleMutationAfterCommitHook = nil
            gate.release()
        }

        let posting = Task {
            try await store.schedules.postSchedule(review: review, date: .scheduled)
        }
        do {
            try await gate.waitForEntry()
        } catch {
            posting.cancel()
            gate.release()
            _ = await posting.result
            throw error
        }
        #expect(gate.didEnter)
        posting.cancel()
        gate.release()

        let receipt = try await posting.value
        #expect(try await TransactionReadSQL.fetchTransaction(id: receipt.transactionID, in: database)?.schedule == "rent")
        #expect((outboxObservation.pendingCount ?? 0) > 0)
    }

    @Test func sameClientGateRejectsConcurrentPostAndReleasesAfterCanceledSync() async throws {
        let transport = GatedSchedulePostingSyncTransport()
        let bundle = try await makeBundle(transport: transport)
        try bundle.keychain.saveActualSyncToken("synthetic-token")
        let store = bundle.store
        let database = try #require(store.database)
        let review = try await store.schedules.schedulePostingReview(budgetID: "group-1", scheduleID: "rent")

        let first = Task { try await store.schedules.postSchedule(review: review, date: .scheduled) }
        do {
            try await transport.waitForFirstCall()
        } catch {
            first.cancel()
            await transport.releaseFirstCall()
            _ = await first.result
            throw error
        }
        await #expect(throws: SchedulePostingError.alreadyInFlight) {
            try await store.schedules.postSchedule(review: review, date: .scheduled)
        }
        first.cancel()
        await transport.releaseFirstCall()
        await #expect(throws: CancellationError.self) { try await first.value }
        #expect(try await database.pendingLocalSyncMessageCount() == 0)

        let freshReview = try await store.schedules.schedulePostingReview(budgetID: "group-1", scheduleID: "rent")
        let retried = try await store.schedules.postSchedule(review: freshReview, date: .scheduled)
        #expect(try await TransactionReadSQL.fetchTransaction(id: retried.transactionID, in: database)?.schedule == "rent")
    }

    @Test func sameBudgetSessionChangePreventsOldLeaseReleasingNewPost() async throws {
        let bundle = try await makeBundle(transport: RecordingSyncTransport())
        let store = bundle.store
        let gate = try #require(store.session?.schedules.postingGate)
        let oldGeneration = store.budgetSessionGeneration
        let old = try gate.acquire(
            budgetID: "group-1", scheduleID: "rent", sessionGeneration: oldGeneration
        )
        store.closeOpenBudget()
        // Retirement synchronously frees the old lease. A late release cannot free its replacement.
        let replacement = try gate.acquire(budgetID: "group-1", scheduleID: "rent", sessionGeneration: oldGeneration)
        try #require(try await store.openCachedBudget(bundle.budget))
        let current = try #require(store.session?.schedules.postingGate)
        #expect(current !== gate)
        let reopened = try current.acquire(
            budgetID: "group-1", scheduleID: "rent", sessionGeneration: store.budgetSessionGeneration
        )

        gate.release(old)
        #expect(throws: SchedulePostingError.alreadyInFlight) {
            try gate.acquire(budgetID: "group-1", scheduleID: "rent", sessionGeneration: oldGeneration)
        }
        gate.release(replacement)
        #expect(throws: SchedulePostingError.alreadyInFlight) {
            try current.acquire(
                budgetID: "group-1", scheduleID: "rent", sessionGeneration: store.budgetSessionGeneration
            )
        }
        current.release(reopened)
    }

    @Test func supersededRefreshReturnsDurableReceiptMarkedRefreshPending() async throws {
        let transport = RecordingSyncTransport()
        let bundle = try await makeBundle(transport: transport)
        try bundle.keychain.saveActualSyncToken("synthetic-token")
        let store = bundle.store
        let database = try #require(store.database)
        let review = try await store.schedules.schedulePostingReview(budgetID: "group-1", scheduleID: "rent")
        store.seams.scheduleReadHook = { _, _ in store.closeOpenBudget() }
        defer { store.seams.scheduleReadHook = nil }

        let receipt = try await store.schedules.postSchedule(review: review, date: .scheduled)

        #expect(receipt.refreshPending)
        #expect(try await TransactionReadSQL.fetchTransaction(id: receipt.transactionID, in: database)?.schedule == "rent")
        #expect(try await database.pendingLocalSyncMessageCount() > 0)
    }

    @Test func newerScheduleReadSupersedingTheFinisherRefreshIsNotRefreshPending() async throws {
        let transport = RecordingSyncTransport()
        let bundle = try await makeBundle(transport: transport)
        try bundle.keychain.saveActualSyncToken("synthetic-token")
        let store = bundle.store
        let review = try await store.schedules.schedulePostingReview(budgetID: "group-1", scheduleID: "rent")
        // A newer schedules read (here its invalidation) supersedes the finisher's
        // own refresh. The data is fine, so the receipt must not claim a pending refresh.
        store.seams.scheduleReadHook = { budgetID, _ in store.schedules.invalidateScheduleCache(budgetID: budgetID) }
        defer { store.seams.scheduleReadHook = nil }

        let receipt = try await store.schedules.postSchedule(review: review, date: .scheduled)

        #expect(!receipt.refreshPending)
    }

    @Test func failedPostCommitRefreshClearsOldFeedAndPreservesReceipt() async throws {
        let failure = SchedulePostingRefreshFailure()
        let bundle = try await support.makeOpenedWritableStoreBundle(
            syncTransportFactory: { _ in RecordingSyncTransport() },
            additionalFixtureSQL: LocalFirstActualStoreTests.rentScheduleFixtureSQL(dayID: Self.today()),
            transactionFeedPageReadHook: { _, _, _, _ in
                if failure.enabled { throw SchedulePostingGateTestError.refreshFailed }
            }
        )
        bundle.store.openedServerURLString = "https://sync.example"
        try bundle.keychain.saveActualSyncToken("synthetic-token")
        let store = bundle.store
        let database = try #require(store.database)
        try await store.transactions.refreshTransactions(budgetID: "group-1", scope: .account("checking"), query: TransactionFeedQuery())
        #expect(store.transactions.cachedTransactions(budgetID: "group-1", scope: .account("checking"), query: TransactionFeedQuery()) != nil)
        let review = try await store.schedules.schedulePostingReview(budgetID: "group-1", scheduleID: "rent")
        let outboxObservation = SchedulePostingOutboxObservation()
        store.seams.scheduleMutationAfterCommitHook = {
            await outboxObservation.capturePendingCount(database: database)
            failure.enabled = true
        }
        defer { store.seams.scheduleMutationAfterCommitHook = nil }

        let receipt = try await store.schedules.postSchedule(review: review, date: .scheduled)

        #expect(receipt.refreshPending)
        #expect(try await TransactionReadSQL.fetchTransaction(id: receipt.transactionID, in: database)?.schedule == "rent")
        #expect(store.transactions.cachedTransactions(budgetID: "group-1", scope: .account("checking"), query: TransactionFeedQuery()) == nil)
        #expect((outboxObservation.pendingCount ?? 0) > 0)
    }

    private func makeBundle(
        transport: any ActualSyncTransport,
        fixtureSupport: LocalFirstActualStoreTests? = nil
    ) async throws -> LocalFirstActualStoreTests.OpenedWritableStoreBundle {
        let bundle = try await (fixtureSupport ?? support).makeOpenedWritableStoreBundle(
            syncTransportFactory: { _ in transport },
            additionalFixtureSQL: LocalFirstActualStoreTests.rentScheduleFixtureSQL(dayID: Self.today())
        )
        bundle.store.openedServerURLString = "https://sync.example"
        return bundle
    }

    private static func today() -> String { TestLocalDay.today() }

    private static var packedToday: Int { Int(today().replacingOccurrences(of: "-", with: ""))! }
}

private actor SchedulePostingResponseTransport: ActualSyncTransport {
    let messages: [ActualSync_MessageEnvelope]

    init(messages: [ActualSync_MessageEnvelope]) {
        self.messages = messages
    }

    func sync(data: Data, token: String) async throws -> Data {
        var response = ActualSync_SyncResponse()
        response.messages = messages
        return try response.serializedData()
    }
}

@MainActor
private final class SchedulePostingOutboxObservation {
    private(set) var pendingCount: Int?

    func capturePendingCount(database: BudgetDatabase) async {
        pendingCount = try? await database.pendingLocalSyncMessageCount()
    }
}

@MainActor
private final class SchedulePostingCommitGate {
    private let entry = TestLatch()
    private let releaseLatch = TestLatch()
    private var entered = false

    var didEnter: Bool { entered }

    func pause() async {
        entered = true
        entry.trip()
        await releaseLatch.wait()
    }

    func waitForEntry(timeout: Duration = TestWait.defaultTimeout) async throws {
        if entered { return }
        let entry = self.entry
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { await entry.wait() }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw SchedulePostingGateTestError.timedOut
            }
            do {
                try await group.next()
                group.cancelAll()
            } catch {
                group.cancelAll()
                entry.trip()
                releaseLatch.trip()
                throw error
            }
        }
    }

    func release() {
        releaseLatch.trip()
    }
}

private enum SchedulePostingGateTestError: Error {
    case timedOut
    case refreshFailed
}

@MainActor
private final class SchedulePostingRefreshFailure {
    var enabled = false
}

private actor GatedSchedulePostingSyncTransport: ActualSyncTransport {
    private let firstCallEntered = TestLatch()
    private let releaseFirst = TestLatch()
    private var callCount = 0

    func sync(data: Data, token: String) async throws -> Data {
        callCount += 1
        if callCount == 1 {
            firstCallEntered.trip()
            await releaseFirst.wait()
        }
        return try ActualSync_SyncResponse().serializedData()
    }

    func waitForFirstCall(timeout: Duration = TestWait.defaultTimeout) async throws {
        let entered = firstCallEntered
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { await entered.wait() }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw SchedulePostingGateTestError.timedOut
            }
            do {
                try await group.next()
                group.cancelAll()
            } catch {
                group.cancelAll()
                firstCallEntered.trip()
                releaseFirst.trip()
                throw error
            }
        }
    }
    func releaseFirstCall() { releaseFirst.trip() }
}
