import Foundation
import Observation
import Testing
@testable import Actualist

extension LocalFirstActualStoreTests {
    @Test func scheduleRefreshPublishesOneBudgetKeyedSnapshot() async throws {
        let bundle = try await makeScheduleStoreBundle()

        let reader = bundle.store.schedules
        let published = TestLatch()
        withObservationTracking {
            #expect(reader.cachedSchedules(budgetID: "group-1") == nil)
        } onChange: { published.trip() }
        let loaded = try await reader.refreshSchedules(
            budgetID: "group-1",
            asOf: "2026-09-27"
        )

        #expect(loaded.detail(id: "rent")?.status == .due)
        #expect(bundle.store.schedules.cachedSchedules(budgetID: "group-1") == loaded)
        #expect(bundle.store.schedules.cachedSchedules(budgetID: "another-budget") == nil)

        #expect(published.isOpen)
        let closed = TestLatch()
        withObservationTracking {
            _ = reader.cachedSchedules(budgetID: "group-1")
        } onChange: { closed.trip() }
        bundle.store.reset()
        #expect(closed.isOpen)
        #expect(reader.cachedSchedules(budgetID: "group-1") == nil)
        #expect(reader.scheduleAutoPostRefusals.isEmpty)
    }

    @Test func newerScheduleRefreshRejectsOlderCompletionAndKeepsLatestAsOf() async throws {
        let bundle = try await makeScheduleStoreBundle()
        // A cancelled newer attempt still retires a read that had already started.
        let reader = bundle.store.schedules
        bundle.store.seams.scheduleReadHook = { _, day in
            if day == "2026-09-28" {
                withUnsafeCurrentTask { $0?.cancel() }
            } else {
                let newer = Task { try await reader.refreshSchedules(budgetID: "group-1", asOf: "2026-09-28") }
                await #expect(throws: CancellationError.self) { try await newer.value }
            }
        }
        await #expect(throws: CancellationError.self) {
            try await reader.refreshSchedules(budgetID: "group-1", asOf: "2026-09-27")
        }
        #expect(reader.cachedSchedules(budgetID: "group-1") == nil)

        let gate = ScheduleStoreReadGate()
        gate.hold(today: "2026-09-27")
        bundle.store.seams.scheduleReadHook = { _, today in
            await gate.pauseIfRequested(today: today)
        }
        defer {
            gate.release()
            bundle.store.seams.scheduleReadHook = nil
        }

