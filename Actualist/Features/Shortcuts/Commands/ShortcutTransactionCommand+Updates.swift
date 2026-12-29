import Foundation

extension ShortcutTransactionCommand {
    @MainActor
    static func update(_ input: UpdateInput, session: ShortcutsBudgetSession, in context: PreparedBudget? = nil) async throws -> TransactionEntity {
        return try await session.withExclusiveWrite(in: context) { prepared in
            try await updateLocked(input, prepared: prepared)
        }
    }

    @MainActor
    static func categorize(
        transactionID: String,
        categoryID: String,
        session: ShortcutsBudgetSession
    ) async throws -> TransactionEntity {
        return try await session.withExclusiveWrite { prepared in
            let original = try await prepared.actualTransaction(id: transactionID)
            if isSplitParent(original) {
                throw ShortcutsError.unsupportedSplit
            }
            let maps = try await prepared.nameMaps(for: original)
            guard let snapshot = TransactionEntity.make(from: original, maps: maps, currency: prepared.currency)
            else { throw ShortcutsError.transactionNotFound }
            snapshot.category = maps.categoryNames[categoryID]
            try prepared.requireCurrent()
            _ = try await prepared.store.transactions.categorizeTransactionAndRefresh(
                original,
                categoryID: categoryID,
                budgetID: prepared.budgetID,
                actionSource: .shortcuts,
                didUpdate: {}
            )
            return (try? await prepared.transaction(id: transactionID)) ?? snapshot
        }
    }

    @MainActor
    static func setCleared(
        transactionID: String,
        cleared: Bool,
        session: ShortcutsBudgetSession
    ) async throws -> TransactionEntity {
        return try await session.withExclusiveWrite { prepared in
            try await updateLocked(
                UpdateInput(transactionID: transactionID, cleared: cleared),
                prepared: prepared
            )
        }
    }

    @MainActor
    private static func updateLocked(
        _ input: UpdateInput,
        prepared: PreparedBudget
    ) async throws -> TransactionEntity {
        let original = try await prepared.actualTransaction(id: input.transactionID)
        try rejectSplitChild(original)
        let draft = try await makeUpdateDraft(input, original: original, prepared: prepared)
        try prepared.requireCurrent()
        _ = try await prepared.store.transactions.updateTransactionAndRefresh(
            input.transactionID,
            with: draft,
            budgetID: prepared.budgetID,
            originalAccountID: original.account,
            originalMonth: original.date.actualYearMonth ?? draft.month.rawValue,
            baseline: original,
            actionSource: .shortcuts,
            didUpdate: {}
        )
        return await savedTransaction(id: input.transactionID, draft: draft, prepared: prepared)
    }

    @MainActor
    static func delete(transactionID: String, session: ShortcutsBudgetSession) async throws -> TransactionEntity {
        return try await session.withExclusiveWrite { prepared in
            let original = try await prepared.actualTransaction(id: transactionID)
            try rejectSplitChild(original)
            let snapshot = TransactionEntity.make(
                from: original,
                maps: try await prepared.nameMaps(for: original),
                currency: prepared.currency
            )
            guard let snapshot else { throw ShortcutsError.transactionNotFound }
            try prepared.requireCurrent()
            _ = try await prepared.store.transactions.deleteTransactionAndRefresh(
                original,
                budgetID: prepared.budgetID,
                actionSource: .shortcuts,
                didDelete: {}
            )
            return snapshot
        }
    }

