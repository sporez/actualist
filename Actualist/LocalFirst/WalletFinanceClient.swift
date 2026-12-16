import Foundation
import FinanceKit

extension WalletTransactionFields {
    init(transaction: FinanceKit.Transaction) throws {
        self.init(
            id: transaction.id,
            amount: transaction.transactionAmount.amount,
            creditDebitIndicator: try WalletCreditDebitIndicator(transaction.creditDebitIndicator),
            merchantName: transaction.merchantName,
            transactionDescription: transaction.transactionDescription,
            transactionDate: transaction.transactionDate,
            status: WalletTransactionStatus(transaction.status),
            walletAccountID: transaction.accountID.uuidString.lowercased()
        )
    }
}

private extension WalletCreditDebitIndicator {
    init(_ indicator: FinanceKit.CreditDebitIndicator) throws {
        switch indicator {
        case .credit:
            self = .credit
        case .debit:
            self = .debit
        @unknown default:
            throw WalletAccessError.failed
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
    func transactions(for account: WalletAccount, since cutoff: Date, through end: Date) async throws -> [WalletTransactionFields]
    func balance(for account: WalletAccount, includingPending: Bool, currency: BudgetCurrency) async throws -> Int?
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
            var account = WalletAccount(id: $0.id, name: $0.displayName, currency: $0.currencyCode)
            if case .liability = $0 { account.isLiability = true }
            return account
        }
    }

    func transactions(
        for account: WalletAccount, since cutoff: Date, through end: Date
    ) async throws -> [WalletTransactionFields] {
        let id = account.id
        let query = TransactionQuery(
            sortDescriptors: [SortDescriptor(\.transactionDate)],
            predicate: #Predicate { $0.accountID == id && $0.transactionDate >= cutoff && $0.transactionDate <= end }
        )
        return try await FinanceStore.shared.transactions(query: query).map {
            guard $0.transactionAmount.currencyCode == account.currency else { throw WalletAccessError.currency }
            return try WalletTransactionFields(transaction: $0)
        }
    }

    func balance(for account: WalletAccount, includingPending: Bool, currency: BudgetCurrency) async throws -> Int? {
        // Available credit isn't a liability balance. Don't infer a starting
        // balance from it, or subtract pending charges from a booked balance.
        if includingPending && account.isLiability { return nil }
        let id = account.id
        let query = AccountBalanceQuery(predicate: #Predicate { $0.accountID == id })
        let balances = try await FinanceStore.shared.accountBalances(query: query)
        let latest = balances.filter { $0.accountID == id }
            .compactMap { includingPending ? $0.available : $0.booked }
            .max { $0.asOfDate < $1.asOfDate }
        guard let latest, latest.amount.currencyCode == account.currency else { return nil }
        if latest.amount.amount == 0 { return 0 }
        return WalletTransactionMapper.signedMinorUnits(
            amount: latest.amount.amount, indicator: try WalletCreditDebitIndicator(latest.creditDebitIndicator),
            currency: currency
        )
    }
}
