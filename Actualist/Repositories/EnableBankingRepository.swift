@MainActor
protocol EnableBankingRepositoryProtocol: Sendable {
    func cachedSupport() -> BankSyncServerSupport?
    func support(budgetID: String) async throws -> BankSyncServerSupport
}
