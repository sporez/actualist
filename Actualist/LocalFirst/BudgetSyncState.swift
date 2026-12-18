import Observation

/// The lane and status live for exactly one opening. Only the status is
/// observed. Lane tickets order sync outcomes, independently of count reads.
@MainActor
@Observable
final class BudgetSyncState {
    let lane = ServerSyncLane()
    var status: LocalFirstSyncStatus
    @ObservationIgnored private var syncStatusSequence = 0
    @ObservationIgnored private var appliedPendingCountSequence = 0
    @ObservationIgnored private var lastCheckpointSave: Task<Void, Never>?

    init(budgetID: String, groupID: String?, encryptionKeyID: String?, syncBlock: BudgetSyncBlock?) {
        status = LocalFirstSyncStatus(
            fileID: budgetID, groupID: groupID, encryptionKeyID: encryptionKeyID, syncBlock: syncBlock
        )
    }

    func beginPendingCountRead() -> Int {
        syncStatusSequence &+= 1
        return syncStatusSequence
    }

    func acceptedPendingCount(_ count: Int?, sequence: Int) -> Int? {
        guard let count, sequence > appliedPendingCountSequence else { return nil }
        appliedPendingCountSequence = sequence
        return count
    }

    /// Runs `save` after this opening's earlier saves. Queue in the same
    /// main-actor step that merges the status, so both keep the same order.
    func queueCheckpointSave(_ save: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
        let previous = lastCheckpointSave
        let task = Task {
            await previous?.value
            await save()
        }
        lastCheckpointSave = task
        return task
    }

    func restore(checkpoint: BudgetDatabase.LocalSyncCheckpoint?, pending: Int?, sequence: Int) {
        // The persisted checkpoint seeds a cold opening only. A live success
        // can land while either warmup read is suspended.
        var restored = status
        if let checkpoint, restored.lastSyncedAt == nil {
            restored.lastSyncedAt = checkpoint.lastSyncedAt
            restored.lastAppliedMessageCount = checkpoint.lastAppliedMessageCount
            restored.lastUploadedMessageCount = checkpoint.lastUploadedMessageCount
        }
        if let count = acceptedPendingCount(pending, sequence: sequence) {
            restored.pendingLocalMessageCount = count
        }
        status = restored
    }
}