    @MainActor
    private static func makeUpdateDraft(
        _ input: UpdateInput,
        original: ActualTransaction,
        prepared: PreparedBudget
    ) async throws -> TransactionDraft {
        if isSplitParent(original) {
            return try makePreservingSplitDraft(input, original: original)
        }

        let originalIsTransfer = try await isTransferPayee(original.payee, prepared: prepared)
        if originalIsTransfer {
            try await rejectTransferStructureChange(input, original: original, prepared: prepared)
        }

        let accountID = input.accountID ?? original.account
        if let accountID = input.accountID {
            let account = try await prepared.account(id: accountID, includeClosed: true)
            if account.closed {
                throw ShortcutsError.accountClosed
            }
        }
        let originalAmount = original.amount ?? 0
        let signedAmount: Int
        if let amount = input.amountMinorUnits {
            let amountCents = abs(amount)
            guard amountCents > 0 else {
                throw ShortcutsError.amountInvalid
            }
            let direction = input.direction ?? (originalAmount < 0 ? .spend : .inflow)
            signedAmount = direction == .inflow ? amountCents : -amountCents
        } else {
            signedAmount = originalAmount
        }
        let payeeID: String?
        if input.payeeID == nil, let name = trimmed(input.payeeName) {
            // The current payee's ID would win over the name. A new name has no ID until the edit creates it.
            let matches = try await prepared.payees(includeTransfers: false)
                .filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
                .map(\.id)
            // Two devices can each create a payee with the same name. Keep the one the row has.
            payeeID = matches.first { $0 == original.payee } ?? matches.first
        } else {
            payeeID = input.payeeID ?? original.payee
        }
        let payeeName = editedPayeeName(id: payeeID, name: input.payeeName ?? original.payeeName)
        let transfer = try await isTransferPayee(payeeID, prepared: prepared)
        return TransactionDraft(
            accountID: accountID,
            date: input.date ?? original.date.actualDate ?? Date(),
            amountMinorUnits: signedAmount,
            payeeID: payeeID,
            payeeName: payeeName,
            categoryID: input.categoryID ?? original.category,
            notes: input.notes.map(trimmed) ?? original.notes,
            cleared: input.cleared ?? original.cleared ?? false,
            isTransfer: originalIsTransfer || transfer
        )
    }

    private static func makePreservingSplitDraft(
        _ input: UpdateInput,
        original: ActualTransaction
    ) throws -> TransactionDraft {
        guard !original.subtransactions.isEmpty else {
            throw ShortcutsError.unsupportedSplit
        }
        if input.amountMinorUnits != nil
            || input.direction != nil
            || input.accountID != nil
            || input.payeeID != nil
            || input.payeeName != nil
            || input.categoryID != nil {
            throw ShortcutsError.unsupportedSplit
        }

        return TransactionDraft(
            accountID: original.account,
            date: input.date ?? original.date.actualDate ?? Date(),
            amountMinorUnits: original.amount ?? 0,
            payeeID: original.payee,
            payeeName: editedPayeeName(id: original.payee, name: original.payeeName),
            categoryID: original.category,
            notes: input.notes.map(trimmed) ?? original.notes,
            cleared: input.cleared ?? original.cleared ?? false,
            isTransfer: false,
            isParent: true,
            splits: original.subtransactions.map { child in
                TransactionSplitDraft(
                    id: child.id,
                    categoryID: child.category,
                    categoryName: nil,
                    amountMinorUnits: child.amount ?? 0,
                    payeeID: .value(child.payee),
                    notes: .value(child.notes)
                )
            }
        )
    }

    /// An edit that ends with no payee ID and no payee name keeps the row without a payee.
    /// The display fallback of `resolvedPayeeName` would make the edit create a payee with that name.
    private static func editedPayeeName(id: String?, name: String?) -> String {
        if (id ?? "").isEmpty && trimmed(name) == nil {
            return ""
        }
        return resolvedPayeeName(id: id, name: name)
    }

    @MainActor
    private static func rejectTransferStructureChange(
        _ input: UpdateInput,
        original: ActualTransaction,
        prepared: PreparedBudget
    ) async throws {
        if let payeeID = input.payeeID, payeeID != original.payee {
            let stillTransfer = try await isTransferPayee(payeeID, prepared: prepared)
            if !stillTransfer {
                throw ShortcutsError.unsupportedTransfer
            }
        }
        if input.payeeName != nil, input.payeeID == nil {
            throw ShortcutsError.unsupportedTransfer
        }
        if input.categoryID != nil {
            throw ShortcutsError.unsupportedTransfer
        }
    }

    private static func rejectSplitChild(_ transaction: ActualTransaction) throws {
        if transaction.isChild || (transaction.parentID?.isEmpty == false) {
            throw ShortcutsError.unsupportedSplit
        }
    }

    private static func isSplitParent(_ transaction: ActualTransaction) -> Bool {
        transaction.isParent || !transaction.subtransactions.isEmpty
    }
}
