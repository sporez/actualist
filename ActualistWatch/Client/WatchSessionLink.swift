import Foundation
import WatchConnectivity

/// `WatchPhoneLinking` over WatchConnectivity.
///
/// The session calls its delegate on its own queue. One stream carries every callback to the
/// main actor, so messages keep their order and a background launch can wait for the last one.
@MainActor
final class WatchSessionLink: NSObject, WatchPhoneLinking {
    var onMessage: (@MainActor (WatchMessage) -> Void)?
    var onAvailabilityChange: (@MainActor () -> Void)?

    private enum Event {
        case message(WatchMessage)
        case availability
        case marker(CheckedContinuation<Void, Never>)
    }

    private enum LinkError: Error { case unreadableAnswer }

    private let session = WCSession.default
    private let events: AsyncStream<Event>
    private let event: AsyncStream<Event>.Continuation

    override init() {
        (events, event) = AsyncStream.makeStream()
        super.init()
    }

    func activate() {
        Task {
            for await event in events {
                switch event {
                case .message(let message): onMessage?(message)
                case .availability: onAvailabilityChange?()
                case .marker(let reached): reached.resume()
                }
            }
        }
        session.delegate = self
        session.activate()
    }

    var isActivated: Bool { session.activationState == .activated }
    var isReachable: Bool { isActivated && session.isReachable }

    var queuedRequestIDs: Set<UUID> { Set(session.outstandingUserInfoTransfers.compactMap(Self.requestID)) }

    func cancelQueued(_ requestID: UUID) {
        for transfer in session.outstandingUserInfoTransfers where Self.requestID(of: transfer) == requestID {
            transfer.cancel()
        }
    }

    private static func requestID(of transfer: WCSessionUserInfoTransfer) -> UUID? {
        guard case .transaction(let request)? = WatchMessage(dictionary: transfer.userInfo) else { return nil }
        return request.id
    }

    func send(_ message: WatchMessage) async throws -> WatchMessage {
        let dictionary = try message.dictionary()
        return try await withCheckedThrowingContinuation { continuation in
            // WatchConnectivity calls exactly one of the two handlers, on its own queue.
            session.sendMessage(dictionary, replyHandler: { @Sendable reply in
                if let answer = WatchMessage(dictionary: reply) {
                    continuation.resume(returning: answer)
                } else {
                    continuation.resume(throwing: LinkError.unreadableAnswer)
                }
            }, errorHandler: { @Sendable error in
                continuation.resume(throwing: error)
            })
        }
    }

    func queue(_ message: WatchMessage) throws {
        session.transferUserInfo(try message.dictionary())
    }

    /// Returns once a background launch has taken in, and saved, everything WatchConnectivity
    /// holds. The session reports pending content only after it is active.
    func finishPendingDeliveries() async {
        for await state in session.publisher(for: \.activationState).values where state == .activated { break }
        for await isPending in session.publisher(for: \.hasContentPending).values where !isPending { break }
        await withCheckedContinuation { reached in _ = event.yield(.marker(reached)) }
    }

    private nonisolated func deliver(_ dictionary: [String: Any]) {
        if let message = WatchMessage(dictionary: dictionary) { event.yield(.message(message)) }
    }
}

extension WatchSessionLink: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?
    ) {
        // The latest context also covers a first launch after the phone sent it.
        deliver(session.receivedApplicationContext)
        event.yield(.availability)
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) { event.yield(.availability) }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) { deliver(context) }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) { deliver(userInfo) }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) { deliver(message) }
}
