import Foundation
import Observation

/// The watch's way to the phone. The production link is `WatchSessionLink`.
@MainActor
protocol WatchPhoneLinking: AnyObject {
    /// Nothing can be sent or queued before the session is active.
    var isActivated: Bool { get }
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
    /// Whether the app is on screen. Only then does the phone coming into reach ask it for
    /// numbers: a background wake already brings what the phone wanted to say.
    @ObservationIgnored var isActive = false

    @ObservationIgnored private let files: WatchFileStore
    @ObservationIgnored private let link: any WatchPhoneLinking
    @ObservationIgnored private let stateDidChange: @MainActor () -> Void
    /// How long the log screen waits. Just after the phone leaves, the session still calls it
    /// reachable, and WatchConnectivity gives up on the message only much later.
    @ObservationIgnored private let answerLimit: Duration
    @ObservationIgnored private var delivering: Set<UUID> = []
    /// False until the saved outbox was read. Nothing writes the file before that.
    @ObservationIgnored private var hasLoadedOutbox = false
    /// False while the saved file is missing the state shown here.
    @ObservationIgnored private var isStateSaved = true
    @ObservationIgnored private var isRefreshing = false
    @ObservationIgnored private var needsRefresh = false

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
    /// Each answer is a full read on the phone, so requests made during one share the next.
    func refresh() async {
        if state == nil { state = files.loadState() }
        deliverWaiting()
        guard link.isReachable else { return }
        needsRefresh = true
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        while needsRefresh {
            needsRefresh = false
            if let answer = try? await link.send(.refresh) { receive(answer) }
        }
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
    /// The entry stays listed when the watch cannot save its removal, because a relaunch would
    /// bring it back and send it.
    func discard(_ id: UUID) {
        guard update({ $0.discard(id) }) else { return }
        link.cancelQueued(id)
    }

    #if DEBUG
    func show(_ state: WatchBudgetState) {
        self.state = state
    }
    #endif

    private func availabilityDidChange() {
        let wasReachable = isPhoneReachable
        isPhoneReachable = link.isReachable
        if isActive, isPhoneReachable, !wasReachable {
            Task { await refresh() }
        } else {
            deliverWaiting()
        }
    }

    private func receive(_ message: WatchMessage) {
        switch message {
        case .state(let incoming):
            // Channels are not ordered with each other: a queued state can arrive after a newer one.
            if let state, state.order.isLater(than: incoming.order) { return }
            let changed = state?.hasSameContent(as: incoming) != true || !isStateSaved
            state = incoming
            do {
                try files.save(incoming)
                isStateSaved = true
            } catch {
                // The old file may hold real names and amounts that this state replaced.
                files.removeState()
                isStateSaved = false
            }
            if changed { stateDidChange() }
            // The phone is awake with a budget: a postponed entry may go through now.
            if incoming.budget != nil { deliverWaiting() }
        case .result(let result):
            let wasListed = outbox.entries.contains { $0.id == result.requestID }
            let isUpdated = update { $0.apply(result) }
            // Another copy must not save an entry the person was told is not saved.
            if case .postponed = result.outcome {} else { link.cancelQueued(result.requestID) }
            // The numbers here predate the entry, and the phone's own update can take a while.
            // An entry the watch could not take off its list must not ask again: the answer
            // would send it once more, without end.
            if wasListed, isUpdated, case .saved = result.outcome { Task { await refresh() } }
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
        // The person can delete the entry between scheduling a delivery and this point.
        guard link.isActivated, isWaiting(request.id), delivering.insert(request.id).inserted else { return nil }
        defer { delivering.remove(request.id) }
        if link.isReachable, let result = await liveAnswer(to: request) { return result }
        // The live message may have arrived, or still arrive, without its answer. A second copy is safe: the
        // phone writes a request ID once.
        if isWaiting(request.id), !link.queuedRequestIDs.contains(request.id) {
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

    private func isWaiting(_ id: UUID) -> Bool {
        outbox.waiting.contains { $0.id == id }
    }

    /// Saves before publishing. When the watch cannot save, both keep the old entries: a
    /// waiting one is sent again and answered again, which writes nothing on the phone.
    @discardableResult
    private func update(_ change: (inout WatchOutbox) -> Void) -> Bool {
        guard (try? loadOutboxIfNeeded()) != nil else { return false }
        var updated = outbox
        change(&updated)
        guard updated != outbox else { return true }
        guard (try? files.save(updated)) != nil else { return false }
        outbox = updated
        return true
    }
}
