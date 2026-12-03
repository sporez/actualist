import Foundation
import GRDB

/// Payee category learning: after a write, the rules that file a payee's
/// transactions under the category its recent ones share. It builds messages
/// inside the caller's write transaction; `RuleSQL` owns the rule rows.
enum CategoryLearningSQL {
    static func categoryLearningRuleMessages(
        changedTransactionIDs: Set<String>,
        builder: inout LocalFirstSyncMessageBuilder,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> [ActualSyncDecodedMessage] {
        guard !changedTransactionIDs.isEmpty else { return [] }
        guard try globalCategoryLearningEnabled(in: database, db: db),
              try database.tableExists("transactions", db: db),
              try database.tableExists("payees", db: db),
              try database.tableExists("rules", db: db) else { return [] }
        let rules = try RuleSQL.fetchRules(in: database, db: db)
        let transactionColumns = try database.columnSet(for: "transactions", db: db)
        guard transactionColumns.contains("id"), transactionColumns.contains("date"),
              transactionColumns.contains("category"),
              let payeeColumn = TransactionRowColumns.payee(in: transactionColumns) else {
            return []
        }
        let payeeColumns = try database.columnSet(for: "payees", db: db)
        guard payeeColumns.contains("learn_categories") else { return [] }
        let placeholders = Array(repeating: "?", count: changedTransactionIDs.count).joined(separator: ",")
        let changedRows = try Row.fetchAll(
            db,
            sql: "SELECT id, date, \(database.quotedIdentifier(payeeColumn)) AS payee_id FROM transactions WHERE id IN (\(placeholders))",
            arguments: StatementArguments(Array(changedTransactionIDs))
        )
        let mappingTargets = try PayeeSQL.payeeMappingTargets(in: database, db: db)
        let changedPayeeIDs = Set(changedRows.compactMap { row -> String? in
            guard let rawPayeeID = row["payee_id"] as String? else { return nil }
            return mappingTargets[rawPayeeID] ?? rawPayeeID
        })
        guard !changedPayeeIDs.isEmpty else { return [] }
        let oldestDate = changedRows.compactMap { normalizedDateString($0["date"]) }.min() ?? "1970-01-01"
        let (lowerBound, upperBound) = Self.categoryLearningWindow(oldestDate: oldestDate)
        let payeePlaceholders = Array(repeating: "?", count: changedPayeeIDs.count).joined(separator: ",")
        let parentPredicate = TransactionRowColumns.isParent(in: transactionColumns)
            .map { "AND (t.\($0) = 0 OR t.\($0) IS NULL)" } ?? ""
        let rawPayee = "t.\(database.quotedIdentifier(payeeColumn))"
        var resolvedPayee = rawPayee
        var mappingJoin = ""
        if let mapping = try PayeeSQL.usablePayeeMappingColumns(in: database, db: db) {
            mappingJoin = "LEFT JOIN payee_mapping pm ON pm.id = \(rawPayee)"
            resolvedPayee = "COALESCE(pm.\(database.quotedIdentifier(mapping.target)), \(rawPayee))"
        }
        var accountJoin = ""
        var openAccountPredicate = ""
        if let accountColumn = TransactionRowColumns.account(in: transactionColumns),
           try database.tableExists("accounts", db: db) {
            let accountColumns = try database.columnSet(for: "accounts", db: db)
            if accountColumns.contains("id"), accountColumns.contains("closed") {
                accountJoin = "LEFT JOIN accounts a ON a.id = t.\(database.quotedIdentifier(accountColumn))"
                openAccountPredicate = "AND (a.closed = 0 OR a.closed IS NULL)"
            }
        }
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT t.id, \(database.normalizedDateExpression("t.date")) AS date, t.category,
                       \(resolvedPayee) AS payee_id
                FROM transactions t
                \(mappingJoin)
                \(accountJoin)
                JOIN payees p ON p.id = \(resolvedPayee)
                WHERE \(database.predicateForLiveRows(columns: transactionColumns, tableAlias: "t"))
                  AND \(database.normalizedDateExpression("t.date")) >= ?
                  AND \(database.normalizedDateExpression("t.date")) <= ?
                  AND \(resolvedPayee) IN (\(payeePlaceholders))
                  AND p.learn_categories = 1
                  \(openAccountPredicate)
                  \(parentPredicate)
                ORDER BY \(database.normalizedDateExpression("t.date")) DESC
                """,
            arguments: StatementArguments([lowerBound, upperBound] + Array(changedPayeeIDs))
        )
        let changedIDSet = changedTransactionIDs
        let grouped = Dictionary(grouping: rows) { $0["payee_id"] as String? ?? "" }
        let ruleColumns = try database.columnSet(for: "rules", db: db)
        var messages: [ActualSyncDecodedMessage] = []

        for (payeeID, allRows) in grouped where !payeeID.isEmpty {
            let latest = Array(allRows.prefix(5))
            guard latest.contains(where: { row in
                (row["id"] as String?).map(changedIDSet.contains) == true
            }) else { continue }
            let categories = latest.compactMap { $0["category"] as String? }
            let counts = Dictionary(grouping: categories, by: { $0 }).mapValues(\.count)
            guard let categoryID = categories.first(where: { counts[$0, default: 0] >= 3 }) else { continue }
            let setters = rules.filter { rule in
                guard let draft = rule.draft,
                      draft.conditions.count == 1,
                      let condition = draft.conditions.first,
                      ["payee", "description"].contains(condition.field), condition.operation == "is",
                      condition.value == .string(payeeID),
                      let action = draft.actions.first,
                      action.operation == "set", action.field == "category" else { return false }
                return true
            }
            if setters.isEmpty {
                let newDraft = RuleDraft(
                    stage: .normal,
                    conditionsJoin: .and,
                    conditions: [RuleCondition(field: "description", operation: "is", value: .string(payeeID))],
                    actions: [RuleAction(operation: "set", field: "category", value: .string(categoryID))]
                )
                messages += try RuleSQL.ruleMessages(
                    ruleID: UUID().uuidString,
                    draft: newDraft,
                    columns: ruleColumns,
                    builder: &builder
                )
            } else {
                for setter in setters {
                    guard var updated = setter.draft else { continue }
                    if updated.actions[0].value == .string(categoryID) { continue }
                    updated.actions[0].value = .string(categoryID)
                    messages += try RuleSQL.ruleMessages(
                        ruleID: setter.id,
                        draft: updated,
                        columns: ruleColumns,
                        builder: &builder
                    )
                }
            }
        }
        return messages
    }

    private static func globalCategoryLearningEnabled(in database: isolated BudgetDatabase, db: Database) throws -> Bool {
        try SyncedPreferences.value(.learnCategories, in: database, db: db) != "false"
    }

    /// Payee category learning reads 180 days before the oldest changed
    /// transaction and 180 days after today (`updateCategoryLearning`,
    /// transaction-rules.ts). Both ends are day arithmetic and today is the
    /// local day, as `currentDay()`. An unreadable oldest day counts as the epoch.
    static func categoryLearningWindow(
        oldestDate: String,
        now: Date = Date(),
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> (lower: String, upper: String) {
        let epoch = "1970-01-01"
        let oldest = ActualDateOnly.shiftedDayID(oldestDate, byDays: 0) == nil ? epoch : oldestDate
        let today = ActualDateOnly.today(now: now, timeZone: timeZone)
        return (
            ActualDateOnly.shiftedDayID(oldest, byDays: -180) ?? oldest,
            ActualDateOnly.shiftedDayID(today, byDays: 180) ?? today
        )
    }

    private static func normalizedDateString(_ value: DatabaseValueConvertible?) -> String? {
        if let string = value as? String { return String(string.prefix(10)) }
        if let int = value as? Int { return PackedDate.paddedISO(int) }
        if let int = value as? Int64 {
            return normalizedDateString(Int(int))
        }
        return nil
    }
}
