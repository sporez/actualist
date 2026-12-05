import Foundation
import Synchronization

/// Continuation-backed one-shot latch for test coordination. Waiters suspend
/// on a continuation instead of spinning `Task.yield()` loops. Yield-spinning
/// keeps a task runnable and should not be reintroduced. Replacing those loops
/// did not remove the original full-suite time-limit fingerprint; later
/// samples showed synchronous system-Keychain waits, and two fixture defaults
/// plus internal serialization of `LocalFirstActualStoreTests` were the
/// accepted scheduling candidate. Do not treat this latch as proof of an
/// unbounded runner or of a universal test-count limit.
///
/// Tripping is broadcast: every current and future waiter proceeds after the
/// latch opens. A latch never re-closes; create one per coordination point.
/// Mutex-based (not actor-based) so fakes can trip it from synchronous
/// contexts such as `withCheckedContinuation` bodies.
final class TestLatch: Sendable {
    private struct State {
        var open = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }

    private let state = Mutex(State())

    /// Suspends until `trip()` is called; returns immediately once tripped.
    func wait() async {
        await withCheckedContinuation { continuation in
            let resumeImmediately = state.withLock { state -> Bool in
                guard !state.open else { return true }
                state.waiters.append(continuation)
                return false
            }
            if resumeImmediately {
                continuation.resume()
            }
        }
    }

    var isOpen: Bool {
        state.withLock { $0.open }
    }

    /// Opens the latch and resumes all waiters. Idempotent.
    func trip() {
        let waiters = state.withLock { state -> [CheckedContinuation<Void, Never>] in
            guard !state.open else { return [] }
            state.open = true
            defer { state.waiters.removeAll() }
            return state.waiters
        }
        waiters.forEach { $0.resume() }
    }
}

/// The one wall-clock limit for waiting on a test event. A wait that needs more
/// time is a defect in the wait or the code, not a reason to raise this.
enum TestWait {
    static let defaultTimeout: Duration = .seconds(10)
}

extension TestLatch {
    /// Waits for the latch, but never longer than `timeout`. On timeout the
    /// latch is tripped (so this wait returns) after `onTimeout` has released
    /// any gated work, and the result is `false`. The caller still decides
    /// whether the event actually happened; a timeout is a failed wait, not a
    /// pass. One shared watchdog instead of per-fake copies of the same race.
    @MainActor
    func wait(timeout: Duration = TestWait.defaultTimeout, onTimeout: @escaping @MainActor () -> Void = {}) async -> Bool {
        let timedOut = TimeoutFlag()
        let watchdog = Task { @MainActor [self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            // On a starved main actor the sleep can finish while the tripped
            // wait is still queued; cancel() then no longer stops this task.
            // A latch that opened in time is not a timeout: firing onTimeout
            // here would release the caller's other gates early.
            guard !Task.isCancelled, !isOpen else { return }
            timedOut.set()
            onTimeout()
            trip()
        }
        await wait()
        watchdog.cancel()
        return !timedOut.value
    }
}

extension TestLatch {
    /// `wait(timeout:)` as a throwing wait: returns when the event happened and
    /// throws `timeoutError` when it did not. Cancellation releases the wait and
    /// throws `CancellationError`. The deadline check runs on the main actor,
    /// behind the work the awaited event needs, so a main actor that is busy with
    /// other tests cannot make it fire before that work has had its turn (a
    /// timer that throws from a nonisolated task did exactly that).
    @MainActor
    func waitOrThrow(
        timeout: Duration = TestWait.defaultTimeout,
        timeoutError: some Error
    ) async throws {
        let happened = await withTaskCancellationHandler {
            await wait(timeout: timeout)
        } onCancel: {
            trip()
        }
        try Task.checkCancellation()
        guard happened else { throw timeoutError }
    }
}

@MainActor
private final class TimeoutFlag {
    private(set) var value = false
    func set() { value = true }
}
