import Foundation

/// Lets one cache refresh run at a time, in request order. `acquire` ignores
/// cancellation, so the holder is always the one that releases.
@MainActor
final class CacheRefreshGate {
    private var isHeld = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func acquire() async {
        guard isHeld else {
            isHeld = true
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        guard isHeld else { return }
        if waiters.isEmpty {
            isHeld = false
        } else {
            waiters.removeFirst().resume()
        }
    }
}
