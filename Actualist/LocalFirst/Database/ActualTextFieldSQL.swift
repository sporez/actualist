import Foundation
import GRDB

/// Each text field a filter can name (`ActualTextField`) as an expression over a transaction read, written
/// here entry by entry. A deleted row reads as nothing, as Actual's joins read it, and so does a table or
/// column the budget lacks.
enum ActualTextFieldSQL {
    static func expression(
        _ field: ActualTextField,
        split: TransactionSplitQueryExpressions,
        joins: TransactionReadJoins,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> String {
        let read = Read(split: split, joins: joins)
        let column = field.column.rawValue
        switch field.owner {
        case .transaction:
            return try transactionColumn(field.column, split: split, in: database, db: db)
        case .account(let link):
            return try value(of: column, in: "accounts", id: accountID(link, read, in: database, db: db), database: database, db: db)
        case .accountGroup(let link):
            let account = try accountID(link, read, in: database, db: db)
            let group = try value(of: "account_group_id", in: "accounts", id: account, database: database, db: db)
            return try value(of: column, in: "account_groups", id: group, database: database, db: db)
        case .payee(let link):
            return try payeeName(payeeID(link, read, in: database, db: db), in: database, db: db)
        case .category:
            return try value(
                of: column, in: "categories", id: split.effectiveCategory(category: joins.liveCategory), database: database, db: db
            )
        case .categoryGroup:
            let group = try storedCategoryGroup(split: split, joins: joins, in: database, db: db)
            return try value(of: column, in: "category_groups", id: group, database: database, db: db)
        case .schedule:
            if field.column == .amountOperation {
                return try scheduleCondition(
                    "op", fields: ["amount"], operations: ["is", "isapprox", "isbetween"], read, in: database, db: db
                )
            }
            return try value(of: column, in: "schedules", id: split.qualifiedSchedule, database: database, db: db)
        case .scheduleRule:
            let rule = try value(of: "rule", in: "schedules", id: split.qualifiedSchedule, database: database, db: db)
            return try value(of: column, in: "rules", id: rule, database: database, db: db)
        }
    }

    private struct Read {
        let split: TransactionSplitQueryExpressions
        let joins: TransactionReadJoins
    }

    /// Actual's public `account`: nothing once the account is deleted.
    static func liveAccount(
        split: TransactionSplitQueryExpressions, in database: isolated BudgetDatabase, db: Database
    ) throws -> String {
        guard try database.tableExists("accounts", db: db) else { return split.qualifiedAccount }
        return try value(of: "id", in: "accounts", id: split.qualifiedAccount, database: database, db: db)
    }

    /// Actual's `category.group`: the live group of the row's live category. A split parent has none.
    static func liveCategoryGroup(
        split: TransactionSplitQueryExpressions, joins: TransactionReadJoins, in database: isolated BudgetDatabase, db: Database
    ) throws -> String {
        let group = try storedCategoryGroup(split: split, joins: joins, in: database, db: db)
        return try value(of: "id", in: "category_groups", id: group, database: database, db: db)
    }

    private static func transactionColumn(
        _ column: ActualTextField.Column, split: TransactionSplitQueryExpressions, in database: isolated BudgetDatabase, db: Database
    ) throws -> String {
        let columns = try database.columnSet(for: "transactions", db: db)
        let stored: String? = switch column {
        case .notes: columns.contains("notes") ? "notes" : nil
        case .importedID: TransactionRowColumns.importedID(in: columns)
        case .importedPayee: TransactionRowColumns.importedPayee(in: columns)
        case .rawSyncedData: columns.contains("raw_synced_data") ? "raw_synced_data" : nil
        default: nil
        }
        return stored.map { "\(split.tableAlias).\($0)" } ?? "NULL"
    }

    /// One column of the live row of `table` with that ID.
    private static func value(
        of column: String, in table: String, id: String, database: isolated BudgetDatabase, db: Database
    ) throws -> String {
        guard try database.tableExists(table, db: db) else { return "NULL" }
        let columns = try database.columnSet(for: table, db: db)
        guard columns.contains(column) else { return "NULL" }
        let live = database.predicateForLiveRows(columns: columns, tableAlias: "named")
        return "(SELECT named.\(database.quotedIdentifier(column)) FROM \(table) named WHERE named.id = \(id) AND \(live))"
    }

    private static func storedCategoryGroup(
        split: TransactionSplitQueryExpressions, joins: TransactionReadJoins, in database: isolated BudgetDatabase, db: Database
    ) throws -> String {
        guard try database.tableExists("categories", db: db),
              let group = CategoryColumns.group(in: try database.columnSet(for: "categories", db: db)) else { return "NULL" }
        return try value(
            of: group, in: "categories", id: split.effectiveCategory(category: joins.liveCategory), database: database, db: db
        )
    }

    // MARK: - Accounts and payees

    private static func accountID(
        _ link: ActualTextField.AccountLink, _ read: Read, in database: isolated BudgetDatabase, db: Database
    ) throws -> String {
        switch link {
        case .transaction:
            return read.split.qualifiedAccount
        case .schedule:
            return try scheduleCondition("value", fields: ["acct", "account"], operations: ["is"], read, in: database, db: db)
        case .transfer(let payee):
            guard let column = try transferAccountColumn(in: database, db: db) else { return "NULL" }
            return try value(of: column, in: "payees", id: payeeID(payee, read, in: database, db: db), database: database, db: db)
        }
    }

    private static func payeeID(
        _ link: ActualTextField.PayeeLink, _ read: Read, in database: isolated BudgetDatabase, db: Database
    ) throws -> String {
        guard link == .schedule else { return read.joins.livePayee }
        let stored = try scheduleCondition("value", fields: ["description", "payee"], operations: ["is"], read, in: database, db: db)
        guard try database.tableExists("payee_mapping", db: db),
              let target = PayeeMappingColumns.target(in: try database.columnSet(for: "payee_mapping", db: db)) else { return "NULL" }
        return "(SELECT mapped.\(target) FROM payee_mapping mapped WHERE mapped.id = \(stored))"
    }

    private static func transferAccountColumn(in database: isolated BudgetDatabase, db: Database) throws -> String? {
        guard try database.tableExists("payees", db: db) else { return nil }
        return AccountColumns.transferPayee(in: try database.columnSet(for: "payees", db: db))
    }

    /// Actual's `v_payees`: a transfer payee has its account's name, and none once that account is deleted.
    private static func payeeName(_ id: String, in database: isolated BudgetDatabase, db: Database) throws -> String {
        let stored = try value(of: "name", in: "payees", id: id, database: database, db: db)
        guard let transfer = try transferAccountColumn(in: database, db: db) else { return stored }
        let account = try value(of: transfer, in: "payees", id: id, database: database, db: db)
        let liveAccount = try value(of: "id", in: "accounts", id: account, database: database, db: db)
        let accountName = try value(of: "name", in: "accounts", id: account, database: database, db: db)
        return """
            CASE WHEN \(account) IS NULL THEN \(stored)
                 WHEN \(liveAccount) IS NOT NULL THEN COALESCE(\(accountName), \(stored)) END
            """
    }

    // MARK: - Schedules

    /// Part of the first condition of the schedule's rule on one of `fields`, which is where Actual's
    /// `v_schedules` reads `_payee`, `_account` and `_amountOp` (schedules/app.ts `onRuleUpdate`).
    private static func scheduleCondition(
        _ key: String, fields: [String], operations: [String], _ read: Read, in database: isolated BudgetDatabase, db: Database
    ) throws -> String {
        guard try database.tableExists("schedules", db: db), try database.tableExists("rules", db: db) else { return "NULL" }
        let columns = try database.columnSet(for: "schedules", db: db)
        guard columns.contains("rule"), try database.columnSet(for: "rules", db: db).contains("conditions") else { return "NULL" }
        func list(_ words: [String]) -> String { words.map { "'\($0)'" }.joined(separator: ", ") }
        return """
            (SELECT json_extract(held.value, '$.\(key)')
             FROM schedules planned JOIN rules ruled ON ruled.id = planned.rule,
                  json_each(CASE WHEN json_valid(ruled.conditions) THEN ruled.conditions ELSE '[]' END) held
             WHERE planned.id = \(read.split.qualifiedSchedule)
               AND \(database.predicateForLiveRows(columns: columns, tableAlias: "planned"))
               AND json_extract(held.value, '$.field') IN (\(list(fields)))
               AND json_extract(held.value, '$.op') IN (\(list(operations)))
             ORDER BY held.key LIMIT 1)
            """
    }
}
