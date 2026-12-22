import GRDB

/// Forced close uses the public transaction view, including split parents.
/// Ordinary account eligibility counts physical live rows instead.
enum AccountForceDeleteSQL {
    static func targets(
        accountID: String, in database: isolated BudgetDatabase, db: Database
    ) throws -> AccountForceDeletion {
        let columns = try TransactionRowColumns.resolve(in: database, db: db)
        guard let transfer = columns.transferID, columns.hasTombstone else {
            throw AccountLifecycleCommandError.missingTransactionSchema
        }
        let split = TransactionSplitQueryExpressions(columns: columns.all)
        let link = database.quotedIdentifier(transfer)
        // Only the source uses the public view. A reciprocal leg can be tombstoned
        // or itself due for deletion, so resolve both directions before any writes.
        let rows = try Row.fetchAll(db, sql: """
            SELECT t.id, peer.id AS opposite
            FROM transactions t
            \(split.parentJoin())
            LEFT JOIN transactions peer ON peer.id = t.\(link) AND peer.\(link) = t.id
            WHERE \(split.liveEffectivePredicate()) AND \(split.qualifiedAccount) = ?
            ORDER BY t.id
            """, arguments: [accountID])
        let payees = try database.requiredColumns(table: "payees", required: ["id", "tombstone"], db: db)
        guard let column = AccountColumns.transferPayee(in: payees) else {
            throw AccountLifecycleCommandError.missingAccountSchema
        }
        // Unlike transfer creation, Actual takes the first match even if already tombstoned.
        let payee = try String.fetchOne(db, sql: """
            SELECT id FROM payees WHERE \(database.quotedIdentifier(column)) = ? LIMIT 1
            """, arguments: [accountID])
        return AccountForceDeletion(transferPayeeID: payee, transactions: try rows.map { row in
            guard let id = row["id"] as String?, !id.isEmpty else {
                throw AccountLifecycleCommandError.invalidPreparedMutation
            }
            let opposite: String? = row["opposite"]
            return .init(id: id, oppositeID: opposite == "" ? nil : opposite)
        })
    }

    static func blocker(for deletion: AccountForceDeletion) -> AccountLifecycleBlocker? {
        guard deletion.transferPayeeID?.isEmpty == false else { return .missingDeletionPayee }
        // Account and payee tombstones, one per transaction, and two cleared cells per opposite.
        let count = deletion.transactions.reduce(2) { $0 + ($1.oppositeID == nil ? 1 : 3) }
        return count > SyncTimestamp.maximumCounter + 1 ? .deletionTooLarge : nil
    }

    static func messages(
        for review: AccountLifecycleReview, builder: inout LocalFirstSyncMessageBuilder,
        in database: isolated BudgetDatabase, db: Database
    ) throws -> [ActualSyncDecodedMessage] {
        guard let deletion = review.identity.deletion,
              let payee = deletion.transferPayeeID, !payee.isEmpty else {
            throw LocalFirstError.invalidLocalWrite("missing transfer payee")
        }
        let columns = try TransactionRowColumns.resolve(in: database, db: db)
        guard let transfer = columns.transferID else {
            throw AccountLifecycleCommandError.missingTransactionSchema
        }
        var drafts: [ActualSyncDecodedMessage] = []
        for target in deletion.transactions {
            if let opposite = target.oppositeID {
                for column in [columns.payee, transfer] {
                    drafts.append(try builder.makeMessage(
                        dataset: "transactions", row: opposite, column: column, value: .null
                    ))
                }
            }
            drafts.append(try builder.tombstone(dataset: "transactions", row: target.id))
        }
        drafts.append(try builder.tombstone(dataset: "accounts", row: review.account.id))
        drafts.append(try builder.tombstone(dataset: "payees", row: payee))
        return drafts
    }
}
