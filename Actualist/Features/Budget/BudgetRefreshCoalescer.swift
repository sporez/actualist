import Foundation

/// Joins overlapping refresh requests for the same budget onto one in-flight
/// load, so a burst of view-level refresh triggers flips `isLoading` once.
/// A request that arrives after that load's read began may follow a newer
/// commit the read missed, so it schedules exactly one trailing re-run.
///
/// A request that names the store's change revision is skipped when the
/// shown month already covers it (`BudgetChangeCursor`): a write's refresh
/// and the change signal for the same write read the month once.
@MainActor
final class BudgetRefreshCoalescer {
    private struct InFlight {
        let id: Int
        let budgetID: String?
        let task: Task<Void, Never>
        /// The published revision when the current run began.
        var startLatest: UInt64
        var needsTrailingRun = false
    }

    private var inFlight: InFlight?
    private var nextID = 0
    private(set) var cursor = BudgetChangeCursor()

    /// A month read when `revision` was the newest published change is shown.
    func noteShown(changeRevision revision: UInt64) {
        cursor.readStarting(latest: revision)
    }

    /// Runs `work`, or waits for the load already running for `budgetID` and the
    /// single trailing run its late requests share.
    /// A different budget starts its own load; the older one is superseded by
    /// the model's own load generation. `revision` is the change the request
    /// follows, nil when unknown; `latest` is the newest published revision.
    func run(
        budgetID: String?,
        revision: UInt64? = nil,
        latest: @escaping @MainActor () -> UInt64 = { 0 },
        _ work: @escaping @MainActor () async -> Void
    ) async {
        if let inFlight, inFlight.budgetID == budgetID {
            if revision.map({ $0 > inFlight.startLatest }) ?? true {
                self.inFlight?.needsTrailingRun = true
            }
            await inFlight.task.value
            return
        }
        if revision != nil, !cursor.isStale(revision) { return }
        nextID += 1
        let id = nextID
        let task = Task { @MainActor [weak self] in
            await work()
            while self?.inFlight?.id == id, self?.inFlight?.needsTrailingRun == true {
                self?.inFlight?.needsTrailingRun = false
                self?.inFlight?.startLatest = latest()
                await work()
            }
            if self?.inFlight?.id == id { self?.inFlight = nil }
        }
        inFlight = InFlight(id: id, budgetID: budgetID, task: task, startLatest: latest())
        await task.value
    }
}
