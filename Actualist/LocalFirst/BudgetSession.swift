/// One opening of a local copy. Refreshing it keeps this object, while
/// reopening even the same file gives pending work a different owner.
@MainActor
final class BudgetSession {
    let database: BudgetDatabase
    let generation: Int
    let budgetID: String
    let cloudFileID: String?
    let groupID: String?
    let nodeID: String?
    /// UTC wall time of the newest stored change at open, for diagnostics.
    let localClockWallTime: String?
    let encryptionContext: ActualBudgetEncryptionContext?
    let isDemo: Bool
    let sync: BudgetSyncState
    let cacheRefresh = CacheRefreshState()
    let rules = RuleCacheState()
    let savedFilters = SavedFilterCacheState()
    let history = HistoryDiagnosticState()

    init(
        database: BudgetDatabase,
        generation: Int,
        budgetID: String,
        cloudFileID: String?,
        groupID: String?,
        nodeID: String?,
        localClockWallTime: String?,
        encryptionContext: ActualBudgetEncryptionContext?,
        syncBlock: BudgetSyncBlock? = nil
    ) {
        self.database = database
        self.generation = generation
        self.budgetID = budgetID
        self.cloudFileID = cloudFileID
        self.groupID = groupID
        self.nodeID = nodeID
        self.localClockWallTime = localClockWallTime
        self.encryptionContext = encryptionContext
        sync = BudgetSyncState(
            budgetID: budgetID, groupID: groupID, encryptionKeyID: encryptionContext?.keyID, syncBlock: syncBlock
        )
        isDemo = cloudFileID == DemoBudget.fileID
    }
}
