import Foundation

struct WalletAccount: Identifiable, Equatable, Codable, Sendable {
    let id: UUID
    let name: String
    let currency: String
    var isLiability = false
}

struct WalletLink: Identifiable, Equatable, Codable, Sendable {
    var id = UUID()
    let source: WalletAccount
    let accountID: String
    let cutoff: Date
    var lastSync: Date?
    var result: String?

    func health(
        destination: ActualAccount?, currency: BudgetCurrency, isAvailable: Bool
    ) -> (status: String, state: ActualBankSyncState) {
        guard let destination, !destination.closed else {
            return ("Account closed or removed. Unlink to choose another.", .failed)
        }
        guard !destination.bankSyncLinked else { return ("Another feed is linked. Wallet sync paused.", .failed) }
        guard currency.accepts(source.currency) else { return (WalletAccessError.currency.localizedDescription, .failed) }
        guard isAvailable else { return ("Wallet unavailable on this device.", .failed) }
        // The persisted result is either an import summary or WalletAccessError copy.
        if let result, WalletAccessError.allCases.contains(where: { $0.errorDescription == result }) {
            return (result, .failed)
        }
        return (result ?? "Use Sync All to import activity.", .healthy)
    }
}

struct WalletLinkSnapshot: Sendable {
    let links: [WalletLink]
    let destinations: [ActualAccount]
    let currency: BudgetCurrency

    var syncableLinks: [WalletLink] {
        links.filter { link in
            currency.accepts(link.source.currency) && destinations.contains {
                $0.id == link.accountID && !$0.closed && !$0.bankSyncLinked
            }
        }
    }
}

enum WalletAccessError: LocalizedError, Equatable, CaseIterable {
    case unavailable, denied, cancelled, accountChanged, destinationChanged, currency, failed

    var errorDescription: String? {
        switch self {
        case .unavailable: "Apple Wallet access is unavailable on this device."
        case .denied: "Allow financial data access for Actualist in Settings, then try again."
        case .cancelled: "Wallet access was cancelled."
        case .accountChanged: "This account is no longer shared. Check Wallet access in Settings."
        case .destinationChanged: "Choose an open account without another feed. Unlink the existing feed first."
        case .currency: "The Wallet currency doesn’t match this budget."
        case .failed: "Couldn’t read Apple Wallet. Try again later."
        }
    }
}

@MainActor
protocol WalletImportRepositoryProtocol {
    var isAvailable: Bool { get }
    var generation: Int { get }
    var server: String? { get }
    func cachedLinks(budgetID: String) -> (links: [WalletLink], currency: BudgetCurrency, isAvailable: Bool)?
    func snapshot(budgetID: String) async throws -> WalletLinkSnapshot
    func sharedAccounts(requestAccess: Bool) async throws -> [WalletAccount]
    func link(_ links: [WalletLink], budgetID: String, generation: Int) async throws
    func sync(_ link: WalletLink, budgetID: String, notificationID: String?) async throws -> BankSyncReview.ApplyResult
    func unlink(_ link: WalletLink, budgetID: String, generation: Int) async throws
}
