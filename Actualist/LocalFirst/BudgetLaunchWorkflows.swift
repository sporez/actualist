import Foundation

@MainActor
final class BudgetLaunchState {
    let files: BudgetLaunchSnapshotFiles?
    fileprivate(set) var context: BudgetLaunchSnapshotContext?
    fileprivate(set) var writtenRevision: UInt64?

    init(files: BudgetLaunchSnapshotFiles?) {
        self.files = files
    }
}

/// Restores the first Budget frame and warms secondary caches after presentation.
@MainActor
final class BudgetLaunchWorkflows {
    // The store creates this lazily and keeps it for its whole life, so the
    // store outlives every holder of it.
    private unowned let store: LocalFirstActualStore

    init(store: LocalFirstActualStore) {
        self.store = store
    }

    /// Restores the first Budget frame from the sidecar when every persistent
    /// identity still matches. A cache failure is only a miss; the caller keeps
    /// the existing live projection fallback.
    func seedBudgetForLaunch(
        in opening: BudgetSession,
        preferredCalendarMonth: String
    ) async {
        guard let files = opening.launch.files else { return }
        let database = opening.database
        let budgetID = opening.budgetID
        let revision: UInt64?
        do {
            revision = try await LaunchSignpost.measure(LaunchStage.launchSnapshotRevisionRead) {
                try await files.loadRevision(in: database)
            }
        } catch {
            LaunchSignpost.event(LaunchStage.launchSnapshotMiss)
            await seedBudgetFromLiveProjection(
                in: opening,
                preferredCalendarMonth: preferredCalendarMonth,
                expectedRevision: nil
            )
            return
        }

        let stored: BudgetLaunchSnapshot?
        do {
            let pair = try await LaunchSignpost.measure(LaunchStage.launchSnapshotRead) {
                try await files.loadRevisionAndSnapshot(in: database)
            }
            guard pair.revision == revision else {
                LaunchSignpost.event(LaunchStage.launchSnapshotMiss)
                await seedBudgetFromLiveProjection(
                    in: opening,
                    preferredCalendarMonth: preferredCalendarMonth,
                    expectedRevision: pair.revision
                )
                return
            }
            stored = pair.snapshot
        } catch {
            stored = nil
        }

        let modeIdentity = try? await BudgetModeSQL.fetchBudgetModeIdentity(in: database)
        #if DEBUG
        await store.testSeams?.readPublicationHook?(.launchSeed)
        #endif
        guard store.session === opening, !Task.isCancelled else { return }
        // A write that advanced the persistent revision while the snapshot was
        // being read makes it stale: fall through to the live projection.
        let currentRevision = try? await files.loadRevision(in: database)
        guard store.session === opening, !Task.isCancelled else { return }
        if let revision, currentRevision == revision,
           let stored,
           let modeIdentity,
           let restored = stored.restoredMonth(
                revision: revision,
                localFileID: files.localFileID,
                budgetID: budgetID,
                groupID: opening.groupID,
                preferredCalendarMonth: preferredCalendarMonth,
                modeIdentity: modeIdentity
           ) {
            let context = BudgetLaunchSnapshotContext(
                localFileID: files.localFileID,
                budgetID: budgetID,
                groupID: opening.groupID,
                preferredCalendarMonth: preferredCalendarMonth,
                displayedMonth: restored.selectedMonth
            )
            opening.launch.context = context
            opening.launch.writtenRevision = revision
            store.budget.installLaunchMonth(restored, in: opening)
            LaunchSignpost.event(LaunchStage.launchSnapshotHit)
            return
        }

        LaunchSignpost.event(LaunchStage.launchSnapshotMiss)
        await seedBudgetFromLiveProjection(
            in: opening,
            preferredCalendarMonth: preferredCalendarMonth,
            expectedRevision: currentRevision ?? revision
        )
    }

