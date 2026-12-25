import Foundation
import WatchConnectivity

typealias WatchReply = @MainActor (WatchMessage?) -> Void

@MainActor
protocol PhoneWatchLink: AnyObject {
    var isPaired: Bool { get }
    var isWatchAppInstalled: Bool { get }
    var isComplicationEnabled: Bool { get }
    var remainingComplicationUserInfoTransfers: Int { get }
    var onAvailabilityChange: (@MainActor () -> Void)? { get set }
    var onMessage: (@MainActor (WatchMessage, WatchReply?) async -> Void)? { get set }
    func activate()
    func updateApplicationContext(_ message: WatchMessage) throws
    func transferCurrentComplicationUserInfo(_ message: WatchMessage) throws
    func transferUserInfo(_ message: WatchMessage) throws
}

@MainActor
final class PhoneWatchSession: NSObject, PhoneWatchLink {
    private let session: WCSession
    var onAvailabilityChange: (@MainActor () -> Void)?
    var onMessage: (@MainActor (WatchMessage, WatchReply?) async -> Void)?

    init?(supported: Bool = WCSession.isSupported()) {
        guard supported else { return nil }
        session = .default
        super.init()
    }

    var isPaired: Bool { session.activationState == .activated && session.isPaired }
    var isWatchAppInstalled: Bool { isPaired && session.isWatchAppInstalled }
    var isComplicationEnabled: Bool { isWatchAppInstalled && session.isComplicationEnabled }
    var remainingComplicationUserInfoTransfers: Int { session.remainingComplicationUserInfoTransfers }

    func activate() {
        session.delegate = self
        session.activate()
    }

    func updateApplicationContext(_ message: WatchMessage) throws {
        try session.updateApplicationContext(message.dictionary())
    }

    func transferCurrentComplicationUserInfo(_ message: WatchMessage) throws {
        session.transferCurrentComplicationUserInfo(try message.dictionary())
    }

    func transferUserInfo(_ message: WatchMessage) throws {
        session.transferUserInfo(try message.dictionary())
    }

    // Invariant: the framework's escaping reply block is moved once to the main
    // actor. Neither the incoming dictionary nor the outgoing one crosses actors.
    private struct ReplyBlock: @unchecked Sendable {
        let send: ([String: Any]) -> Void

        @MainActor func answer(_ message: WatchMessage?) {
            send((try? message?.dictionary()) ?? [:])
        }
    }

    private nonisolated func deliver(_ dictionary: [String: Any], reply: ReplyBlock? = nil) {
        let message = WatchMessage(dictionary: dictionary)
        Task { @MainActor in
            guard let message, let onMessage else {
                reply?.answer(nil)
                return
            }
            await onMessage(message, reply?.answer)
        }
    }

    private nonisolated func availabilityChanged() {
        Task { @MainActor in onAvailabilityChange?() }
    }
}

extension PhoneWatchSession: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?
    ) {
        availabilityChanged()
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) { availabilityChanged() }
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) { availabilityChanged() }

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        Task { @MainActor in
            onAvailabilityChange?()
            activate()
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any]) {
        deliver(userInfo)
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        deliver(message)
    }

    nonisolated func session(
        _ session: WCSession, didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void
    ) {
        deliver(message, reply: ReplyBlock(send: replyHandler))
    }
}