        let stale = scheduleRefreshTask(
            store: bundle.store,
            budgetID: "group-1",
            today: "2026-09-27",
            gate: gate
        )
        do {
            try await gate.waitUntilSuspended()

            let fresh = try await bundle.store.schedules.refreshSchedules(
                budgetID: "group-1",
                asOf: "2026-09-28"
            )
            #expect(fresh.detail(id: "rent")?.status == .missed)

            gate.release()
            await #expect(throws: CancellationError.self) {
                _ = try await stale.value
            }
            #expect(bundle.store.schedules.cachedSchedules(budgetID: "group-1") == fresh)
        } catch {
            await cancelAndDrain(stale, gate: gate)
            throw error
        }
    }

    @Test func preCancelledRefreshReleasedAfterValidRefreshStartsCannotSupersedeIt() async throws {
        let bundle = try await makeScheduleStoreBundle()
        let obsoleteMayEnter = TestLatch()
        let obsoleteGate = ScheduleStoreReadGate()
        let validGate = ScheduleStoreReadGate()
        validGate.hold(today: "2026-09-28")
        bundle.store.seams.scheduleReadHook = { _, today in
            await validGate.pauseIfRequested(today: today)
        }
        defer {
            obsoleteMayEnter.trip()
            obsoleteGate.cancel()
            validGate.cancel()
            bundle.store.seams.scheduleReadHook = nil
        }

        let obsolete = scheduleRefreshTask(
            store: bundle.store,
            budgetID: "group-1",
            today: "2026-09-27",
            gate: obsoleteGate,
            mayEnter: obsoleteMayEnter
        )
        obsolete.cancel()
        let valid = scheduleRefreshTask(
            store: bundle.store,
            budgetID: "group-1",
            today: "2026-09-28",
            gate: validGate
        )

        do {
            try await validGate.waitUntilSuspended()
            obsoleteMayEnter.trip()
            await #expect(throws: CancellationError.self) {
                _ = try await obsolete.value
            }
            validGate.release()
            let loaded = try await valid.value

            #expect(loaded.detail(id: "rent")?.status == .missed)
            #expect(bundle.store.schedules.cachedSchedules(budgetID: "group-1") == loaded)
        } catch {
            obsoleteMayEnter.trip()
            await cancelAndDrain(obsolete, gate: obsoleteGate)
            await cancelAndDrain(valid, gate: validGate)
            throw error
        }
    }

    @Test func cancelledScheduleRefreshCannotPublishAfterItsReadCompletes() async throws {
        let bundle = try await makeScheduleStoreBundle()
        let gate = ScheduleStoreReadGate()
        gate.hold(today: "2026-09-27")
        bundle.store.seams.scheduleReadHook = { _, today in
            await gate.pauseIfRequested(today: today)
        }
        defer {
            gate.release()
            bundle.store.seams.scheduleReadHook = nil
        }

        let pending = scheduleRefreshTask(
            store: bundle.store,
            budgetID: "group-1",
            today: "2026-09-27",
            gate: gate
        )
        do {
            try await gate.waitUntilSuspended()
            pending.cancel()
            gate.release()

            await #expect(throws: CancellationError.self) {
                _ = try await pending.value
            }
            #expect(bundle.store.schedules.cachedSchedules(budgetID: "group-1") == nil)
        } catch {
            await cancelAndDrain(pending, gate: gate)
            throw error
        }
    }

    @Test func scheduleGateWaitFailsIfRefreshCompletesBeforeTheReadHook() async throws {
        let bundle = try await makeScheduleStoreBundle()
        let gate = ScheduleStoreReadGate()
        gate.hold(today: "2026-09-27")
        bundle.store.seams.scheduleReadHook = { _, today in
            await gate.pauseIfRequested(today: today)
        }
        defer {
            gate.cancel()
            bundle.store.seams.scheduleReadHook = nil
        }
        let failed = scheduleRefreshTask(
            store: bundle.store,
            budgetID: "missing-budget",
            today: "2026-09-27",
            gate: gate
        )

        await #expect(throws: ScheduleStoreReadGateError.self) {
            try await gate.waitUntilSuspended()
        }
        await #expect(throws: LocalFirstError.self) {
            _ = try await failed.value
        }
    }

    @Test func sameBudgetReopenRejectsRetiredScheduleReadAndKeepsCacheClear() async throws {
        let bundle = try await makeScheduleStoreBundle()
        let gate = ScheduleStoreReadGate()
        gate.hold(today: "2026-09-27")
        bundle.store.seams.scheduleReadHook = { _, today in
            await gate.pauseIfRequested(today: today)
        }
        defer {
            gate.release()
            bundle.store.seams.scheduleReadHook = nil
        }

        let retired = scheduleRefreshTask(
            store: bundle.store,
            budgetID: "group-1",
            today: "2026-09-27",
            gate: gate
        )
        do {
            try await gate.waitUntilSuspended()
            let reader = bundle.store.schedules
            let other = try installCachedBudget(in: bundle, fileID: "file-2", groupID: "group-2")
            try await reopenSameBudget(bundle)
            #expect(reader.cachedSchedules(budgetID: "group-1") == nil)
            try #require(try await bundle.store.openCachedBudget(other))
            _ = try await reader.refreshSchedules(budgetID: other.syncID, asOf: "2026-09-27")
            #expect(reader.cachedSchedules(budgetID: "group-1") == nil)
            try #require(try await bundle.store.openCachedBudget(bundle.budget))
            #expect(reader.cachedSchedules(budgetID: "group-1") == nil)
            let fresh = try await reader.refreshSchedules(budgetID: "group-1", asOf: "2026-09-28")
            gate.release()

            await #expect(throws: CancellationError.self) {
                _ = try await retired.value
            }
            #expect(bundle.store.schedules.cachedSchedules(budgetID: "group-1") == fresh)
        } catch {
            await cancelAndDrain(retired, gate: gate)
            throw error
        }
    }

    @Test func transactionMutationInvalidatesCachedSchedulesAndPendingTickets() async throws {
        let bundle = try await makeScheduleStoreBundle()
        _ = try await bundle.store.schedules.refreshSchedules(
            budgetID: "group-1",
            asOf: "2026-09-27"
        )
        let gate = ScheduleStoreReadGate()
        gate.hold(today: "2026-09-27")
        bundle.store.seams.scheduleReadHook = { _, today in
            await gate.pauseIfRequested(today: today)
        }
        defer {
            gate.release()
            bundle.store.seams.scheduleReadHook = nil
        }
        let stale = scheduleRefreshTask(
            store: bundle.store,
            budgetID: "group-1",
            today: "2026-09-27",
            gate: gate
        )
        do {
            try await gate.waitUntilSuspended()

            let draft = TransactionDraft(
                accountID: "checking",
                date: try makeDate(year: 2026, month: 9, day: 27),
                amountMinorUnits: -10_000,
                payeeID: "coffee",
                payeeName: "Coffee Shop",
                categoryID: "groceries",
                notes: nil,
                cleared: false,
                isTransfer: false
            )
            _ = try await bundle.store.transactions.createTransactionAndRefresh(
                draft,
                budgetID: "group-1"
            ) {}

            #expect(bundle.store.schedules.cachedSchedules(budgetID: "group-1") == nil)
            gate.release()
            await #expect(throws: CancellationError.self) {
                _ = try await stale.value
            }
            let database = try #require(bundle.store.database)
            let expected = try await ScheduleSQL.fetchSchedules(budgetID: "group-1", today: "2026-09-27", in: database)
            let fresh = try await bundle.store.schedules.refreshSchedules(budgetID: "group-1", asOf: "2026-09-27")
            #expect(fresh == expected)
        } catch {
            await cancelAndDrain(stale, gate: gate)
            throw error
        }
    }

    @Test func ruleMutationInvalidatesCachedSchedules() async throws {
        let bundle = try await makeScheduleStoreBundle()
        _ = try await bundle.store.schedules.refreshSchedules(
            budgetID: "group-1",
            asOf: "2026-09-27"
        )

        try await bundle.store.rules.createRuleAndRefresh(
            budgetID: "group-1",
            draft: .categoryRule(payeeID: "coffee")
        )

        #expect(bundle.store.schedules.cachedSchedules(budgetID: "group-1") == nil)
    }

    private func makeScheduleStoreBundle() async throws -> OpenedWritableStoreBundle {
        try await makeOpenedWritableStoreBundle(additionalFixtureSQL: Self.rentScheduleFixtureSQL(dayID: "2026-09-27"))
    }

    private func scheduleRefreshTask(
        store: LocalFirstActualStore,
        budgetID: String,
        today: String,
        gate: ScheduleStoreReadGate,
        mayEnter: TestLatch? = nil
    ) -> Task<LoadedSchedules, Error> {
        Task { @MainActor in
            defer { gate.refreshCompleted() }
            if let mayEnter {
                await mayEnter.wait()
            }
            return try await store.schedules.refreshSchedules(budgetID: budgetID, asOf: today)
        }
    }

    private func cancelAndDrain(
        _ task: Task<LoadedSchedules, Error>,
        gate: ScheduleStoreReadGate
    ) async {
        task.cancel()
        gate.cancel()
        _ = try? await task.value
    }
}

