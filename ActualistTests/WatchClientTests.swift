import Foundation
import Testing
@testable import Actualist

/// A logged entry must reach the phone exactly once in the budget and never disappear from
/// the watch on its own, whatever the connection does.
@MainActor
struct WatchClientTests {
    private final class FakeLink: WatchPhoneLinking {
        struct Unreachable: Error {}

        var isActivated = true
        var isReachable = true
        var queued: [WatchTransactionRequest] = []
        let didQueue = TestLatch()
        var sent: [WatchTransactionRequest] = []
        var refreshes = 0
        var answer: @MainActor (WatchMessage) async throws -> WatchMessage = { _ in throw Unreachable() }
        var onMessage: (@MainActor (WatchMessage) -> Void)?
        var onAvailabilityChange: (@MainActor () -> Void)?

        var queuedRequestIDs: Set<UUID> { Set(queued.map(\.id)) }
        func activate() { onAvailabilityChange?() }
        func cancelQueued(_ requestID: UUID) { queued.removeAll { $0.id == requestID } }

        func queue(_ message: WatchMessage) throws {
            guard case .transaction(let request) = message else { return }
            queued.append(request)
            didQueue.trip()
        }

        func send(_ message: WatchMessage) async throws -> WatchMessage {
            if case .transaction(let request) = message { sent.append(request) } else { refreshes += 1 }
            return try await answer(message)
        }
    }

