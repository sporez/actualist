import Foundation

enum ShortcutTransactionCommand {
    struct LogInput: Sendable {
        var amountMinorUnits: Int
        var direction: ShortcutTransactionDirection
        var accountID: String? = nil
        var payeeID: String? = nil
        var payeeName: String? = nil
        var categoryID: String? = nil
        var notes: String? = nil
        var date: Date? = nil
        var cleared: Bool = false
        var transactionID: String? = nil
    }

    struct UpdateInput: Sendable {
        var transactionID: String
        var amountMinorUnits: Int? = nil
        var direction: ShortcutTransactionDirection? = nil
        var accountID: String? = nil
        var payeeID: String? = nil
        var payeeName: String? = nil
        var categoryID: String? = nil
        var notes: String? = nil
        var date: Date? = nil
        var cleared: Bool? = nil
    }

    @MainActor
    static func log(_ input: LogInput, session: ShortcutsBudgetSession, in context: PreparedBudget? = nil) async throws -> TransactionEntity {
        return try await session.withExclusiveWrite(in: context) { prepared in
            try await logLocked(input, prepared: prepared)
        }
    }

    @MainActor
    static func transfer(
        fromAccountID: String,
        toAccountID: String,
        amountMinorUnits: Int,
        date: Date?,
        notes: String?,
        session: ShortcutsBudgetSession, in context: PreparedBudget? = nil
    ) async throws -> TransactionEntity {
        return try await session.withExclusiveWrite(in: context) { prepared in
            try await transferLocked(
                fromAccountID: fromAccountID,
                toAccountID: toAccountID,
                amountMinorUnits: amountMinorUnits,
                date: date,
                notes: notes,
                prepared: prepared
            )
        }
    }

    @MainActor
    static func importFromText(_ text: String, session: ShortcutsBudgetSession, in context: PreparedBudget? = nil) async throws -> TransactionEntity {
        return try await session.withExclusiveWrite(in: context) { prepared in
            let parsed = try ShortcutTextImportParser.parse(text, currency: prepared.currency)
            if parsed.direction == .transfer {
                let source = try await resolveAccount(
                    text: parsed.accountText,
                    required: true,
                    prepared: prepared
                )
                let destination = try await resolveAccount(
                    text: parsed.destinationAccountText,
                    required: true,
                    prepared: prepared
                )
                guard let source, let destination else {
                    throw ShortcutsError.transferDestinationMissing
                }
                return try await transferLocked(
                    fromAccountID: source.id,
                    toAccountID: destination.id,
                    amountMinorUnits: parsed.amountMinorUnits,
                    date: parsed.date,
                    notes: parsed.notes,
                    prepared: prepared
                )
            }

            let account = try await resolveAccount(text: parsed.accountText, required: false, prepared: prepared)
            let category = try await resolveCategory(text: parsed.categoryText, prepared: prepared)
            return try await logLocked(
                LogInput(
                    amountMinorUnits: parsed.amountMinorUnits,
                    direction: parsed.direction ?? .spend,
                    accountID: account?.id,
                    payeeID: nil,
                    payeeName: parsed.payeeText,
                    categoryID: category?.id,
                    notes: parsed.notes,
                    date: parsed.date,
                    cleared: false
                ),
                prepared: prepared
            )
        }
    }

    static func uniqueMatch<Item>(
        in items: [Item],
        named name: (Item) -> String,
        query: String,
        notFound: ShortcutsError
    ) throws -> Item {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else {
            throw notFound
        }
        let exact = items.filter { name($0).localizedCaseInsensitiveCompare(needle) == .orderedSame }
        if exact.count == 1 {
            return exact[0]
        }
        if exact.count > 1 {
            throw ShortcutsError.ambiguousMatch
        }
        let prefix = items.filter {
            name($0).localizedLowercase.hasPrefix(needle.localizedLowercase)
        }
        if prefix.count == 1 {
            return prefix[0]
        }
        if prefix.count > 1 {
            throw ShortcutsError.ambiguousMatch
        }
        throw notFound
    }

    @MainActor
    private static func logLocked(
        _ input: LogInput,
        prepared: PreparedBudget
    ) async throws -> TransactionEntity {
        let saved = try await log(input, holdingWriteIn: prepared, actionSource: .shortcuts)
        return await savedTransaction(id: saved.id, draft: saved.draft, prepared: prepared)
    }

    // Both channels commit under the same lock. Only an intent needs the account
    // feed and name maps to build its TransactionEntity.
    @MainActor
    static func log(
        _ input: LogInput,
        holdingWriteIn prepared: PreparedBudget,
        actionSource: BudgetActionSource
    ) async throws -> (id: String, draft: TransactionDraft) {
        let draft = try await makeLogDraft(input, prepared: prepared)
        try prepared.requireCurrent()
        let id = input.transactionID ?? UUID().uuidString
        let result = try await prepared.store.transactions.createTransactionAndRefresh(
            draft,
            budgetID: prepared.budgetID, transactionID: id,
            actionSource: actionSource, requiresLiveReferences: actionSource == .watch,
            didCreate: {}
        )
        return (result.changed.transactions.first ?? id, draft)
    }

