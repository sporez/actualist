import Observation

/// Await an observable test condition without keeping a task runnable while it changes.
@MainActor
final class ObservedTestState {
    private let condition: @MainActor () -> Bool
    private let reached = TestLatch()

    init(_ condition: @escaping @MainActor () -> Bool) {
        self.condition = condition
    }

    func wait() async {
        arm()
        await reached.wait()
    }

    /// Whether the condition held within `timeout`; a missing change fails the
    /// caller's expectation instead of hanging the run.
    func holds(within timeout: Duration = TestWait.defaultTimeout) async -> Bool {
        arm()
        return await reached.wait(timeout: timeout)
    }

    private func arm() {
        let satisfied = withObservationTracking {
            condition()
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in self?.arm() }
        }
        if satisfied { reached.trip() }
    }
}
