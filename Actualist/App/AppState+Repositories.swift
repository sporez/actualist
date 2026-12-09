extension AppState {
    var budgetRepository: any BudgetRepositoryProtocol { localFirstStore.budget }
    var transactionRepository: any TransactionRepositoryProtocol { localFirstStore.transactions }
    var walletImportRepository: any WalletImportRepositoryProtocol { localFirstStore.walletImport }
    var accountRepository: any AccountRepositoryProtocol { localFirstStore.accounts }
    var reconciliationRepository: any AccountReconciliationRepositoryProtocol { localFirstStore.reconciliation }
    var payeeRepository: any PayeeRepositoryProtocol { localFirstStore.payees }
    var ruleRepository: any RuleRepositoryProtocol { localFirstStore.rules }
    var reportsRepository: any ReportsRepositoryProtocol { localFirstStore.reports }

    func recordLocalDataMutation() {
        localDataRevision &+= 1
    }
}
