@MainActor
protocol SimpleFINRepositoryProtocol: Sendable {
    func cachedSupport() -> BankSyncServerSupport?
    func support(budgetID: String) async throws -> BankSyncServerSupport
    func cachedRemoteAccounts() -> [SimpleFINRemoteAccount]?
    func remoteAccounts(budgetID: String) async throws -> [SimpleFINRemoteAccount]
    func usesDeviceKey(after error: any Error) -> Bool
    func hasDeviceKey() throws -> Bool
    func claimDeviceToken(_ setupToken: String) async throws
    func forgetDeviceKey() throws
}
