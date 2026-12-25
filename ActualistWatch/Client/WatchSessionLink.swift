import Foundation
import WatchConnectivity

/// `WatchPhoneLinking` over WatchConnectivity.
@MainActor
final class WatchSessionLink: NSObject, WatchPhoneLinking {
    var onMessage: (@MainActor (WatchMessage) -> Void)?
    var onAvailabilityChange: (@MainActor () -> Void)?

    private let session = WCSession.default

    private enum LinkError: Error { case unreadableAnswer }

    func activate() {
        session.delegate = self
        session.activate()
    }

    var isReachable: Bool { session.activationState == .activated && session.isReachable }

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

    /// Returns once a background launch has taken in everything WatchConnectivity holds.
    func finishPendingDeliveries() async {
        for await isPending in session.publisher(for: \.hasContentPending).values where !isPending { return }
    }

    private nonisolated func deliver(_ dictionary: [String: Any]) {
        guard let message = WatchMessage(dictionary: dictionary) else { return }
        Task { @MainActor in self.onMessage?(message) }
    }

    private nonisolated func availabilityChanged() {
        Task { @MainActor in self.onAvailabilityChange?() }
    }
}

extension WatchSessionLink: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?
    ) {
        // The latest context also covers a first launch after the phone sent it.
        deliver(session.receivedApplicationContext)
        availabilityChanged()
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) { availabilityChanged() }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext context: [String: Any]) { deliver(context) }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) { deliver(userInfo) }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) { deliver(message) }
}
