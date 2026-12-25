import Foundation
import GRDB

enum WatchEntrySQL {
    static func fetch(
        now: Date, groups: [BudgetMonthCategoryGroup], currency: BudgetCurrency, defaultAccountID: String?,
        in database: isolated BudgetDatabase, db: Database
    ) throws -> WatchEntryOptions {
        let visible = groups.flatMap { BudgetCategoryVisibility.visibleCategories(in: $0) }
        let expenses = Set(visible.filter { !$0.isIncome }.map(\.id))
        let income = visible.filter(\.isIncome).map { WatchEntryOptions.Category(id: $0.id, name: $0.name) }
        return WatchEntryOptions(
            currencyCode: currency.code, defaultAccountID: defaultAccountID,
            payees: try payees(now: now, expenses: expenses, in: database, db: db), incomeCategories: income
        )
    }

    private static func payees(
        now: Date, expenses: Set<String>, in database: isolated BudgetDatabase, db: Database
    ) throws -> [WatchEntryOptions.Payee] {
        guard try database.tableExists("payees", db: db), try database.tableExists("transactions", db: db) else { return [] }
        let columns = try database.columnSet(for: "transactions", db: db)
        let split = TransactionSplitQueryExpressions(columns: columns)
        let joins = try TransactionReadJoins.resolve(
            split: split, transactionColumns: columns, includeNames: false, in: database, db: db
        )
        let date = database.normalizedDateExpression(split.qualifiedDate)
        let payees = try database.columnSet(for: "payees", db: db)
        let favorite = payees.contains("favorite") ? "COALESCE(p.favorite, 0)" : "0"
        let transfer = AccountColumns.transferPayee(in: payees).map { "p.\($0)" } ?? "NULL"
        // Rank by the stored category before checking its mapped target. A deleted or
        // hidden last choice must not silently revive an older suggestion.
        let rows = try Row.fetchAll(db, sql: """
            WITH history AS (
                SELECT \(joins.livePayee) AS payee, \(joins.liveCategory) AS category,
                       \(date) AS day, \(split.effectiveCategory(category: split.qualifiedCategory)) AS original,
                       t.id AS txn, \(split.qualifiedSortOrder) AS position
                FROM transactions t
                \(split.parentJoin())
                \(joins.sql)
                WHERE \(split.liveEffectivePredicate()) AND \(joins.livePayee) IS NOT NULL
            ), choices AS (
                SELECT p.id, p.name, \(favorite) AS starred, COUNT(h.payee) AS uses
                FROM payees p LEFT JOIN history h ON h.payee = p.id AND h.day > ? AND h.day <= ?
                WHERE \(database.predicateForLiveRows(columns: payees, tableAlias: "p"))
                  AND \(transfer) IS NULL AND length(trim(p.name, char(9,10,13,32))) > 0
                GROUP BY p.id
                HAVING starred = 1 OR uses > 0
                ORDER BY starred DESC, uses DESC, p.name COLLATE NOCASE, p.id LIMIT 40
            ), suggestions AS (
                SELECT payee, category, row_number() OVER (
                    PARTITION BY payee ORDER BY day DESC, position DESC, txn
                ) AS rank
                FROM history WHERE original IS NOT NULL AND original != '' AND payee IN (SELECT id FROM choices)
            )
            SELECT c.id, c.name, s.category FROM choices c
            LEFT JOIN suggestions s ON s.payee = c.id AND s.rank = 1
            ORDER BY c.starred DESC, c.uses DESC, c.name COLLATE NOCASE, c.id
            """, arguments: [PayeeSQL.recentPayeeCutoff(now: now), ActualDateOnly.today(now: now)])
        return rows.compactMap { row in
            guard let id = row["id"] as String?, let name = row["name"] as String?,
                  !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let category = row["category"] as String?
            return .init(id: id, name: name, categoryID: category.flatMap { expenses.contains($0) ? $0 : nil })
        }
    }
}
