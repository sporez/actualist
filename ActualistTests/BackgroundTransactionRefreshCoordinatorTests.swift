import Foundation
import Testing
@testable import Actualist

@MainActor
struct BackgroundTransactionRefreshCoordinatorTests {
    /// The request the scheduler already holds when the first trigger comes.
    enum Pending: Sendable {
        case nothing
        case undated
        case dated(TimeInterval)
        case unrelatedOnly
    }

    /// Times are seconds from the start; each trigger comes `step` later than
    /// the one before it.
    struct Scheduling: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let pending: Pending
        var backgroundTransitions = 1
        var isRun = false
        let submitted: [TimeInterval]
        /// Nil for a kept request without an earliest begin date.
        let remaining: TimeInterval?
    }

    nonisolated private static let start = Date(timeIntervalSince1970: 1_800_000_000)
    nonisolated private static let step: TimeInterval = 3 * 60
    nonisolated private static let interval: TimeInterval = 60 * 60

    @Test(arguments: [
        Scheduling(testDescription: "nothing pending", pending: .nothing,
                   submitted: [step + interval], remaining: step + interval),
        Scheduling(testDescription: "quick app switches keep the pending request", pending: .dated(interval),
                   backgroundTransitions: 2, submitted: [], remaining: interval),
        Scheduling(testDescription: "a pending request without a date is kept", pending: .undated,
                   submitted: [], remaining: nil),
        Scheduling(testDescription: "an overdue pending request is kept", pending: .dated(0),
                   submitted: [], remaining: 0),
        Scheduling(testDescription: "a pending request due in exactly the interval is kept",
                   pending: .dated(step + interval), submitted: [], remaining: step + interval),
        Scheduling(testDescription: "a later pending request is replaced", pending: .dated(2 * interval),
                   submitted: [step + interval], remaining: step + interval),
        Scheduling(testDescription: "another task's request does not count", pending: .unrelatedOnly,
                   submitted: [step + interval], remaining: step + interval),
        Scheduling(testDescription: "a run replaces its own pending request", pending: .dated(interval),
                   isRun: true, submitted: [step + interval], remaining: step + interval)
    ])
    func schedulingKeepsADueRequest(_ scheduling: Scheduling) async throws {
        let state = try makeEligibleAppState()
        let scheduler = FakeBackgroundTaskScheduler()
        let ours = BackgroundTransactionRefreshCoordinator.taskIdentifier
        switch scheduling.pending {
        case .nothing:
            break
        case .undated:
            scheduler.pending = [.init(identifier: ours, earliestBeginDate: nil)]
        case .dated(let offset):
            scheduler.pending = [.init(identifier: ours, earliestBeginDate: Self.start.addingTimeInterval(offset))]
        case .unrelatedOnly:
            scheduler.pending = [.init(identifier: "com.example.unrelated", earliestBeginDate: Self.start)]
        }
        let backgroundExecution = FakeBackgroundExecution()
        scheduler.backgroundExecution = backgroundExecution
        var time = Self.start
        let coordinator = BackgroundTransactionRefreshCoordinator(
            scheduler: scheduler,
            backgroundExecution: backgroundExecution,
            now: { time }
        )

        if scheduling.isRun {
            // The launch handler runs against the state of the last trigger.
            let trigger = coordinator.scheduleIfNeeded(for: state)
            await trigger?.value
            time += Self.step
            _ = await coordinator.runBackgroundRefresh()
        } else {
            for _ in 0..<scheduling.backgroundTransitions {
                time += Self.step
                await coordinator.scheduleOnEnteringBackground(for: state).value
            }
        }

        #expect(scheduler.submitted == scheduling.submitted.map(Self.start.addingTimeInterval))
        let remaining = scheduler.pending.filter { $0.identifier == ours }.map(\.earliestBeginDate)
        #expect(remaining == [scheduling.remaining.map(Self.start.addingTimeInterval)])
        // Only a background transition holds execution, for as long as its query.
        #expect(scheduler.assertionsHeldAtQuery
            == Array(repeating: scheduling.isRun ? 0 : 1, count: scheduling.backgroundTransitions))
        #expect(backgroundExecution.active == 0)
    }

    @Test func aCancelDuringThePendingQueryWins() async throws {
        let state = try makeEligibleAppState()
        let scheduler = FakeBackgroundTaskScheduler()
        let entered = TestLatch()
        let release = TestLatch()
        defer { release.trip() }
        scheduler.queryGate = (entered, release)
        let coordinator = BackgroundTransactionRefreshCoordinator(scheduler: scheduler, now: { Self.start })

        let scheduling = coordinator.scheduleIfNeeded(for: state)
        try await entered.waitOrThrow(timeoutError: CancellationError())
        state.settings.backgroundTransactionRefreshEnabled = false
        coordinator.cancelOrReschedule(for: state)
        // Eligible again, so only the cancel can stop the suspended call.
        state.settings.backgroundTransactionRefreshEnabled = true
        release.trip()
        await scheduling?.value

        #expect(scheduler.submitted.isEmpty)
    }

    private func makeEligibleAppState() throws -> AppState {
        let defaults = try #require(UserDefaults(
            suiteName: "BackgroundTransactionRefreshCoordinatorTests.\(UUID().uuidString)"
        ))
        let settingsStore = AppSettingsStore(defaults: defaults)
        settingsStore.save(AppSettings(selectedBudgetID: "group-1"))
        let keychain = KeychainStore(
            service: "com.sporez.actualist.tests",
            account: UUID().uuidString,
            backend: FakeKeychainBackend()
        )
        try keychain.saveActualSyncToken("token")
        let state = AppState(
            settingsStore: settingsStore,
            keychain: keychain,
            applicationBadgeUpdater: { _ in }
        )
        state.settings.backgroundTransactionRefreshEnabled = true
        return state
    }
}

@MainActor
private final class FakeBackgroundTaskScheduler: BackgroundTaskScheduling {
    var pending: [PendingBackgroundTaskRequest] = []
    var queryGate: (entered: TestLatch, release: TestLatch)?
    var backgroundExecution: FakeBackgroundExecution?
    private(set) var submitted: [Date] = []
    private(set) var assertionsHeldAtQuery: [Int] = []

    func submit(identifier: String, earliestBeginDate: Date) throws {
        submitted.append(earliestBeginDate)
        cancel(identifier: identifier)
        pending.append(.init(identifier: identifier, earliestBeginDate: earliestBeginDate))
    }

    func cancel(identifier: String) {
        pending.removeAll { $0.identifier == identifier }
    }

    func pendingRequests() async -> [PendingBackgroundTaskRequest] {
        let snapshot = pending
        assertionsHeldAtQuery.append(backgroundExecution?.active ?? 0)
        if let queryGate {
            queryGate.entered.trip()
            await queryGate.release.wait()
        }
        return snapshot
    }
}
