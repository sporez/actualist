import Foundation

enum ShortcutTransactionLimits {
    static let suggested = 50
    static let maximum = 100
    static let `default` = 25
}

extension ShortcutsBudgetSession {

    func account(id: String, includeClosed: Bool = true) async throws -> AccountEntity {
        try await prepare().account(id: id, includeClosed: includeClosed)
    }

    func category(
        id: String,
        includeHidden: Bool = true,
        includeIncome: Bool = true,
        month: String? = nil
    ) async throws -> CategoryEntity {
        let categories = try await categories(
            includeHidden: includeHidden,
            includeIncome: includeIncome,
            month: month
        )
        guard let category = categories.first(where: { $0.id == id }) else {
            throw ShortcutsError.categoryNotFound
        }
        return category
    }

    func payee(id: String, includeTransfers: Bool = true) async throws -> PayeeEntity {
        let payees = try await payees(includeTransfers: includeTransfers)
        guard let payee = payees.first(where: { $0.id == id }) else {
            throw ShortcutsError.payeeNotFound
        }
        return payee
    }

    func budgetSummary(month: String? = nil) async throws -> BudgetSummaryEntity {
        let loaded = try await loadedMonth(preferred: month)
        return BudgetSummaryEntity.make(from: loaded)
    }

    func overspentCategories(month: String? = nil) async throws -> [CategoryEntity] {
        let loaded = try await loadedMonth(preferred: month)
        let isTracking = loaded.isTrackingBudget
        return loaded.month.categoryGroups.flatMap { group -> [CategoryEntity] in
            let categories = BudgetCategoryVisibility.overspentCategories(
                in: group,
                isTrackingBudget: isTracking
            )
            return categories.compactMap { category -> CategoryEntity? in
                guard !category.isIncome, category.balance < 0 else {
                    return nil
                }
                return CategoryEntity.make(
                    from: category,
                    groupName: group.name,
                    currency: loaded.currency,
                    isTrackingBudget: loaded.isTrackingBudget
                )
            }
        }
    }

    func budgetAlerts(month: String? = nil) async throws -> [BudgetAlertEntity] {
        let loaded = try await loadedMonth(preferred: month)
        return loaded.alerts.map { alert in
            BudgetAlertEntity.make(from: alert, month: loaded.selectedMonth, currency: loaded.currency)
        }
    }

    func uncategorizedTransactions(
        month: String? = nil,
        limit: Int = ShortcutTransactionLimits.default
    ) async throws -> [TransactionEntity] {
        let prepared = try await prepare()
        let loaded = try await uncategorizedPayload(month: month, in: prepared)
        let capped = Self.cappedTransactionLimit(limit)
        return loaded.transactions.prefix(capped).compactMap { transaction in
            TransactionEntity.make(from: transaction, maps: .init(loaded), currency: prepared.currency)
        }
    }

    func uncategorizedCount(month: String? = nil) async throws -> Int {
        try await uncategorizedPayload(month: month, in: prepare()).transactions.count
    }

    func transactions(
        accountID: String? = nil,
        search: String? = nil,
        limit: Int = ShortcutTransactionLimits.default
    ) async throws -> [TransactionEntity] {
        let prepared = try await prepare()
        let capped = Self.cappedTransactionLimit(limit)
        let loaded = try await transactionPayload(
            prepared: prepared,
            accountID: accountID,
            search: search,
            limit: capped
        )
        try prepared.requireCurrent()
        return loaded.transactions.prefix(capped).compactMap { transaction in
            TransactionEntity.make(from: transaction, maps: .init(loaded), currency: prepared.currency)
        }
    }

    func transaction(id: String) async throws -> TransactionEntity {
        try await prepare().transaction(id: id)
    }

    func transactions(ids: [String]) async throws -> [TransactionEntity] {
        let prepared = try await prepare()
        var results: [TransactionEntity] = []
        results.reserveCapacity(ids.count)
        for id in ids {
            do {
                results.append(try await prepared.transaction(id: id))
            } catch ShortcutsError.transactionNotFound {
                continue
            }
        }
        return results
    }

    func actualTransaction(id: String) async throws -> ActualTransaction {
        try await prepare().actualTransaction(id: id)
    }

    func transferPayee(forAccountID accountID: String) async throws -> PayeeEntity {
        try await prepare().transferPayee(forAccountID: accountID)
    }

    func reportsDashboard(month: String? = nil) async throws -> ReportsDashboardSnapshot {
        let prepared = try await prepare()
        let loaded = try await prepared.loadedMonth(preferred: month)
        let range = Self.reportRange(for: loaded.selectedMonth)
        if let cached = prepared.store.reports.cachedReportsDashboard(budgetID: prepared.budgetID, range: range) {
            return cached
        }
        let dashboard = try await prepared.store.reports.refreshReportsDashboard(
            budgetID: prepared.budgetID,
            range: range
        )
        try prepared.requireCurrent()
        return dashboard
    }

    static func cappedTransactionLimit(_ limit: Int) -> Int {
        min(max(limit, 1), ShortcutTransactionLimits.maximum)
    }

