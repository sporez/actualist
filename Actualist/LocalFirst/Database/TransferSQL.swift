import Foundation
import GRDB

enum TransferSQL {
    /// The messages that insert the other leg of a new transfer, as Actual's `addTransfer`
    /// inserts it: the cells it sets and a sort order, so the row lists among its day's newest
    /// and its structural cells keep their column defaults.
    static func newTransferLegMessages(
        rowID: String,
        accountID: String,
        dateValue: Int,
        amountMinorUnits: Int,
        payeeID: String,
        categoryID: String?,
        notes: String?,
        cleared: Bool,
        sourceTransactionID: String,
        sortOrder: Double,
        scheduleID: String? = nil,
        columns: TransactionRowColumns,
        builder: inout LocalFirstSyncMessageBuilder
    ) throws -> [ActualSyncDecodedMessage] {
        try columns.rowMessages(
            rowID: rowID,
            accountID: accountID,
            dateValue: dateValue,
            amountMinorUnits: amountMinorUnits,
            payeeID: payeeID,
            categoryID: categoryID,
            notes: notes,
            cleared: cleared,
            isParent: false,
            parentID: nil,
            isChild: false,
            transferID: sourceTransactionID,
            sortOrder: sortOrder,
            builder: &builder,
            scheduleID: scheduleID
        )
    }

    static func transferDestinationAccountID(payeeID: String, in database: isolated BudgetDatabase, db: Database) throws -> String {
        guard let destination = try transferAccountID(ifPayee: payeeID, in: database, db: db) else {
            throw LocalFirstError.invalidLocalWrite("selected payee is not a transfer payee")
        }
        return destination
    }

    static func transferAccountID(ifPayee payeeID: String?, requiresTransfer: Bool = false, in database: isolated BudgetDatabase) throws -> String? {
        try database.queue.read { db in
            try transferAccountID(ifPayee: payeeID, requiresTransfer: requiresTransfer, in: database, db: db)
        }
    }

