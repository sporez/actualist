import Foundation
import GRDB

private struct CompiledTransactionQuery {
    let split: TransactionSplitQueryExpressions
    let joins: TransactionReadJoins
    let normalizedDate: String
    let conditions: [String]
    let arguments: [DatabaseValueConvertible]
    let usesGroupedParentSelection: Bool

    var whereSQL: String {
        conditions.joined(separator: " AND ")
    }
}

private struct TransactionQuerySelection {
    let page: TransactionQuerySQL.TransactionQueryPage
    let contributingTransactions: [ActualTransaction]
}

enum TransactionQuerySQL {
    struct TransactionQueryPage: Sendable {
        let transactions: [ActualTransaction]
        let reachedEnd: Bool
        let nextOffset: Int
        let totalMatchCount: Int
        let querySignature: TransactionQuerySignature
        let matchingTransactionIDs: Set<String>
        let contributingTransactionIDs: Set<String>
        let attachedContextTransactionIDs: Set<String>
    }

    static func fetchTransactionQueryPage(
        scope: TransactionQueryScope,
        query: TransactionFeedQuery,
        limit: Int? = nil,
        offset: Int = 0,
        in database: isolated BudgetDatabase
    ) throws -> TransactionQueryPage {
        try database.queue.read { db in
            try transactionQuerySelection(
                scope: scope,
                query: query,
                limit: limit,
                offset: offset,
                in: database,
                db: db
            ).page
        }
    }

