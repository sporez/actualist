import Foundation
import GRDB

/// A payee a gesture decided to create by name before its write transaction.
struct PendingPayeeCreation: Sendable {
    let payeeID: String
    let name: String
    let messages: [ActualSyncDecodedMessage]

    /// Nil when nothing is created: an existing payee was resolved, or no name was typed.
    init?(payeeID: String?, name: String?, messages: [ActualSyncDecodedMessage]) {
        guard !messages.isEmpty, let payeeID, let name else { return nil }
        self.payeeID = payeeID
        self.name = name
        self.messages = messages
    }
}

/// The payee a gesture settled on at commit time.
struct SettledPayee: Sendable {
    let payeeID: String?
    /// Creation messages to commit; empty when another writer created the name first.
    let creationMessages: [ActualSyncDecodedMessage]
    /// The id to record as created by this gesture, if it still creates one.
    let createdPayeeID: String?
}

enum PayeeSQL {
    static func fetchPayees(orderedForPicker: Bool = true, in database: isolated BudgetDatabase) throws -> [ActualPayee] {
        try database.queue.read { db in
            guard try database.tableExists("payees", db: db) else {
                return []
            }

            let columns = try database.columnSet(for: "payees", db: db)
            let category = database.column("category", fallback: "NULL", columns: columns)
            let transferAccount = AccountColumns.transferPayee(in: columns) ?? "NULL"
            let favorite = database.column("favorite", fallback: "0", columns: columns)
            let sql = """
                SELECT id, name, \(category) AS category, \(transferAccount) AS transfer_acct,
                       \(favorite) AS favorite
                FROM payees
                WHERE \(database.predicateForLiveRows(columns: columns))
                """
            let payees = try Row.fetchAll(db, sql: sql).map { row in
                (
                    payee: ActualPayee(
                    id: row["id"],
                    name: row["name"] ?? "",
                    category: row["category"],
                    transferAccount: row["transfer_acct"]
                    ),
                    favorite: SQLiteValueCoercion.lenientBool(row["favorite"])
                )
            }
            guard orderedForPicker else { return payees.map(\.payee) }
            let recentRanks = try recentCommonPayeeRanks(payeeColumns: columns, in: database, db: db)
            return payees.sorted { lhs, rhs in
                if lhs.payee.transferAccount != nil || rhs.payee.transferAccount != nil {
                    if (lhs.payee.transferAccount != nil) != (rhs.payee.transferAccount != nil) {
                        return lhs.payee.transferAccount == nil
                    }
                }
                if lhs.favorite != rhs.favorite {
                    return lhs.favorite
                }
                let lhsRank = lhs.payee.id.flatMap { recentRanks[$0] }
                let rhsRank = rhs.payee.id.flatMap { recentRanks[$0] }
                if lhsRank != rhsRank {
                    if let lhsRank, let rhsRank { return lhsRank < rhsRank }
                    return lhsRank != nil
                }
                return lhs.payee.name.localizedCaseInsensitiveCompare(rhs.payee.name) == .orderedAscending
            }
            .map(\.payee)
        }
    }

    /// Common payees count transactions after 12 weeks (84 days) before the
    /// local day (`getCommonPayees`, db/index.ts).
    static func recentPayeeCutoff(now: Date = Date(), timeZone: TimeZone = .autoupdatingCurrent) -> String {
        let today = ActualDateOnly.today(now: now, timeZone: timeZone)
        return ActualDateOnly.shiftedDayID(today, byDays: -84) ?? today
    }

    private static func recentCommonPayeeRanks(
        payeeColumns: Set<String>,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> [String: Int] {
        guard try database.tableExists("transactions", db: db) else { return [:] }
        let transactionColumns = try database.columnSet(for: "transactions", db: db)
        guard transactionColumns.contains("date"),
              let payeeColumn = TransactionRowColumns.payee(in: transactionColumns) else {
            return [:]
        }
        let rawPayee = "t.\(database.quotedIdentifier(payeeColumn))"
        var resolvedPayee = rawPayee
        var mappingJoin = ""
        if let mapping = try usablePayeeMappingColumns(in: database, db: db) {
            mappingJoin = "LEFT JOIN payee_mapping pm ON pm.id = \(rawPayee)"
            resolvedPayee = "COALESCE(pm.\(database.quotedIdentifier(mapping.target)), \(rawPayee))"
        }
        let liveTransactions = database.predicateForLiveRows(columns: transactionColumns, tableAlias: "t")
        let livePayee = database.predicateForLiveRows(columns: payeeColumns, tableAlias: "p")
        let transferAccount = AccountColumns.transferPayee(in: payeeColumns).map { "p.\($0)" } ?? "NULL"
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT p.id AS payee_id, COUNT(*) AS usage_count
                FROM transactions t
                \(mappingJoin)
                JOIN payees p ON p.id = \(resolvedPayee) AND \(livePayee)
                WHERE \(liveTransactions)
                  AND \(database.normalizedDateExpression("t.\(database.quotedIdentifier("date"))")) > ?
                  AND LENGTH(p.name) > 0
                GROUP BY p.id
                ORDER BY usage_count DESC, \(transferAccount) IS NULL DESC, p.name COLLATE NOCASE, p.id
                LIMIT 10
                """,
            arguments: [Self.recentPayeeCutoff()]
        )
        return Dictionary(uniqueKeysWithValues: rows.enumerated().compactMap { index, row in
            guard let id = row["payee_id"] as String? else { return nil }
            return (id, index)
        })
    }

    /// Concurrency 5.2b (audit CA-12): two gestures that each decided to create
    /// the same new payee name must not both create it. Runs inside the write
    /// transaction; when a live non-transfer payee with that name now exists,
    /// the gesture uses it and drops its own creation messages.
    static func settlePayeeCreation(
        resolvedPayeeID: String?,
        creation: PendingPayeeCreation?,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> SettledPayee {
        guard let creation else {
            return SettledPayee(payeeID: resolvedPayeeID, creationMessages: [], createdPayeeID: nil)
        }
        if let existingID = try liveTransferlessPayeeID(named: creation.name, in: database, db: db) {
            return SettledPayee(payeeID: existingID, creationMessages: [], createdPayeeID: nil)
        }
        return SettledPayee(
            payeeID: creation.payeeID,
            creationMessages: creation.messages,
            createdPayeeID: creation.payeeID
        )
    }

    private static func liveTransferlessPayeeID(named name: String, in database: isolated BudgetDatabase, db: Database) throws -> String? {
        guard try database.tableExists("payees", db: db) else { return nil }
        let columns = try database.columnSet(for: "payees", db: db)
        let transfer = AccountColumns.transferPayee(in: columns) ?? "NULL"
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT id, name, \(transfer) AS transfer_acct FROM payees
                WHERE \(database.predicateForLiveRows(columns: columns))
                """
        )
        for row in rows {
            guard (row["transfer_acct"] as String?) == nil,
                  let id = row["id"] as String?, !id.isEmpty,
                  let existingName = row["name"] as String?,
                  existingName.caseInsensitiveCompare(name) == .orderedSame else { continue }
            return id
        }
        return nil
    }