    private func seedBudgetFromLiveProjection(
        in opening: BudgetSession,
        preferredCalendarMonth: String,
        expectedRevision: UInt64?
    ) async {
        guard store.session === opening, !Task.isCancelled, let files = opening.launch.files else { return }
        let budgetID = opening.budgetID
        let loaded = try? await LaunchSignpost.measure(LaunchStage.launchLiveProjectionFallback) {
            try await store.budget.readBudgetMonth(
                budgetID: budgetID, month: preferredCalendarMonth, allowingFallback: true
            )
        }
        guard let loaded, store.session === opening, !Task.isCancelled else { return }
        store.budget.installLaunchMonth(loaded, in: opening)
        opening.launch.context = BudgetLaunchSnapshotContext(
            localFileID: files.localFileID,
            budgetID: budgetID,
            groupID: opening.groupID,
            preferredCalendarMonth: preferredCalendarMonth,
            displayedMonth: loaded.selectedMonth
        )
        if let expectedRevision {
            await persistBudgetLaunchSnapshot(loaded, revision: expectedRevision, in: opening)
        }
    }

    /// Reuses a projection a normal read already produced. The compare-and-write
    /// means a mutation that advances the persistent generation while this read
    /// is running wins; the older projection is discarded instead of installed.
    func persistBudgetLaunchSnapshotIfCanonical(
        _ loaded: LoadedBudgetMonth,
        revision: UInt64,
        in opening: BudgetSession
    ) async {
        guard let context = opening.launch.context,
              store.session === opening,
              context.displayedMonth == loaded.selectedMonth,
              context.preferredCalendarMonth == YearMonth(date: Date()).rawValue else {
            return
        }
        await persistBudgetLaunchSnapshot(loaded, revision: revision, in: opening)
    }

    private func persistBudgetLaunchSnapshot(
        _ loaded: LoadedBudgetMonth, revision: UInt64, in opening: BudgetSession
    ) async {
        guard opening.launch.writtenRevision != revision else { return }
        guard let files = opening.launch.files,
              let context = opening.launch.context,
              let snapshot = BudgetLaunchSnapshot(
                revision: revision,
                localFileID: context.localFileID,
                budgetID: context.budgetID,
                groupID: context.groupID,
                preferredCalendarMonth: context.preferredCalendarMonth,
                loaded: loaded
              ) else {
            return
        }
        #if DEBUG
        await store.testSeams?.readPublicationHook?(.launchSnapshotWrite)
        #endif
        let didWrite = try? await LaunchSignpost.measure(LaunchStage.launchSnapshotWrite) {
            try await files.storeSnapshot(snapshot, ifRevisionIs: revision, in: opening.database)
        }
        if didWrite == true, store.session === opening {
            opening.launch.writtenRevision = revision
        }
    }

    /// Post-presentation launch enrichment: the account, payee, and diagnostic
    /// state that used to be read before the first Budget frame.
    ///
    /// The Budget is already on screen when this runs, so it may be cancelled or
    /// fail without changing what the user sees: failures leave the presented
    /// snapshot and the caches' previous values in place.
    func warmLaunchCaches(budgetID: String) async {
        guard let opening = store.session, opening.budgetID == budgetID, !Task.isCancelled else { return }
        let database = opening.database
        await LaunchSignpost.measure(LaunchStage.launchWarmup) {
            await LaunchSignpost.measure(LaunchStage.accountWarmup) {
                try? await store.accounts.reloadAccountCaches(in: opening, bestEffort: true)
            }
            guard store.session === opening, !Task.isCancelled else { return }
            try? await store.walletImport.publishLinks(in: opening)
            guard store.session === opening, !Task.isCancelled else { return }
            await LaunchSignpost.measure(LaunchStage.payeeWarmup) {
                try? await store.payees.publishPayeeManagementSnapshot(in: opening)
            }
            guard store.session === opening, !Task.isCancelled else { return }
            await LaunchSignpost.measure(LaunchStage.diagnosticWarmup) {
                await store.history.refreshActionLogDiagnosticSnapshot(database: database, bestEffort: true)
            }
            guard store.session === opening, !Task.isCancelled else { return }
            await LaunchSignpost.measure(LaunchStage.syncStatusRestore) {
                let sequence = opening.sync.beginPendingCountRead()
                let checkpoint = try? await database.localSyncCheckpoint()
                guard store.session === opening, !Task.isCancelled else { return }
                let pending = try? await database.pendingLocalSyncMessageCount()
                #if DEBUG
                await store.testSeams?.readPublicationHook?(.launchWarmupSyncStatus)
                #endif
                guard store.session === opening, !Task.isCancelled else { return }
                opening.sync.restore(checkpoint: checkpoint, pending: pending, sequence: sequence)
            }
        }
    }
}