    static func reportRange(for monthID: String) -> ReportDateRange {
        let calendar = ReportCalendar.gregorianLocal
        guard let monthStart = ReportCalendar.date(fromMonthID: monthID, calendar: calendar) else {
            return .dashboard(through: Date())
        }
        let today = calendar.startOfDay(for: Date())
        let nextMonth = calendar.date(byAdding: .month, value: 1, to: monthStart) ?? monthStart
        let monthEnd = calendar.date(byAdding: .day, value: -1, to: nextMonth) ?? monthStart
        let currentMonthID = ReportCalendar.monthID(for: today, calendar: calendar)
        let through = monthID == currentMonthID ? today : monthEnd
        return .dashboard(through: through, calendar: calendar)
    }

    private func uncategorizedPayload(month: String?, in prepared: PreparedBudget) async throws -> LoadedUncategorizedTransactions {
        let loadedMonth = try await prepared.loadedMonth(preferred: month)
        let loaded: LoadedUncategorizedTransactions
        if let cached = prepared.store.transactions.cachedUncategorizedTransactions(
            budgetID: prepared.budgetID,
            month: loadedMonth.selectedMonth
        ) {
            loaded = cached
        } else {
            loaded = try await prepared.store.transactions.uncategorizedTransactions(
                budgetID: prepared.budgetID,
                month: loadedMonth.selectedMonth
            )
        }
        try prepared.requireCurrent()
        // Dedicated Shortcut reads stay month-scoped; the Budget banner is global.
        let monthID = loadedMonth.selectedMonth
        return LoadedUncategorizedTransactions(
            transactions: loaded.transactions.filter { $0.date.hasPrefix(monthID) },
            accountNames: loaded.accountNames,
            categoryNames: loaded.categoryNames,
            payeeNames: loaded.payeeNames,
            transferPayeeIDs: loaded.transferPayeeIDs,
            transferAccountIDsByPayeeID: loaded.transferAccountIDsByPayeeID,
            offBudgetAccountIDs: loaded.offBudgetAccountIDs,
            categoryGroups: loaded.categoryGroups
        )
    }

    private func transactionPayload(
        prepared: PreparedBudget,
        accountID: String?,
        search: String?,
        limit: Int
    ) async throws -> LoadedAccountTransactions {
        let store = prepared.store
        let budgetID = prepared.budgetID
        let query = search?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasQuery = query.map { !$0.isEmpty } ?? false
        if let accountID {
            if hasQuery, let query {
                return try await store.transactions.transactionPage(
                    budgetID: budgetID,
                    scope: .account(accountID),
                    query: TransactionFeedQuery(text: query),
                    limit: limit,
                    offset: 0
                )
            }
            if let cached = store.transactions.cachedTransactions(budgetID: budgetID, scope: .account(accountID), query: TransactionFeedQuery()) {
                return cached
            }
            try await store.transactions.refreshTransactions(budgetID: budgetID, scope: .account(accountID), query: TransactionFeedQuery())
            try prepared.requireCurrent()
            return try requireCachedTransactions(
                store.transactions.cachedTransactions(budgetID: budgetID, scope: .account(accountID), query: TransactionFeedQuery())
            )
        }
        if hasQuery, let query {
            return try await store.transactions.transactionPage(
                budgetID: budgetID,
                scope: .spending,
                query: TransactionFeedQuery(text: query),
                limit: limit,
                offset: 0
            )
        }
        if let cached = store.transactions.cachedTransactions(budgetID: budgetID,scope: .spending,query: TransactionFeedQuery()) {
            return cached
        }
        try await store.transactions.refreshTransactions(budgetID: budgetID,scope: .spending,query: TransactionFeedQuery())
        try prepared.requireCurrent()
        return try requireCachedTransactions(store.transactions.cachedTransactions(budgetID: budgetID,scope: .spending,query: TransactionFeedQuery()))
    }

    private func requireCachedTransactions(
        _ loaded: LoadedAccountTransactions?
    ) throws -> LoadedAccountTransactions {
        guard let loaded else {
            throw ShortcutsError.transactionNotFound
        }
        return loaded
    }
}

struct TransactionNameMaps {
    let accountNames: [String: String]
    let categoryNames: [String: String]
    let payeeNames: [String: String]
    let transferPayeeIDs: Set<String>

    init(
        accountNames: [String: String],
        categoryNames: [String: String],
        payeeNames: [String: String],
        transferPayeeIDs: Set<String>
    ) {
        self.accountNames = accountNames
        self.categoryNames = categoryNames
        self.payeeNames = payeeNames
        self.transferPayeeIDs = transferPayeeIDs
    }

    init(_ loaded: LoadedAccountTransactions) {
        accountNames = loaded.accountNames
        categoryNames = loaded.categoryNames
        payeeNames = loaded.payeeNames
        transferPayeeIDs = loaded.transferPayeeIDs
    }

    init(_ loaded: LoadedUncategorizedTransactions) {
        accountNames = loaded.accountNames
        categoryNames = loaded.categoryNames
        payeeNames = loaded.payeeNames
        transferPayeeIDs = loaded.transferPayeeIDs
    }
}