    /// Re-points a transaction's payee after `settlePayeeCreation` picked an
    /// existing payee instead of the one the messages were built for.
    static func retargetingPayee(
        _ messages: [ActualSyncDecodedMessage],
        from builtFor: String,
        to settled: String
    ) -> [ActualSyncDecodedMessage] {
        guard builtFor != settled else { return messages }
        return messages.map { message in
            guard message.dataset == "transactions",
                  message.column == "description",
                  message.serializedValue == "S:\(builtFor)" else { return message }
            return ActualSyncDecodedMessage(
                timestamp: message.timestamp,
                dataset: message.dataset,
                row: message.row,
                column: message.column,
                serializedValue: "S:\(settled)"
            )
        }
    }

    /// Every payee Actual's screens are given, by id, with the name each
    /// carries (`PayeeDisplayName.resolve`). Deleted payees and transfers to a
    /// deleted or missing account are absent.
    static func listedPayeeNames(in database: isolated BudgetDatabase) throws -> [String: String] {
        try database.queue.read { db in try listedPayeeNames(in: database, db: db) }
    }

    static func listedPayeeNames(
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> [String: String] {
        guard try database.tableExists("payees", db: db) else { return [:] }
        let columns = try database.columnSet(for: "payees", db: db)
        guard columns.contains("id"), columns.contains("name") else { return [:] }
        let transfer = AccountColumns.transferPayee(in: columns) ?? "NULL"
        let accountNames = try EntityNameMapSQL.names(table: "accounts", liveOnly: true, in: database, db: db)
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT id, name, \(transfer) AS linked_account FROM payees
                WHERE \(database.predicateForLiveRows(columns: columns))
                """
        )
        var names: [String: String] = [:]
        for row in rows {
            guard let id = row["id"] as String? else { continue }
            let transferAccountID = row["linked_account"] as String?
            names[id] = PayeeDisplayName.resolve(
                storedName: row["name"] ?? "",
                isTransfer: transferAccountID != nil,
                liveAccountName: transferAccountID.flatMap { accountNames[$0] }
            )
        }
        return names
    }

    /// Display names for review rows, read in the review's own transaction.
    /// Follows the feed: a merged payee resolves through `payee_mapping`. A
    /// missing entry (an unlisted or nameless payee) means the caller keeps
    /// its generic row title.
    static func reviewPayeeNames(
        payeeIDs: some Sequence<String?>,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> [String: String] {
        let ids = Set(payeeIDs.compactMap { $0 }.filter { !$0.isEmpty })
        guard !ids.isEmpty else { return [:] }
        let listed = try listedPayeeNames(in: database, db: db)
        let targets = try payeeMappingTargets(in: database, db: db)
        var names: [String: String] = [:]
        for id in ids {
            guard let name = listed[targets[id] ?? id], !name.isEmpty else { continue }
            names[id] = name
        }
        return names
    }

    /// The `payee_mapping` id and target columns, or nil when the budget has no
    /// usable mapping table.
    static func usablePayeeMappingColumns(
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> (id: String, target: String)? {
        guard try database.tableExists("payee_mapping", db: db) else { return nil }
        let columns = try database.columnSet(for: "payee_mapping", db: db)
        guard columns.contains("id"), let target = PayeeMappingColumns.target(in: columns) else { return nil }
        return ("id", target)
    }

    /// Every mapping row that has both ids, in table order.
    static func payeeMappingRows(
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> [(id: String, target: String)] {
        guard let mapping = try usablePayeeMappingColumns(in: database, db: db) else { return [] }
        let rows = try Row.fetchAll(
            db,
            sql: """
                SELECT \(database.quotedIdentifier(mapping.id)) AS id,
                       \(database.quotedIdentifier(mapping.target)) AS target_id
                FROM payee_mapping
                """
        )
        return rows.compactMap { row in
            guard let id = row["id"] as String?, let target = row["target_id"] as String? else { return nil }
            return (id, target)
        }
    }

    /// Merged payee id → the payee it resolves to.
    static func payeeMappingTargets(in database: isolated BudgetDatabase, db: Database) throws -> [String: String] {
        Dictionary(uniqueKeysWithValues: try payeeMappingRows(in: database, db: db).map { ($0.id, $0.target) })
    }
}
