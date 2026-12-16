import Foundation
import FinanceKit

extension WalletTransactionFields {
    init(transaction: FinanceKit.Transaction) {
        self.init(
            id: transaction.id,
            amount: transaction.transactionAmount.amount,
            creditDebitIndicator: WalletCreditDebitIndicator(transaction.creditDebitIndicator),
            merchantName: transaction.merchantName,
            transactionDescription: transaction.transactionDescription,
            transactionDate: transaction.transactionDate,
            status: WalletTransactionStatus(transaction.status),
            walletAccountID: transaction.accountID.uuidString.lowercased()
        )
    }
}

private extension WalletCreditDebitIndicator {
    init(_ indicator: FinanceKit.CreditDebitIndicator) {
        switch indicator {
        case .credit:
            self = .credit
        case .debit:
            self = .debit
        @unknown default:
            self = .debit
        }
    }
}

private extension WalletTransactionStatus {
    init(_ status: FinanceKit.TransactionStatus) {
        switch status {
        case .authorized:
            self = .authorized
        case .memo:
            self = .memo
        case .pending:
            self = .pending
        case .booked:
            self = .booked
        case .rejected:
            self = .rejected
        @unknown default:
            self = .pending
        }
    }
}

@MainActor
protocol WalletFinanceClient {
    var isAvailable: Bool { get }
    func accounts(requestAccess: Bool) async throws -> [WalletAccount]
}

struct SystemWalletFinanceClient: WalletFinanceClient {
    var isAvailable: Bool {
        AppInstallationIdentity.current == .production && FinanceStore.isDataAvailable(.financialData)
    }

    func accounts(requestAccess: Bool) async throws -> [WalletAccount] {
        guard isAvailable else { throw WalletAccessError.unavailable }
        let store = FinanceStore.shared
        var status = try await store.authorizationStatus()
        if requestAccess, status == .notDetermined {
            try Task.checkCancellation()
            status = try await store.requestAuthorization()
        }
        switch status {
        case .authorized: break
        case .denied: throw WalletAccessError.denied
        case .notDetermined: throw WalletAccessError.cancelled
        @unknown default: throw WalletAccessError.unavailable
        }
        return try await store.accounts(query: AccountQuery()).map {
            WalletAccount(id: $0.id, name: $0.displayName, currency: $0.currencyCode)
        }
    }
}