    static func transferCategories(
        draft: TransactionDraft,
        sourceAccountID: String,
        destinationAccountID: String,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> (source: String?, destination: String?) {
        let sourceOffBudget = try AccountSQL.accountOffBudget(sourceAccountID, in: database, db: db)
        let destinationOffBudget = try AccountSQL.accountOffBudget(destinationAccountID, in: database, db: db)
        guard sourceOffBudget != destinationOffBudget else {
            return (nil, nil)
        }
        guard let categoryID = draft.categoryID else {
            return (nil, nil)
        }
        if try database.tableExists("categories", db: db),
           try !database.liveRowExists(table: "categories", rowID: categoryID, db: db) {
            throw LocalFirstError.referencedRowUnavailable("missing category")
        }
        return sourceOffBudget ? (nil, categoryID) : (categoryID, nil)
    }

    static func transferPayeeID(forAccount account: String, in database: isolated BudgetDatabase, db: Database) throws -> String {
        guard try database.tableExists("payees", db: db) else {
            throw LocalFirstError.schemaUnavailable("missing payees table")
        }
        let payeeColumns = try database.columnSet(for: "payees", db: db)
        guard let transferColumn = AccountColumns.transferPayee(in: payeeColumns),
              let payeeID = try String.fetchOne(
                db,
                sql: "SELECT id FROM payees WHERE \(transferColumn) = ? AND \(database.predicateForLiveRows(columns: payeeColumns)) LIMIT 1",
                arguments: [account]
              ),
              !payeeID.isEmpty else {
            throw LocalFirstError.referencedRowUnavailable("missing transfer payee for account")
        }
        return payeeID
    }

    static func transferAccountID(ifPayee payeeID: String?, requiresTransfer: Bool = false, in database: isolated BudgetDatabase, db: Database) throws -> String? {
        guard let payeeID, !payeeID.isEmpty else { return nil }
        guard try database.tableExists("payees", db: db) else {
            if requiresTransfer { throw LocalFirstError.schemaUnavailable("missing payees table") }
            return nil
        }
        let payeeColumns = try database.columnSet(for: "payees", db: db)
        // A deleted destination hides the transfer in v_payees. The source still
        // keeps the payee id and category. Closing an account does not hide it.
        guard let transferColumn = AccountColumns.transferPayee(in: payeeColumns),
              let destination = try String.fetchOne(
            db,
            sql: "SELECT \(transferColumn) FROM payees WHERE id = ? AND \(database.predicateForLiveRows(columns: payeeColumns))",
            arguments: [payeeID]
        ), !destination.isEmpty else {
            if requiresTransfer { throw LocalFirstError.invalidLocalWrite("selected payee is not a transfer payee") }
            return nil
        }
        return try database.liveRowExists(table: "accounts", rowID: destination, db: db) ? destination : nil
    }

    // MARK: - Transfer legs

    static func prepareTransferOnInsert(
        _ row: SplitTransactionRecord,
        columns: TransactionRowColumns,
        affectedAccounts: inout Set<String>,
        affectedTransactions: inout Set<String>,
        builder: inout LocalFirstSyncMessageBuilder,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> (row: SplitTransactionRecord, messages: [ActualSyncDecodedMessage]) {
        guard !row.isParent,
              let destination = try TransferSQL.transferAccountID(ifPayee: row.payee, in: database, db: db),
              columns.transferID != nil,
              let account = row.account else {
            return (row, [])
        }
        let pairedID = UUID().uuidString
        let fromPayeeID = try TransferSQL.transferPayeeID(forAccount: account, in: database, db: db)
        let clearCategory = try AccountSQL.accountOffBudget(account, in: database, db: db) == AccountSQL.accountOffBudget(destination, in: database, db: db)
        var next = row
        next.transferID = pairedID
        if clearCategory {
            next.category = nil
        }
        affectedAccounts.insert(destination)
        affectedTransactions.insert(pairedID)
        guard let day = row.date, let date = ActualDateOnly.noonDate(fromDayID: day) else {
            throw LocalFirstError.invalidLocalWrite("missing transfer date")
        }
        let source = TransactionDraft(
            accountID: account, date: date, amountMinorUnits: row.amount, payeeID: row.payee,
            payeeName: "", categoryID: row.category, notes: row.notes, cleared: row.cleared ?? false, isTransfer: true
        )
        let metadata = try TransferRulePreviewSQL.preview(
            source: source, destinationAccountID: destination, destinationPayeeID: fromPayeeID, in: database, db: db
        )
        var paired = try newTransferLegMessages(
            rowID: pairedID,
            accountID: destination,
            dateValue: PackedDate.packed(fromISO: row.date),
            amountMinorUnits: -row.amount,
            payeeID: fromPayeeID,
            categoryID: nil,
            notes: metadata.notes,
            cleared: metadata.cleared,
            sourceTransactionID: row.id,
            sortOrder: TransactionCreationSQL.newRowSortOrder,
            scheduleID: metadata.scheduleID,
            columns: columns,
            builder: &builder
        )
        if columns.hasSchedule, let schedule = metadata.scheduleID {
            paired.append(try builder.makeMessage(dataset: "transactions", row: row.id, column: "schedule", value: .string(schedule)))
        }
        return (next, paired)
    }

    static func transferMessagesOnUpdate(
        old: SplitTransactionRecord,
        new: SplitTransactionRecord,
        columns: TransactionRowColumns,
        builder: inout LocalFirstSyncMessageBuilder,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> (messages: [ActualSyncDecodedMessage], accounts: Set<String>, transactions: Set<String>) {
        // An untouched row must not create or unlink a transfer. Amount and notes
        // matter only when they have to reach an existing pair.
        let linkInputsUnchanged = old.account == new.account && old.payee == new.payee
            && old.transferID == new.transferID && old.isParent == new.isParent
        if linkInputsUnchanged, old.transferID == nil || (old.amount == new.amount && old.notes == new.notes) {
            return ([], [], [])
        }
        if new.isParent {
            return try transferMessagesOnDelete(old, columns: columns, builder: &builder, db: db)
        }
        let destination = try TransferSQL.transferAccountID(ifPayee: new.payee, in: database, db: db)
        if destination != nil, new.transferID == nil, old.transferID == nil {
            var accounts: Set<String> = []
            var transactions: Set<String> = []
            let prepared = try prepareTransferOnInsert(
                new,
                columns: columns,
                affectedAccounts: &accounts,
                affectedTransactions: &transactions,
                builder: &builder,
                in: database,
                db: db
            )
            var messages = prepared.messages
            if let transferColumn = columns.transferID, let transferID = prepared.row.transferID {
                messages.append(
                    try builder.makeMessage(
                        dataset: "transactions",
                        row: new.id,
                        column: transferColumn,
                        value: .string(transferID)
                    )
                )
            }
            if prepared.row.category == nil, old.category != nil {
                messages.append(
                    try builder.makeMessage(dataset: "transactions", row: new.id, column: "category", value: .null)
                )
            }
            return (messages, accounts, transactions)
        }
        if destination == nil, old.transferID != nil {
            return try transferMessagesOnDelete(old, columns: columns, builder: &builder, db: db)
        }
        if old.account == new.account,
           old.payee == new.payee,
           old.amount == new.amount,
           old.notes == new.notes {
            return ([], [], [])
        }
        guard let destination, let pairedID = new.transferID ?? old.transferID, let account = new.account else {
            return ([], [], [])
        }
        let fromPayeeID = try TransferSQL.transferPayeeID(forAccount: account, in: database, db: db)
        var messages: [ActualSyncDecodedMessage] = []
        messages.append(try builder.makeMessage(dataset: "transactions", row: pairedID, column: columns.account, value: .string(destination)))
        messages.append(try builder.makeMessage(dataset: "transactions", row: pairedID, column: columns.payee, value: .string(fromPayeeID)))
        if columns.hasNotes {
            messages.append(try builder.makeMessage(dataset: "transactions", row: pairedID, column: "notes", value: new.notes.map(LocalFirstSyncValue.string) ?? .null))
        }
        messages.append(try builder.makeMessage(dataset: "transactions", row: pairedID, column: "amount", value: .int(Int64(-new.amount))))
        if try AccountSQL.accountOffBudget(account, in: database, db: db) == AccountSQL.accountOffBudget(destination, in: database, db: db) {
            messages.append(try builder.makeMessage(dataset: "transactions", row: new.id, column: "category", value: .null))
            messages.append(try builder.makeMessage(dataset: "transactions", row: pairedID, column: "category", value: .null))
        }
        return (messages, [destination], [pairedID])
    }

    static func transferMessagesOnDelete(
        _ old: SplitTransactionRecord,
        columns: TransactionRowColumns,
        builder: inout LocalFirstSyncMessageBuilder,
        db: Database
    ) throws -> (messages: [ActualSyncDecodedMessage], accounts: Set<String>, transactions: Set<String>) {
        guard let pairedID = old.transferID, let transferColumn = columns.transferID else {
            return ([], [], [])
        }
        var messages: [ActualSyncDecodedMessage] = []
        var accounts: Set<String> = []
        if let paired = try SplitFamilySQL.loadTransactionRecord(id: pairedID, columns: columns, db: db) {
            if let account = paired.account {
                accounts.insert(account)
            }
            if paired.isChild {
                messages.append(try builder.makeMessage(dataset: "transactions", row: pairedID, column: transferColumn, value: .null))
                messages.append(try builder.makeMessage(dataset: "transactions", row: pairedID, column: columns.payee, value: .null))
            } else if columns.hasTombstone {
                messages.append(try builder.tombstone(dataset: "transactions", row: pairedID))
            }
        }
        if !old.deleted {
            messages.append(try builder.makeMessage(dataset: "transactions", row: old.id, column: transferColumn, value: .null))
        }
        return (messages, accounts, [pairedID])
    }
}
