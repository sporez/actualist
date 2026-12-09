@MainActor
protocol BankSyncRunRepositoryProtocol: Sendable {
    func downloadBankSyncRun(
        accountIDs: [String],
        budgetID: String,
        omitsUnconfiguredSimpleFIN: Bool,
        beforeSimpleFINRequest: (@MainActor () async throws -> Void)?,
        enableBankingDeadline: ContinuousClock.Instant?
    ) async throws -> BankSyncDownloadRun
}

struct BankSyncDownloadRun: Sendable {
    /// In requested order. An account without a plan was not downloaded:
    /// its SimpleFIN batch failed, or a background deadline came first.
    var plans: [BankSyncReview.AccountPlan]
    /// The SimpleFIN part failed while Enable Banking accounts were in the
    /// same run. Those accounts' statuses are already recorded and they
    /// have no plan. A run with only SimpleFIN accounts throws instead.
    var simpleFINFailure: (any Error)?
    /// Neither the server nor this device can serve SimpleFIN, and the
    /// caller asked for its accounts to be left out.
    var omittedSimpleFIN = false
}
