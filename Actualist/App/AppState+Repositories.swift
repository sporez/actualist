extension AppState {
    var budgetRepository: any BudgetRepositoryProtocol { localFirstStore.budget }
    var transactionRepository: any TransactionRepositoryProtocol { localFirstStore.transactions }
    var walletImportRepository: any WalletImportRepositoryProtocol { localFirstStore.walletImport }
    var accountRepository: any AccountRepositoryProtocol { localFirstStore.accounts }
    var reconciliationRepository: any AccountReconciliationRepositoryProtocol { localFirstStore.reconciliation }
    var payeeRepository: any PayeeRepositoryProtocol { localFirstStore.payees }
    var ruleRepository: any RuleRepositoryProtocol { localFirstStore.rules }
    var reportsRepository: any ReportsRepositoryProtocol { localFirstStore.reports }

    /// The newest change to the selected budget that touched one of `caches`.
    /// A screen that copies those caches refetches when it moves.
    func dataRevision(of caches: Set<BudgetCache>) -> UInt64? {
        localFirstStore.cacheCoherence.revision(of: caches, budgetID: settings.selectedBudgetID)
    }

    func recordLocalDataMutation() {
        localDataRevision &+= 1
    }
}
