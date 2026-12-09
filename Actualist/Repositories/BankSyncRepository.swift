@MainActor
protocol BankSyncRepositoryProtocol: Sendable {
    var sessionGeneration: Int { get }
    func isCurrentSession(budgetID: String, generation: Int) -> Bool
    func bankSyncAccountRows(budgetID: String) async throws -> [BankSyncAccountStatusRow]
    func bankSyncLastRun(budgetID: String) async throws -> BankSyncLastRun?
    func recordBankSyncLastRun(_ run: BankSyncLastRun, budgetID: String) async throws
    func recordUnreadableDownloads(_ plans: [BankSyncReview.AccountPlan], budgetID: String) async
    func linkBankAccount(_ localAccountID: String, to remote: SimpleFINRemoteAccount, budgetID: String) async throws
    func unlinkBankAccount(_ localAccountID: String, budgetID: String) async throws
    func applyBankSyncPlan(
        _ plan: BankSyncReview.AccountPlan,
        budgetID: String,
        backgroundNotificationID: String?
    ) async throws -> BankSyncReview.ApplyResult
}

/// One open account and its link state on the Bank Sync screen.
struct BankSyncAccountStatusRow: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let isLinked: Bool
    let syncSource: String?
    let remoteAccountID: String?
    let lastSyncEpochMilliseconds: Int64?
    let durableStatus: String?
}