    private let files = WatchFileStore(directoryURL: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
    private let link = FakeLink()

    private func client(
        answerLimit: Duration = TestWait.defaultTimeout, onChange: @escaping @MainActor () -> Void = {}
    ) -> WatchClient {
        let client = WatchClient(files: files, link: link, answerLimit: answerLimit, stateDidChange: onChange)
        client.activate()
        return client
    }

    private func request() -> WatchTransactionRequest {
        WatchTransactionRequest(
            id: UUID(), budgetID: "sample", budgetFileID: nil, direction: .expense, amountMinorUnits: 1_250, accountID: nil,
            payeeID: nil, payeeName: "Cafe", categoryID: nil, createdAt: Date(), timeZoneIdentifier: "GMT"
        )
    }

    private func result(_ request: WatchTransactionRequest, _ outcome: WatchTransactionResult.Outcome) -> WatchMessage {
        .result(.init(requestID: request.id, outcome: outcome))
    }

    @Test func anEntryIsOnDiskBeforeItIsSentAndLeavesWhenSaved() async throws {
        let entry = request()
        var savedBeforeSending: [UUID] = []
        link.answer = { [files] message in
            guard case .transaction = message else { throw FakeLink.Unreachable() }
            savedBeforeSending = try files.loadOutbox().entries.map(\.id)
            return .result(.init(requestID: entry.id, outcome: .saved(categoryName: "Dining")))
        }
        let client = client()
        #expect(try await client.log(entry, amountText: "-$12.50", title: "Cafe") == .saved(categoryName: "Dining"))
        #expect(savedBeforeSending == [entry.id])
        #expect(client.outbox.entries.isEmpty)
        #expect(try files.loadOutbox().entries.isEmpty)
        #expect(link.queued.isEmpty)
    }

    @Test(arguments: [true, false])
    func withoutAnAnswerTheEntryIsQueuedOnceAndKept(isReachable: Bool) async throws {
        link.isReachable = isReachable
        let entry = request()
        let client = client()
        #expect(try await client.log(entry, amountText: "-$12.50", title: "Cafe") == .waiting)
        #expect(link.sent.count == (isReachable ? 1 : 0))
        #expect(link.queued.map(\.id) == [entry.id])
        await client.refresh()
        #expect(link.queued.count == 1)

        // Both copies arrive in the end. The second answer finds nothing to do.
        link.onMessage?(result(entry, .saved(categoryName: nil)))
        link.onMessage?(result(entry, .saved(categoryName: nil)))
        #expect(client.outbox.entries.isEmpty)
    }

    @Test func aDeletedEntryIsNeverSentAgain() async throws {
        link.isReachable = false
        let entry = request()
        let client = client()
        _ = try await client.log(entry, amountText: "-$12.50", title: "Cafe")
        // The phone comes back and a delivery is scheduled, then the person deletes the entry.
        link.isReachable = true
        link.onAvailabilityChange?()
        client.discard(entry.id)
        #expect(link.queued.isEmpty)
        // This one is scheduled later, so its answer means the deleted one had its turn.
        let next = request()
        link.answer = { _ in .result(.init(requestID: next.id, outcome: .saved(categoryName: nil))) }
        _ = try await client.log(next, amountText: "-$2.00", title: "Next")
        #expect(link.sent == [next])

        // When the watch cannot save the removal, the entry stays listed: a relaunch would
        // bring it back.
        link.isReachable = false
        let kept = request()
        _ = try await client.log(kept, amountText: "-$1.00", title: "Kept")
        let folder = try #require(files.directoryURL).path
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
        client.discard(kept.id)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
        #expect(client.outbox.waiting == [kept])
        #expect(link.queued.map(\.id) == [kept.id])
    }

    /// Queued for one budget, refused live while another is open: the queued copy must not
    /// save it after all, and a slower "try later" answer must not send it again.
    @Test func aRefusalWithdrawsTheQueuedCopyAndStands() async throws {
        link.isReachable = false
        let entry = request()
        let client = client()
        _ = try await client.log(entry, amountText: "-$12.50", title: "Cafe")
        #expect(link.queued.count == 1)
        link.onMessage?(result(entry, .refused("Another budget is open")))
        #expect(link.queued.isEmpty)
        link.onMessage?(result(entry, .postponed("Locked")))
        #expect(client.outbox.waiting.isEmpty)
        // The phone may still have saved an earlier copy. That answer is the truth.
        link.onMessage?(result(entry, .saved(categoryName: nil)))
        #expect(client.outbox.entries.isEmpty)
    }

    @Test func nothingIsSentBeforeTheSessionIsActive() async throws {
        link.isActivated = false
        link.isReachable = false
        let entry = request()
        let client = client()
        #expect(try await client.log(entry, amountText: "-$12.50", title: "Cafe") == .waiting)
        #expect(link.queued.isEmpty)
        link.isActivated = true
        link.onAvailabilityChange?()
        #expect(await link.didQueue.wait(timeout: TestWait.defaultTimeout))
        #expect(link.queued.map(\.id) == [entry.id])
    }

    /// Complications read the file. When a masked or cleared state cannot be saved, the old
    /// real numbers must not stay there.
    @Test func aStateThatCannotBeSavedRemovesTheOldOne() throws {
        var changes = 0
        let client = client { changes += 1 }
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        link.onMessage?(.state(.sample(now: now)))
        let folder = try #require(files.directoryURL)
        // A folder in the staged file's place makes the write fail and leaves removal possible.
        let blocker = folder.appending(path: "WatchState.json.staged/x")
        try FileManager.default.createDirectory(at: blocker, withIntermediateDirectories: true)
        let cleared = WatchBudgetState(sentAt: now.addingTimeInterval(1), theme: .whyNab, budget: nil)
        link.onMessage?(.state(cleared))
        #expect(files.loadState() == nil)
        #expect(changes == 2)
        try FileManager.default.removeItem(at: folder.appending(path: "WatchState.json.staged"))
        // The same content again, now saved, still reaches the complications.
        link.onMessage?(.state(WatchBudgetState(sentAt: now.addingTimeInterval(2), theme: .whyNab, budget: nil)))
        #expect(files.loadState()?.budget == nil)
        #expect(changes == 3)
        #expect(client.state?.budget == nil)
    }

    /// With the watch's storage full the saved entry stays listed. Asking for numbers would send
    /// it again, whose answer would ask again, for as long as the phone is in reach.
    @Test func anEntryThatCannotLeaveTheListIsNotSentInALoop() async throws {
        let entry = request()
        let folder = try #require(files.directoryURL).path
        link.answer = { message in
            if case .refresh = message { return .state(.sample()) }
            try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder)
            return .result(.init(requestID: entry.id, outcome: .saved(categoryName: nil)))
        }
        let client = client()
        #expect(try await client.log(entry, amountText: "-$12.50", title: "Cafe") == .saved(categoryName: nil))
        await client.refresh()
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder)
        #expect(link.refreshes == 1)
        #expect(client.outbox.waiting == [entry])
    }

    /// A phone whose clock was ahead must not keep the watch on those numbers, least of all
    /// when the next state is an erase.
    @Test func aStateFromTheFutureDoesNotBlockLaterOnes() {
        let client = client()
        link.onMessage?(.state(.sample(now: Date().addingTimeInterval(86_400))))
        #expect(client.state?.budget != nil)
        link.onMessage?(.state(WatchBudgetState(sentAt: Date(), theme: .whyNab, budget: nil)))
        #expect(client.state?.budget == nil)
        #expect(files.loadState()?.budget == nil)
    }

    /// The session can call a phone reachable that has just gone.
    @Test func aLateAnswerStillCountsAfterTheScreenStoppedWaiting() async throws {
        let entry = request()
        let phoneReturns = TestLatch()
        link.answer = { message in
            guard case .transaction = message else { throw FakeLink.Unreachable() }
            await phoneReturns.wait()
            return .result(.init(requestID: entry.id, outcome: .saved(categoryName: nil)))
        }
        let client = client(answerLimit: .milliseconds(1))
        #expect(try await client.log(entry, amountText: "-$12.50", title: "Cafe") == .waiting)
        #expect(link.queued.map(\.id) == [entry.id])
        #expect(client.outbox.waiting == [entry])
        phoneReturns.trip()
        #expect(await ObservedTestState { client.outbox.entries.isEmpty }.holds())
    }

    @Test func aRelaunchDeliversWhatWasWaiting() async throws {
        link.isReachable = false
        let entry = request()
        _ = try await client().log(entry, amountText: "-$12.50", title: "Cafe")
        link.queued = []
        link.isReachable = true
        link.answer = { _ in .result(.init(requestID: entry.id, outcome: .saved(categoryName: nil))) }
        let relaunched = client()
        #expect(relaunched.outbox.waiting == [entry])
        #expect(await ObservedTestState { relaunched.outbox.entries.isEmpty }.holds())
        #expect(link.sent.map(\.id) == [entry.id])
    }

    @Test func aPostponedEntryGoesOutAgainWithTheNextState() async throws {
        let entry = request()
        link.answer = { _ in .result(.init(requestID: entry.id, outcome: .postponed("Locked"))) }
        let client = client()
        #expect(try await client.log(entry, amountText: "-$12.50", title: "Cafe") == .waiting)
        #expect(link.queued.isEmpty)
        link.answer = { _ in .result(.init(requestID: entry.id, outcome: .saved(categoryName: nil))) }
        link.onMessage?(.state(.sample()))
        #expect(await ObservedTestState { client.outbox.entries.isEmpty }.holds())
        #expect(link.sent.map(\.id) == [entry.id, entry.id])
    }

    @Test func aRefusedEntryWaitsForThePerson() async throws {
        let entry = request()
        link.answer = { _ in .result(.init(requestID: entry.id, outcome: .refused("Closed"))) }
        let client = client()
        #expect(try await client.log(entry, amountText: "-$12.50", title: "Cafe") == .refused("Closed"))
        await client.refresh()
        #expect(link.sent.count == 1)

        link.isReachable = false
        client.retry(entry.id)
        #expect(client.outbox.waiting == [entry])
        client.discard(entry.id)
        #expect(link.queued.isEmpty)
        #expect(try files.loadOutbox().entries.isEmpty)
    }

    /// Before the watch's first unlock the saved outbox cannot be read. Writing a new one
    /// then would erase entries nobody has seen.
    @Test func anUnreadableOutboxIsNeverReplaced() async throws {
        link.isReachable = false
        let earlier = request()
        _ = try await client().log(earlier, amountText: "-$12.50", title: "Cafe")
        let url = try #require(files.directoryURL).appending(path: "WatchOutbox.json")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: url.path)
        let locked = client()
        await #expect(throws: (any Error).self) {
            try await locked.log(request(), amountText: "-$1.00", title: "Lost")
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        let later = request()
        _ = try await locked.log(later, amountText: "-$1.00", title: "Later")
        #expect(try files.loadOutbox().waiting == [earlier, later])
    }

    @Test func anOlderStateNeverReplacesANewerOne() {
        var changes = 0
        let client = client { changes += 1 }
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let newer = WatchBudgetState.sample(now: now)
        link.onMessage?(.state(newer))
        link.onMessage?(.state(WatchBudgetState(sentAt: now.addingTimeInterval(-60), theme: .whyNab, budget: nil)))
        #expect(client.state == newer)
        // The same numbers sent later move only the time, so complications keep their budget.
        let resent = WatchBudgetState(sentAt: now.addingTimeInterval(60), theme: newer.theme, budget: newer.budget)
        link.onMessage?(.state(resent))
        #expect(client.state == resent)
        #expect(changes == 1)
        // An erased budget is forgotten on disk too.
        link.onMessage?(.state(WatchBudgetState(sentAt: now.addingTimeInterval(120), theme: .whyNab, budget: nil)))
        #expect(files.loadState()?.budget == nil)
        #expect(changes == 2)
    }
}
