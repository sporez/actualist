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
              try database.tableExists("accounts", db: db),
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
        let rows = try historyRows(
            payeeIDs: changedPayeeIDs,
            window: categoryLearningWindow(oldestDate: oldestDate),
            transactionColumns: transactionColumns,
            in: database,
            db: db
        )
        let grouped = Dictionary(grouping: rows) { $0["payee_id"] as String? ?? "" }
        let ruleColumns = try database.columnSet(for: "rules", db: db)
        var messages: [ActualSyncDecodedMessage] = []

        for (payeeID, allRows) in grouped where !payeeID.isEmpty {
            let latest = Array(allRows.prefix(5))
            guard latest.contains(where: { row in
                (row["id"] as String?).map(changedTransactionIDs.contains) == true
            }) else { continue }
            guard let categoryID = probableCategory(in: latest.map { $0["category"] as String? }) else { continue }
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
                var newDraft = RuleDraft.categoryRule(payeeID: payeeID)
                newDraft.actions[0].value = .string(categoryID)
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

    /// The payees' transactions inside the window, as Actual's `updateCategoryRules`
    /// reads them from `v_transactions`: live rows that are not split parents,
    /// with the mapped payee and category (NULL once deleted), in a live open
    /// account, for payees that learn. Rows come in the view's order.
    private static func historyRows(
        payeeIDs: Set<String>,
        window: (lower: String, upper: String),
        transactionColumns: Set<String>,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> [Row] {
        let split = TransactionSplitQueryExpressions(columns: transactionColumns)
        let joins = try TransactionReadJoins.resolve(
            split: split,
            transactionColumns: transactionColumns,
            includeNames: false,
            in: database,
            db: db
        )
        let accountColumns = try database.columnSet(for: "accounts", db: db)
        // A schema without `closed` has no closed accounts to leave out.
        let openAccountPredicate = accountColumns.contains("closed") ? "AND a.closed = 0" : ""
        let normalizedDate = database.normalizedDateExpression(split.qualifiedDate)
        let placeholders = Array(repeating: "?", count: payeeIDs.count).joined(separator: ",")
        return try Row.fetchAll(
            db,
            sql: """
                SELECT t.id, \(split.effectiveCategory(category: joins.liveCategory)) AS category,
                       \(joins.livePayee) AS payee_id
                FROM transactions t
                \(joins.sql)
                \(split.parentJoin())
                JOIN accounts a ON a.id = \(split.qualifiedAccount)
                  AND \(database.predicateForLiveRows(columns: accountColumns, tableAlias: "a"))
                WHERE \(split.liveInlinePredicate())
                  AND \(normalizedDate) >= ?
                  AND \(normalizedDate) <= ?
                  AND \(joins.livePayee) IN (\(placeholders))
                  AND \(TransactionReadJoins.payeeAlias).learn_categories = 1
                  \(openAccountPredicate)
                ORDER BY \(split.defaultOrder(normalizedDate: normalizedDate))
                """,
            arguments: StatementArguments([window.lower, window.upper] + Array(payeeIDs))
        )
    }

    /// Actual's `getProbableCategory` over a payee's latest categories, newest
    /// first. The newest row seeds the winner and only a strictly higher count
    /// replaces it; the winner needs three. An uncategorized newest row seeds
    /// no count for a later one to exceed, so nothing is learned however many
    /// older rows agree.
    static func probableCategory(in newestFirst: [String?]) -> String? {
        var scores: [String: Int] = [:]
        for case let category? in newestFirst where !category.isEmpty {
            scores[category, default: 0] += 1
        }
        guard let newest = newestFirst.first else { return nil }
        var winner = (category: newest, score: newest.flatMap { scores[$0] })
        for category in newestFirst.dropFirst() {
            if let score = category.flatMap({ scores[$0] }), let best = winner.score, score > best {
                winner = (category, score)
            }
        }
        guard let score = winner.score, score >= 3 else { return nil }
        return winner.category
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
