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
    let payees = PayeeCacheState()
    let accounts = AccountCacheState()
    let bankSync = BankSyncRequestState()
    let walletLinks = WalletLinkCacheState()
    let schedules = ScheduleCacheState()
    let templateBrowser = TemplateBrowserCacheState()
    let launch: BudgetLaunchState
    let budgetMonth = BudgetMonthCacheState()
    let transactionFeeds = TransactionFeedCacheState()
    let reports = ReportCacheState()
    #if DEBUG
    var bankSyncPreview: BankSyncPreviewRepository?
    #endif

    static func require(_ opening: BudgetSession?, for budgetID: String) throws -> BudgetSession {
        guard let opening, opening.budgetID == budgetID else { throw LocalFirstError.budgetNotOpened }
        return opening
    }

    init(
        database: BudgetDatabase,
        generation: Int,
        budgetID: String,
        cloudFileID: String?,
        groupID: String?,
        nodeID: String?,
        localClockWallTime: String?,
        encryptionContext: ActualBudgetEncryptionContext?,
        launchFiles: BudgetLaunchSnapshotFiles? = nil,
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
        launch = BudgetLaunchState(files: launchFiles)
        sync = BudgetSyncState(
            budgetID: budgetID, groupID: groupID, encryptionKeyID: encryptionContext?.keyID, syncBlock: syncBlock
        )
        isDemo = cloudFileID == DemoBudget.fileID
    }
}

/// A newer attempt can still fail. Only a successful publication supersedes an earlier read.
struct CacheReadOrder {
    private var tickets = OperationGeneration()
    private var lastSuccess = 0

    mutating func begin() -> Int { tickets.begin() }

    mutating func accept(_ ticket: Int) -> Bool {
        guard ticket > lastSuccess else { return false }
        lastSuccess = ticket
        return true
    }
}