    @MainActor
    static func savedTransaction(id: String, draft: TransactionDraft, prepared: PreparedBudget) async -> TransactionEntity {
        if let entity = try? await prepared.transaction(id: id) { return entity }
        return TransactionEntity(
            id: id, amount: ShortcutMoney.intentAmount(minorUnits: draft.amountMinorUnits, currency: prepared.currency),
            date: draft.date, payee: draft.payeeName, account: draft.accountID, category: nil,
            notes: draft.notes, cleared: draft.cleared, isTransfer: draft.isTransfer
        )
    }

    @MainActor
    private static func transferLocked(
        fromAccountID: String,
        toAccountID: String,
        amountMinorUnits: Int,
        date: Date?,
        notes: String?,
        prepared: PreparedBudget
    ) async throws -> TransactionEntity {
        guard fromAccountID != toAccountID else {
            throw ShortcutsError.transferDestinationMissing
        }
        let destination = try await prepared.account(id: toAccountID, includeClosed: false)
        let transferPayee = try await prepared.transferPayee(forAccountID: destination.id)
        return try await logLocked(
            LogInput(
                amountMinorUnits: amountMinorUnits,
                direction: .spend,
                accountID: fromAccountID,
                payeeID: transferPayee.id,
                payeeName: transferPayee.name,
                categoryID: nil,
                notes: notes,
                date: date,
                cleared: false
            ),
            prepared: prepared
        )
    }

    @MainActor
    private static func makeLogDraft(
        _ input: LogInput,
        prepared: PreparedBudget
    ) async throws -> TransactionDraft {
        let account = try await prepared.accountForLogging(id: input.accountID)
        let amountCents = abs(input.amountMinorUnits)
        guard amountCents > 0 else {
            throw ShortcutsError.amountInvalid
        }
        let transfer = try await isTransferPayee(input.payeeID, prepared: prepared)
        let omitCategory = account.offbudget || transfer
        var categoryID = omitCategory ? nil : input.categoryID
        let payeeName = prepared.access == .watch
            ? trimmed(input.payeeName) ?? ""
            : resolvedPayeeName(id: input.payeeID, name: input.payeeName)
        var draft = TransactionDraft(
            accountID: account.id,
            date: input.date ?? Date(),
            amountMinorUnits: input.direction == .inflow ? amountCents : -amountCents,
            payeeID: input.payeeID,
            payeeName: payeeName,
            categoryID: categoryID,
            notes: trimmed(input.notes),
            cleared: input.cleared,
            isTransfer: transfer
        )
        try prepared.requireCurrent()
        let preview = try await prepared.store.transactions.previewRules(for: draft, budgetID: prepared.budgetID)
        try prepared.requireCurrent()
        if preview.deletesTransaction {
            throw ShortcutsError.writeFailed
        }
        if categoryID == nil, !omitCategory {
            categoryID = preview.categoryID
            if categoryID != nil {
                draft = TransactionDraft(
                    accountID: draft.accountID,
                    date: draft.date,
                    amountMinorUnits: draft.amountMinorUnits,
                    payeeID: draft.payeeID,
                    payeeName: draft.payeeName,
                    categoryID: categoryID,
                    notes: draft.notes,
                    cleared: draft.cleared,
                    isTransfer: draft.isTransfer,
                    importedPayee: draft.importedPayee,
                    reconciled: draft.reconciled,
                    isParent: draft.isParent,
                    splits: draft.splits
                )
            }
        }
        return draft
    }

    @MainActor
    private static func resolveAccount(
        text: String?,
        required: Bool,
        prepared: PreparedBudget
    ) async throws -> AccountEntity? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            if required {
                throw ShortcutsError.accountNotFound
            }
            return nil
        }
        let accounts = try await prepared.accounts(includeClosed: true)
        let exact = accounts.filter { $0.name.localizedCaseInsensitiveCompare(text) == .orderedSame }
        if !exact.isEmpty, exact.allSatisfy(\.closed) { throw ShortcutsError.accountClosed }
        return try uniqueMatch(
            in: accounts.filter { !$0.closed },
            named: \.name,
            query: text,
            notFound: .accountNotFound
        )
    }

    @MainActor
    private static func resolveCategory(
        text: String?,
        prepared: PreparedBudget
    ) async throws -> CategoryEntity? {
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let categories = try await prepared.categories(includeHidden: false, includeIncome: true)
        return try uniqueMatch(
            in: categories,
            named: \.name,
            query: text,
            notFound: .categoryNotFound
        )
    }

    @MainActor
    static func isTransferPayee(_ payeeID: String?, prepared: PreparedBudget) async throws -> Bool {
        guard let payeeID else {
            return false
        }
        return try await prepared.payees(includeTransfers: true).contains { $0.id == payeeID && $0.isTransfer }
    }

    static func resolvedPayeeName(id: String?, name: String?) -> String {
        let trimmedName = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedName.isEmpty {
            return trimmedName
        }
        if id != nil {
            return "Payee"
        }
        return "Unknown"
    }

    static func trimmed(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
}

