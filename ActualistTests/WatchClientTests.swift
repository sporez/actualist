import Foundation
import Testing
@testable import Actualist

/// A logged entry must reach the phone exactly once in the budget and never disappear from
/// the watch on its own, whatever the connection does.
@MainActor
struct WatchClientTests {
    private final class FakeLink: WatchPhoneLinking {
        struct Unreachable: Error {}

        var isReachable = true
        var queued: [WatchTransactionRequest] = []
        var sent: [WatchTransactionRequest] = []
        var answer: @MainActor (WatchMessage) async throws -> WatchMessage = { _ in throw Unreachable() }
        var onMessage: (@MainActor (WatchMessage) -> Void)?
        var onAvailabilityChange: (@MainActor () -> Void)?

        var queuedRequestIDs: Set<UUID> { Set(queued.map(\.id)) }
        func activate() { onAvailabilityChange?() }
        func cancelQueued(_ requestID: UUID) { queued.removeAll { $0.id == requestID } }

        func queue(_ message: WatchMessage) throws {
            if case .transaction(let request) = message { queued.append(request) }
        }

        func send(_ message: WatchMessage) async throws -> WatchMessage {
            if case .transaction(let request) = message { sent.append(request) }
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
            id: UUID(), budgetID: "sample", direction: .expense, amountMinorUnits: 1_250, accountID: nil,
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
        let now = Date(timeIntervalSince1970: 1_800_000_000)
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