@MainActor
private final class ScheduleStoreReadGate {
    private var heldToday: String?
    private var releaseContinuation: CheckedContinuation<Void, Never>?
    private var suspensionWaiters: [UUID: CheckedContinuation<Void, Error>] = [:]
    private var didSuspend = false
    private var didComplete = false

    func hold(today: String) {
        heldToday = today
    }

    func pauseIfRequested(today: String) async {
        guard heldToday == today else { return }
        heldToday = nil
        didSuspend = true
        let waiters = suspensionWaiters.values
        suspensionWaiters = [:]
        waiters.forEach { $0.resume() }
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled else {
                    continuation.resume()
                    return
                }
                self.releaseContinuation = continuation
            }
        } onCancel: { [weak self] in
            Task { @MainActor in
                self?.release()
            }
        }
        releaseContinuation = nil
    }

    func release() {
        releaseContinuation?.resume()
        releaseContinuation = nil
    }

    func refreshCompleted() {
        didComplete = true
        guard !didSuspend else { return }
        let waiters = suspensionWaiters.values
        suspensionWaiters = [:]
        waiters.forEach { $0.resume(throwing: ScheduleStoreReadGateError.refreshCompletedBeforeHook) }
    }

    func cancel() {
        heldToday = nil
        didComplete = true
        release()
        let waiters = suspensionWaiters.values
        suspensionWaiters = [:]
        waiters.forEach { $0.resume(throwing: CancellationError()) }
    }

    func waitUntilSuspended() async throws {
        let waiterID = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else if didSuspend {
                    continuation.resume()
                } else if didComplete {
                    continuation.resume(throwing: ScheduleStoreReadGateError.refreshCompletedBeforeHook)
                } else {
                    suspensionWaiters[waiterID] = continuation
                }
            }
            try Task.checkCancellation()
        } onCancel: { [weak self] in
            Task { @MainActor in
                self?.cancelWait(waiterID)
            }
        }
    }

    private func cancelWait(_ waiterID: UUID) {
        suspensionWaiters.removeValue(forKey: waiterID)?.resume(throwing: CancellationError())
    }
}

private enum ScheduleStoreReadGateError: Error {
    case refreshCompletedBeforeHook
}
