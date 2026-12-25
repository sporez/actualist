import Foundation
import Observation

/// The watch's way to the phone. The production link is `WatchSessionLink`.
@MainActor
protocol WatchPhoneLinking: AnyObject {
    var isReachable: Bool { get }
    /// Requests WatchConnectivity already holds for a later delivery.
    var queuedRequestIDs: Set<UUID> { get }
    var onMessage: (@MainActor (WatchMessage) -> Void)? { get set }
    /// The session activated, or the phone came into or went out of reach.
    var onAvailabilityChange: (@MainActor () -> Void)? { get set }
    func activate()
    /// Waits for the phone's answer. Throws when the phone does not give one.
    func send(_ message: WatchMessage) async throws -> WatchMessage
    /// Delivers later, also after both apps have quit.
    func queue(_ message: WatchMessage) throws
    func cancelQueued(_ requestID: UUID)
}

/// The watch app's state: the budget the phone sent last, and the transactions logged here
/// that the phone has not confirmed.
@MainActor
@Observable
final class WatchClient {
    enum LogResult: Equatable {
        case saved(categoryName: String?)
        /// Kept on the watch until the phone can be reached.
        case waiting
        case refused(String)
    }

    private(set) var state: WatchBudgetState?
    private(set) var outbox = WatchOutbox()
    private(set) var isPhoneReachable = false

    @ObservationIgnored private let files: WatchFileStore
    @ObservationIgnored private let link: any WatchPhoneLinking
    @ObservationIgnored private let stateDidChange: @MainActor () -> Void
    /// How long the log screen waits. Just after the phone leaves, the session still calls it
    /// reachable, and WatchConnectivity gives up on the message only much later.
    @ObservationIgnored private let answerLimit: Duration
    @ObservationIgnored private var delivering: Set<UUID> = []
    /// False until the saved outbox was read. Nothing writes the file before that.
    @ObservationIgnored private var hasLoadedOutbox = false

    init(
        files: WatchFileStore, link: any WatchPhoneLinking, answerLimit: Duration = .seconds(6),
        stateDidChange: @escaping @MainActor () -> Void
    ) {
        self.files = files
        self.link = link
        self.answerLimit = answerLimit
        self.stateDidChange = stateDidChange
        state = files.loadState()
        try? loadOutboxIfNeeded()
    }

    func activate() {
        link.onMessage = { [weak self] in self?.receive($0) }
        link.onAvailabilityChange = { [weak self] in self?.availabilityDidChange() }
        link.activate()
    }

    /// Asks the phone for current numbers. Without a phone in reach the saved ones stay.
    func refresh() async {
        if state == nil { state = files.loadState() }
        deliverWaiting()
        guard link.isReachable else { return }
        if let answer = try? await link.send(.refresh) { receive(answer) }
    }

    /// Saves the entry on the watch before sending it, so a crash or a lost answer cannot
    /// lose it. Throws only when it could not be saved here, and then nothing was sent.
    func log(_ request: WatchTransactionRequest, amountText: String, title: String) async throws -> LogResult {
        try loadOutboxIfNeeded()
        var updated = outbox
        updated.add(request, amountText: amountText, title: title)
        try files.save(updated)
        outbox = updated
        guard let result = await deliver(request) else { return .waiting }
        return switch result.outcome {
        case .saved(let categoryName): .saved(categoryName: categoryName)
        case .refused(let reason): .refused(reason)
        case .postponed: .waiting
        }
    }

    func retry(_ id: UUID) {
        update { $0.retry(id) }
        deliverWaiting()
    }

    /// Also withdraws a copy that has not left the watch. One the phone already has stays there.
    func discard(_ id: UUID) {
        link.cancelQueued(id)
        update { $0.discard(id) }
    }

    #if DEBUG
    func show(_ state: WatchBudgetState) {
        self.state = state
    }
    #endif

    private func availabilityDidChange() {
        isPhoneReachable = link.isReachable
        deliverWaiting()
    }

    private func receive(_ message: WatchMessage) {
        switch message {
        case .state(let incoming):
            // Channels are not ordered with each other: a queued state can arrive after a newer one.
            if let state, incoming.sentAt < state.sentAt { return }
            let changed = state?.hasSameContent(as: incoming) != true
            state = incoming
            try? files.save(incoming)
            if changed { stateDidChange() }
            // The phone is awake with a budget: a postponed entry may go through now.
            if incoming.budget != nil { deliverWaiting() }
        case .result(let result):
            let wasListed = outbox.entries.contains { $0.id == result.requestID }
            update { $0.apply(result) }
            // The numbers here predate the entry, and the phone's own update can take a while.
            if wasListed, case .saved = result.outcome { Task { await refresh() } }
        case .refresh, .transaction:
            break
        }
    }

    private func loadOutboxIfNeeded() throws {
        guard !hasLoadedOutbox else { return }
        outbox = try files.loadOutbox()
        hasLoadedOutbox = true
    }

    private func deliverWaiting() {
        guard (try? loadOutboxIfNeeded()) != nil else { return }
        for request in outbox.waiting {
            Task { await deliver(request) }
        }
    }

    /// Nil when the phone gave no answer in time; the request is then queued for it.
    @discardableResult
    private func deliver(_ request: WatchTransactionRequest) async -> WatchTransactionResult? {
        guard delivering.insert(request.id).inserted else { return nil }
        defer { delivering.remove(request.id) }
        if link.isReachable, let result = await liveAnswer(to: request) { return result }
        // The live message may have arrived, or still arrive, without its answer. A second copy is safe: the
        // phone writes a request ID once.
        if outbox.waiting.contains(where: { $0.id == request.id }), !link.queuedRequestIDs.contains(request.id) {
            try? link.queue(.transaction(request))
        }
        return nil
    }

    /// The first of an answer, a failure and `answerLimit`. An answer after the limit still
    /// reaches the outbox.
    private func liveAnswer(to request: WatchTransactionRequest) async -> WatchTransactionResult? {
        let (outcomes, outcome) = AsyncStream.makeStream(of: WatchTransactionResult?.self)
        Task {
            guard case .result(let result)? = try? await link.send(.transaction(request)) else {
                outcome.yield(nil)
                return
            }
            receive(.result(result))
            outcome.yield(result)
        }
        let limit = Task {
            try await Task.sleep(for: answerLimit)
            outcome.yield(nil)
        }
        defer { limit.cancel() }
        for await first in outcomes { return first }
        return nil
    }

    private func update(_ change: (inout WatchOutbox) -> Void) {
        guard (try? loadOutboxIfNeeded()) != nil else { return }
        var updated = outbox
        change(&updated)
        guard updated != outbox else { return }
        outbox = updated
        try? files.save(updated)
    }
}