    /// The `ids` that `query`'s status and conditions keep off the Spending list, by the same rules that
    /// choose its rows. A split family is on the list when any part of it matches. A search does not
    /// count, and neither does an ID without a live transaction: no filter hides that one.
    static func transactionIDs(
        _ ids: Set<String>,
        hiddenBy query: TransactionFeedQuery,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> Set<String> {
        let filters = query.replacingText(nil)
        guard !ids.isEmpty, filters != .all, try database.tableExists("transactions", db: db) else { return [] }
        let whole = try compileTransactionQuery(scope: .spending, query: .all, in: database, db: db)
        let live = try Row.fetchAll(
            db,
            sql: "SELECT id, group_id FROM (\(matchedTransactionRowsSQL(whole))) WHERE id IN (\(placeholders(ids.count)))",
            arguments: StatementArguments(whole.arguments + Array(ids))
        )
        let groupByID = Dictionary(live.map { ($0[0] as String, $0[1] as String) }, uniquingKeysWith: { first, _ in first })
        guard !groupByID.isEmpty else { return [] }

        let filtered = try compileTransactionQuery(scope: .spending, query: filters, in: database, db: db)
        var matched = matchedTransactionRowsSQL(filtered)
        if filtered.usesGroupedParentSelection { matched += " AND \(filtered.split.splitModePredicate(.none))" }
        let groups = Set(groupByID.values)
        let shown = Set(try String.fetchAll(
            db,
            sql: "SELECT DISTINCT group_id FROM (\(matched)) WHERE group_id IN (\(placeholders(groups.count)))",
            arguments: StatementArguments(filtered.arguments + Array(groups))
        ))
        return Set(groupByID.filter { !shown.contains($0.value) }.keys)
    }

    private static func placeholders(_ count: Int) -> String {
        Array(repeating: "?", count: count).joined(separator: ", ")
    }

    struct AccountTransactionQueryPage: Sendable {
        let page: TransactionQueryPage
        /// Live inline balance of the account, from the same read as `page`.
        let balance: Int?
        /// Actual's running-balance setting (`RunningBalancePreference`); nil when preferences are unavailable.
        let runningBalanceSetting: Bool?
    }

    /// The account's page, balance and running-balance setting from one read,
    /// so running balances start from the number the header shows.
    static func fetchAccountTransactionQueryPage(
        accountID: String,
        query: TransactionFeedQuery,
        limit: Int? = nil,
        offset: Int = 0,
        in database: isolated BudgetDatabase
    ) throws -> AccountTransactionQueryPage {
        try database.queue.read { db in
            let page = try transactionQuerySelection(
                scope: .account(accountID),
                query: query,
                limit: limit,
                offset: offset,
                in: database,
                db: db
            ).page
            let setting: Bool? = switch try SyncedPreferences.availability(in: database, db: db) {
            case .unavailable: nil
            case .available:
                RunningBalancePreference.isShown(RunningBalancePreference.values(
                    try SyncedPreferences.values(RunningBalancePreference.keys(accountID: accountID), in: database, db: db),
                    accountID: accountID
                ))
            }
            return AccountTransactionQueryPage(
                page: page,
                balance: try AccountSQL.accountBalance(accountID: accountID, in: database, db: db),
                runningBalanceSetting: setting
            )
        }
    }

    static func fetchTransactionDrilldown(
        _ request: TransactionDrilldownRequest,
        in database: isolated BudgetDatabase
    ) throws -> TransactionDrilldownResult {
        try database.queue.read { db in
            try transactionDrilldown(request, in: database, db: db)
        }
    }

    static func transactionDrilldown(
        _ request: TransactionDrilldownRequest,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> TransactionDrilldownResult {
        let selection = try transactionQuerySelection(
            scope: request.scope,
            query: request.query,
            limit: nil,
            offset: 0,
            in: database,
            db: db
        )
        return TransactionDrilldownResult(
            querySignature: request.query.signature,
            displayTransactions: selection.page.transactions,
            matchingTransactionIDs: selection.page.matchingTransactionIDs,
            contributingTransactions: selection.contributingTransactions,
            attachedContextTransactionIDs: selection.page.attachedContextTransactionIDs,
            totalMatchCount: selection.page.totalMatchCount
        )
    }

    /// Actual's CSV query reads all physical split rows, even when a child's parent is gone.
    static func withTransactionExportSnapshot<T>(
        accountID: String,
        query: TransactionFeedQuery,
        in database: isolated BudgetDatabase,
        project: (Database, [ActualTransaction]) throws -> T
    ) throws -> T {
        try database.queue.read { db in
            guard try database.tableExists("transactions", db: db) else { return try project(db, []) }
            let compiled = try compileTransactionQuery(
                scope: .account(accountID), query: query, includeOrphanChildren: true, in: database, db: db
            )
            let selection = TransactionReadSQL.transactionReadSelectList(
                split: compiled.split, joins: compiled.joins, normalizedDate: compiled.normalizedDate
            )
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT \(selection)
                    FROM transactions t
                    \(compiled.joins.sql)
                    \(compiled.split.parentJoin())
                    WHERE \(compiled.whereSQL)
                    ORDER BY \(compiled.split.defaultOrder(normalizedDate: compiled.normalizedDate))
                    """,
                arguments: StatementArguments(compiled.arguments)
            )
            return try project(db, rows.map(TransactionReadSQL.mapTransactionRow))
        }
    }

    private static func transactionQuerySelection(
        scope: TransactionQueryScope,
        query: TransactionFeedQuery,
        limit: Int?,
        offset: Int,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> TransactionQuerySelection {
        guard try database.tableExists("transactions", db: db) else {
            return emptyTransactionQuerySelection(
                query: query,
                offset: max(0, offset),
                totalMatchCount: 0
            )
        }

        let compiled = try compileTransactionQuery(scope: scope, query: query, in: database, db: db)
        if query.text == nil {
            return try groupedTransactionQuerySelection(
                query: query,
                compiled: compiled,
                limit: limit,
                offset: offset,
                db: db
            )
        }
        return try flatTransactionQuerySelection(
            query: query,
            compiled: compiled,
            limit: limit,
            offset: offset,
            db: db
        )
    }

    private static func compileTransactionQuery(
        scope: TransactionQueryScope,
        query: TransactionFeedQuery,
        includeOrphanChildren: Bool = false,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> CompiledTransactionQuery {
        let columns = try database.columnSet(for: "transactions", db: db)
        let split = TransactionSplitQueryExpressions(columns: columns)
        let normalizedDate = database.normalizedDateExpression(split.qualifiedDate)
        var joins = try TransactionReadJoins.resolve(
            split: split,
            transactionColumns: columns,
            includeNames: true,
            in: database,
            db: db
        )
        var conditions = includeOrphanChildren
            ? [split.liveRowPredicate, split.internalViewPredicate]
            : [split.liveEffectivePredicate()]
        var arguments: [DatabaseValueConvertible] = []

        if case .account(let accountID) = scope {
            conditions.append("\(split.qualifiedAccount) = ?")
            arguments.append(accountID)
        }

        if query.status == .uncategorized {
            let context = try TransactionReadSQL.uncategorizedReadContext(in: database, db: db)
            joins = context.joins
            conditions = context.conditions
            if case .account(let accountID) = scope {
                conditions.append("\(split.qualifiedAccount) = ?")
                arguments = [accountID]
            }
            conditions.append(split.splitModePredicate(.inline))
        } else if let status = TransactionReadSQL.statusFilterPredicate(query.status, split: split) {
            conditions.append(status)
        }

        if !query.conditions.isEmpty {
            var conditionArguments: [DatabaseValueConvertible] = []
            var predicates: [String] = []
            for condition in query.conditions {
                predicates.append(try TransactionConditionSQL.predicate(
                    condition,
                    split: split,
                    joins: joins,
                    normalizedDate: normalizedDate,
                    arguments: &conditionArguments,
                    in: database,
                    db: db
                ))
            }
            let join = query.conditionsJoin == .and ? " AND " : " OR "
            conditions.append("(\(predicates.joined(separator: join)))")
            arguments.append(contentsOf: conditionArguments)
        }

        if let text = query.text {
            conditions.append(TransactionReadSQL.transactionSearchPredicate(split: split, joins: joins))
            let like = "%\(TransactionReadSQL.escapeLikePattern(text))%"
            arguments.append(contentsOf: Array(repeating: like, count: 4))
        }

        let hasOnlyParentSafeConditions = query.conditions.allSatisfy(TransactionConditionSQL.isParentSafe)
        let usesGroupedParentSelection = query.text == nil
            && query.status == .all
            && hasOnlyParentSafeConditions
        return CompiledTransactionQuery(
            split: split,
            joins: joins,
            normalizedDate: normalizedDate,
            conditions: conditions,
            arguments: arguments,
            usesGroupedParentSelection: usesGroupedParentSelection
        )
    }

    private static func groupedTransactionQuerySelection(
        query: TransactionFeedQuery,
        compiled: CompiledTransactionQuery,
        limit: Int?,
        offset: Int,
        db: Database
    ) throws -> TransactionQuerySelection {
        let rowOffset = max(0, offset)
        let rowLimit = limit.map { max(1, $0) }
        let totalMatchCount: Int
        let fetchedGroupIDs: [String]

        if compiled.usesGroupedParentSelection {
            var rootConditions = compiled.conditions
            rootConditions.append(compiled.split.splitModePredicate(.none))
            let rootWhere = rootConditions.joined(separator: " AND ")
            totalMatchCount = try Int.fetchOne(
                db,
                sql: """
                    SELECT COUNT(*)
                    FROM transactions t
                    \(compiled.joins.sql)
                    \(compiled.split.parentJoin())
                    WHERE \(rootWhere)
                    """,
                arguments: StatementArguments(compiled.arguments)
            ) ?? 0
            var pageArguments = compiled.arguments
            let limitSQL = transactionQueryLimitSQL(
                limit: rowLimit,
                offset: rowOffset,
                arguments: &pageArguments
            )
            fetchedGroupIDs = try String.fetchAll(
                db,
                sql: """
                    SELECT t.id
                    FROM transactions t
                    \(compiled.joins.sql)
                    \(compiled.split.parentJoin())
                    WHERE \(rootWhere)
                    ORDER BY \(compiled.split.defaultOrder(normalizedDate: compiled.normalizedDate))
                    \(limitSQL)
                    """,
                arguments: StatementArguments(pageArguments)
            )
        } else {
            let matchedRows = matchedTransactionRowsSQL(compiled)
            totalMatchCount = try Int.fetchOne(
                db,
                sql: "SELECT COUNT(DISTINCT group_id) FROM (\(matchedRows)) matched",
                arguments: StatementArguments(compiled.arguments)
            ) ?? 0
            var pageArguments = compiled.arguments
            let limitSQL = transactionQueryLimitSQL(
                limit: rowLimit,
                offset: rowOffset,
                arguments: &pageArguments
            )
            fetchedGroupIDs = try String.fetchAll(
                db,
                sql: """
                    SELECT groups.group_id
                    FROM (SELECT DISTINCT group_id FROM (\(matchedRows)) matched) groups
                    JOIN transactions t ON t.id = groups.group_id
                    ORDER BY \(compiled.split.defaultOrder(normalizedDate: compiled.normalizedDate))
                    \(limitSQL)
                    """,
                arguments: StatementArguments(pageArguments)
            )
        }

        let reachedEnd = rowLimit.map { fetchedGroupIDs.count <= $0 } ?? true
        let groupIDs = rowLimit.map { Array(fetchedGroupIDs.prefix($0)) } ?? fetchedGroupIDs
        guard !groupIDs.isEmpty else {
            return emptyTransactionQuerySelection(
                query: query,
                offset: rowOffset,
                totalMatchCount: totalMatchCount
            )
        }

        let assembled = try TransactionReadSQL.assembledTransactions(
            forGroupIDs: groupIDs,
            split: compiled.split,
            joins: compiled.joins,
            normalizedDate: compiled.normalizedDate,
            db: db
        )
        let displayed = TransactionGroupedOrdering.transactions(assembled, orderedByGroupIDs: groupIDs)
        let physical = physicalTransactions(in: displayed)
        let displayedIDs = Set(physical.compactMap(\.id))
        let matchingIDs: Set<String>
        if compiled.usesGroupedParentSelection {
            matchingIDs = displayedIDs
        } else {
            matchingIDs = try matchingTransactionIDs(
                compiled: compiled,
                groupIDs: groupIDs,
                db: db
            )
        }
        return makeTransactionQuerySelection(
            query: query,
            transactions: displayed,
            physicalTransactions: physical,
            matchingIDs: matchingIDs,
            reachedEnd: reachedEnd,
            nextOffset: rowOffset + groupIDs.count,
            totalMatchCount: totalMatchCount
        )
    }

    private static func flatTransactionQuerySelection(
        query: TransactionFeedQuery,
        compiled: CompiledTransactionQuery,
        limit: Int?,
        offset: Int,
        db: Database
    ) throws -> TransactionQuerySelection {
        let rowOffset = max(0, offset)
        let rowLimit = limit.map { max(1, $0) }
        let totalMatchCount = try Int.fetchOne(
            db,
            sql: """
                SELECT COUNT(*)
                FROM transactions t
                \(compiled.joins.sql)
                \(compiled.split.parentJoin())
                WHERE \(compiled.whereSQL)
                """,
            arguments: StatementArguments(compiled.arguments)
        ) ?? 0
        var pageArguments = compiled.arguments
        let limitSQL = transactionQueryLimitSQL(
            limit: rowLimit,
            offset: rowOffset,
            arguments: &pageArguments
        )
        let fetchedIDs = try String.fetchAll(
            db,
            sql: """
                SELECT t.id
                FROM transactions t
                \(compiled.joins.sql)
                \(compiled.split.parentJoin())
                WHERE \(compiled.whereSQL)
                ORDER BY \(compiled.split.defaultOrder(normalizedDate: compiled.normalizedDate))
                \(limitSQL)
                """,
            arguments: StatementArguments(pageArguments)
        )
        let reachedEnd = rowLimit.map { fetchedIDs.count <= $0 } ?? true
        let matchingIDs = rowLimit.map { Array(fetchedIDs.prefix($0)) } ?? fetchedIDs
        guard !matchingIDs.isEmpty else {
            return emptyTransactionQuerySelection(
                query: query,
                offset: rowOffset,
                totalMatchCount: totalMatchCount
            )
        }

        let mapped = try transactions(
            forIDs: matchingIDs,
            compiled: compiled,
            db: db
        )
        let displayed = try TransactionReadSQL.transactionsByAttachingSplitFamilies(
            mapped,
            split: compiled.split,
            joins: compiled.joins,
            normalizedDate: compiled.normalizedDate,
            db: db
        )
        let physical = physicalTransactions(in: displayed)
        return makeTransactionQuerySelection(
            query: query,
            transactions: displayed,
            physicalTransactions: physical,
            matchingIDs: Set(matchingIDs),
            reachedEnd: reachedEnd,
            nextOffset: rowOffset + matchingIDs.count,
            totalMatchCount: totalMatchCount
        )
    }

    private static func matchedTransactionRowsSQL(_ compiled: CompiledTransactionQuery) -> String {
        """
        SELECT t.id AS id, IFNULL(\(compiled.split.effectiveParentID), t.id) AS group_id
        FROM transactions t
        \(compiled.joins.sql)
        \(compiled.split.parentJoin())
        WHERE \(compiled.whereSQL)
        """
    }

    private static func matchingTransactionIDs(
        compiled: CompiledTransactionQuery,
        groupIDs: [String],
        db: Database
    ) throws -> Set<String> {
        let placeholders = Array(repeating: "?", count: groupIDs.count).joined(separator: ", ")
        var arguments = compiled.arguments
        arguments.append(contentsOf: groupIDs.map { $0 as DatabaseValueConvertible })
        let ids = try String.fetchAll(
            db,
            sql: """
                SELECT matched.id
                FROM (\(matchedTransactionRowsSQL(compiled))) matched
                WHERE matched.group_id IN (\(placeholders))
                """,
            arguments: StatementArguments(arguments)
        )
        return Set(ids)
    }

    private static func transactions(
        forIDs ids: [String],
        compiled: CompiledTransactionQuery,
        db: Database
    ) throws -> [ActualTransaction] {
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ", ")
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT \(TransactionReadSQL.transactionReadSelectList(
                    split: compiled.split,
                    joins: compiled.joins,
                    normalizedDate: compiled.normalizedDate
                ))
                FROM transactions t
                \(compiled.joins.sql)
                \(compiled.split.parentJoin())
                WHERE \(compiled.split.liveEffectivePredicate())
                  AND t.id IN (\(placeholders))
                """,
            arguments: StatementArguments(ids.map { $0 as DatabaseValueConvertible })
        )
        let byID = Dictionary(uniqueKeysWithValues: rows.map(TransactionReadSQL.mapTransactionRow).compactMap { transaction in
            transaction.id.map { ($0, transaction) }
        })
        return ids.compactMap { byID[$0] }
    }

    private static func makeTransactionQuerySelection(
        query: TransactionFeedQuery,
        transactions: [ActualTransaction],
        physicalTransactions: [ActualTransaction],
        matchingIDs: Set<String>,
        reachedEnd: Bool,
        nextOffset: Int,
        totalMatchCount: Int
    ) -> TransactionQuerySelection {
        let contributing = physicalTransactions.filter { transaction in
            guard let id = transaction.id else { return false }
            return !transaction.isParent && matchingIDs.contains(id)
        }
        let contributingIDs = Set(contributing.compactMap(\.id))
        let displayedIDs = Set(physicalTransactions.compactMap(\.id))
        let page = TransactionQueryPage(
            transactions: transactions,
            reachedEnd: reachedEnd,
            nextOffset: nextOffset,
            totalMatchCount: totalMatchCount,
            querySignature: query.signature,
            matchingTransactionIDs: matchingIDs,
            contributingTransactionIDs: contributingIDs,
            attachedContextTransactionIDs: displayedIDs.subtracting(matchingIDs)
        )
        return TransactionQuerySelection(page: page, contributingTransactions: contributing)
    }

    private static func emptyTransactionQuerySelection(
        query: TransactionFeedQuery,
        offset: Int,
        totalMatchCount: Int
    ) -> TransactionQuerySelection {
        let page = TransactionQueryPage(
            transactions: [],
            reachedEnd: true,
            nextOffset: offset,
            totalMatchCount: totalMatchCount,
            querySignature: query.signature,
            matchingTransactionIDs: [],
            contributingTransactionIDs: [],
            attachedContextTransactionIDs: []
        )
        return TransactionQuerySelection(page: page, contributingTransactions: [])
    }

    private static func physicalTransactions(in transactions: [ActualTransaction]) -> [ActualTransaction] {
        var seenIDs = Set<String>()
        var ordered: [ActualTransaction] = []
        for transaction in transactions.flatMap({ [$0] + $0.subtransactions }) {
            if let id = transaction.id, !seenIDs.insert(id).inserted {
                continue
            }
            ordered.append(transaction)
        }
        return ordered
    }

    private static func transactionQueryLimitSQL(
        limit: Int?,
        offset: Int,
        arguments: inout [DatabaseValueConvertible]
    ) -> String {
        guard let limit else { return "" }
        arguments.append(limit + 1)
        arguments.append(offset)
        return "LIMIT ? OFFSET ?"
    }
}
