import Foundation

/// The in-flight task of one coordinator and the `OperationGeneration` that
/// marks it stale. `begin()` cancels the previous task and starts a new
/// request, `isCurrent(_:)` is the check after each await (a cancelled task
/// also counts as stale), `finish(_:)` drops the task once its own request
/// completes, and `cancel()` invalidates the request and hands back the
/// cancelled task so a caller can await it. The owner keeps its own state
/// enum, its messages and any gate on when cancelling is allowed.
struct OperationSlot {
    private var generation = OperationGeneration()
    /// The task the owner started for the current request.
    var task: Task<Void, Never>?

    mutating func begin() -> Int {
        task?.cancel()
        return generation.begin()
    }

    mutating func finish(_ request: Int) {
        guard generation.isCurrent(request, requiringNotCancelled: false) else { return }
        task = nil
    }

    func isCurrent(_ request: Int) -> Bool {
        generation.isCurrent(request, requiringNotCancelled: true)
    }

    @discardableResult
    mutating func cancel() -> Task<Void, Never>? {
        let cancelled = task
        cancelled?.cancel()
        task = nil
        generation.begin()
        return cancelled
    }
}
