import Foundation
import GRDB

enum TransactionCSVExportSQL {
    static func fetchTransactionCSVExportRows(
        accountID: String,
        query: TransactionFeedQuery,
        in database: isolated BudgetDatabase
    ) throws -> [TransactionCSVExportRow] {
        try TransactionQuerySQL.withTransactionExportSnapshot(accountID: accountID, query: query, in: database) { db, transactions in
            let accountNames = try EntityNameMapSQL.names(table: "accounts", liveOnly: false, in: database, db: db)
            let categoryNames = try transactionCSVCategoryNames(in: database, db: db)
            return transactions.compactMap { transaction in
                guard let id = transaction.id else { return nil }
                let familyID = transaction.isChild ? transaction.parentID ?? id : id
                let category = categoryNames[transaction.category ?? ""]
                return TransactionCSVExportRow(
                    id: id,
                    familyID: familyID,
                    accountName: accountNames[transaction.account] ?? "",
                    date: transaction.date,
                    payeeName: transaction.payeeName ?? "",
                    notes: transaction.notes,
                    categoryGroupName: category?.group ?? "",
                    categoryName: category?.name ?? "",
                    amountMinorUnits: transaction.amount ?? 0,
                    isCleared: transaction.cleared?.boolValue ?? false,
                    isReconciled: transaction.reconciled,
                    isParent: transaction.isParent,
                    isChild: transaction.isChild
                )
            }
        }
    }

    private static func transactionCSVCategoryNames(
        in database: isolated BudgetDatabase, db: Database
    ) throws -> [String: (group: String, name: String)] {
        guard try database.tableExists("categories", db: db) else { return [:] }
        let categoryColumns = try database.columnSet(for: "categories", db: db)
        let groupColumn = CategoryColumns.group(in: categoryColumns)
        let groups = try EntityNameMapSQL.names(table: "category_groups", liveOnly: true, in: database, db: db)
        let groupExpression = groupColumn.map { "c.\($0)" } ?? "NULL"
        let rows = try Row.fetchAll(db, sql: "SELECT c.id, c.name, \(groupExpression) AS group_id FROM categories c")
        return Dictionary(
            rows.compactMap { row -> (String, (group: String, name: String))? in
                guard let id = row["id"] as String? else { return nil }
                let groupID = row["group_id"] as String?
                return (id, (groupID.flatMap { groups[$0] } ?? "", row["name"] as String? ?? ""))
            },
            uniquingKeysWith: { _, latest in latest }
        )
    }
}
