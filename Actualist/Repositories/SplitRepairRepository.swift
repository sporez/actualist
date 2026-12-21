import Foundation

/// The whole-budget split and transfer repair behind Settings → Budget & Data.
@MainActor
protocol SplitRepairRepositoryProtocol: AnyObject {
    func repairSplitTransactionsAndRefresh(budgetID: String) async throws -> SplitTransactionRepairResult
}
