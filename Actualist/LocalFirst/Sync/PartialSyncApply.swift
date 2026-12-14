import Foundation

/// Hands each apply of a sync round to `keep` as soon as its messages are in
/// SQLite. `SyncClient` records every apply before its next cancellation
/// check, so a round that fails or is cancelled after applying still keeps
/// the change for the next cache refresh and credits the new transactions
/// to a background run.
actor PartialSyncApplyRecorder {
    private let keep: @MainActor @Sendable (BudgetDatabase.RemoteSyncApplyResult) -> Void

    init(keep: @escaping @MainActor @Sendable (BudgetDatabase.RemoteSyncApplyResult) -> Void) {
        self.keep = keep
    }

    func record(_ applied: BudgetDatabase.RemoteSyncApplyResult) async {
        await keep(applied)
    }
}

/// A background refresh whose pull applied remote transactions and then
/// failed. Carries the pulled transactions so the run can still report them,
/// and the original error so the run still ends as failed.
struct BackgroundRefreshPartialFailure: Error {
    let underlying: any Error
    let results: [BackgroundAccountRefreshResult]
}
