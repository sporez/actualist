import Foundation
import GRDB

enum WatchSourceSQL {
    static func payee(id: String, in database: isolated BudgetDatabase) throws -> ActualPayee? {
        let target = try database.queue.read { db in
            try PayeeSQL.payeeMappingTargets(in: database, db: db)[id] ?? id
        }
        return try PayeeSQL.fetchPayees(orderedForPicker: false, in: database).first {
            $0.id == target && $0.transferAccount == nil
        }
    }

    static func fetch(
        now: Date, privacyEnabled: Bool, preferredIDs: [String], defaultID: String?,
        in database: isolated BudgetDatabase
    ) throws -> WatchBudgetSource {
        let displays = try AccountSQL.fetchAccounts(in: database).map { AccountDisplay(account: $0, balance: nil) }
        let groups = try AccountGroupSQL.fetchAccountGroups(in: database)
        let ordered = AccountListLayout.sections(displays: displays, groups: groups, preferredIDs: preferredIDs)
            .filter { $0.kind != .closed }.flatMap(\.accounts).map(\.id)
        let account = AccountListLayout.openDefault(in: displays, id: defaultID)?.id ?? ordered.first
        return try database.queue.read { db in
            let currency = try BudgetCurrencySQL.budgetCurrency(in: database, db: db)
            let categories = try BudgetMonthSQL.fetchCategoryGroups(categoryValues: [:], in: database, db: db)
            return try WatchBudgetSource(
                currency: currency, accountIDs: ordered,
                spending: DailySpendingSQL.fetch(now: now, groups: categories, in: database, db: db),
                entry: privacyEnabled ? nil : WatchEntrySQL.fetch(
                    now: now, groups: categories, currency: currency, defaultAccountID: account, in: database, db: db
                )
            )
        }
    }
}
