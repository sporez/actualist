import Foundation

enum ShortcutBudgetCommand {
    @MainActor
    static func assign(
        categoryID: String,
        amountMinorUnits: Int,
        month: String?,
        session: ShortcutsBudgetSession, in context: PreparedBudget? = nil
    ) async throws -> CategoryEntity {
        return try await session.withExclusiveWrite(in: context) { prepared in
            let loaded = try await prepared.loadedMonth(preferred: month)
            return try await assignLocked(
                categoryID: categoryID,
                amountMinorUnits: amountMinorUnits,
                loaded: loaded, prepared: prepared
            )
        }
    }

    @MainActor
    static func add(
        categoryID: String,
        amountMinorUnits: Int,
        month: String?,
        session: ShortcutsBudgetSession, in context: PreparedBudget? = nil
    ) async throws -> CategoryEntity {
        return try await session.withExclusiveWrite(in: context) { prepared in
            let loaded = try await prepared.loadedMonth(preferred: month)
            let current = try category(categoryID, in: loaded)
            let currentBudgeted = try current.budgeted.map {
                try ShortcutMoney.minorUnits(from: $0, currency: prepared.currency)
            } ?? 0
            let total = currentBudgeted.addingReportingOverflow(amountMinorUnits)
            let limit = Money.maximumUserAmountMinorUnits
            guard !total.overflow, (-limit...limit).contains(total.partialValue) else {
                throw ShortcutsError.amountInvalid
            }
            return try await assignLocked(
                categoryID: categoryID,
                amountMinorUnits: total.partialValue,
                loaded: loaded, prepared: prepared
            )
        }
    }

    @MainActor
    static func move(
        fromCategoryID: String?,
        toCategoryID: String?,
        amountMinorUnits: Int,
        month: String?,
        session: ShortcutsBudgetSession, in context: PreparedBudget? = nil
    ) async throws -> (category: CategoryEntity, confirmation: LocalizedStringResource) {
        guard amountMinorUnits > 0 else {
            throw ShortcutsError.amountInvalid
        }
        guard let resultID = toCategoryID ?? fromCategoryID else {
            throw ShortcutsError.categoryNotFound
        }
        return try await session.withExclusiveWrite(in: context) { prepared in
            let loaded = try await prepared.loadedMonth(preferred: month)
            guard !loaded.isTrackingBudget else { throw ShortcutsError.trackingActionUnsupported }
            let monthID = loaded.selectedMonth
            let before = try category(resultID, in: loaded)
            try prepared.requireCurrent()
            let saved = try await prepared.store.budget.moveMoneyWithReceipt(
                expectedMode: loaded.modeIdentity,
                commands: [.move(
                    fromCategoryID: fromCategoryID,
                    toCategoryID: toCategoryID,
                    amount: amountMinorUnits
                )],
                budgetID: prepared.budgetID,
                month: monthID,
                actionSource: .shortcuts,
                didMove: {}
            )
            let updated = savedCategory(before, in: saved.month)
            guard let moved = saved.moves.first, moved.amount > 0 else {
                return (updated, "Nothing was moved. There is no money available in To Budget.")
            }
            let spoken = ShortcutMoney.spoken(minorUnits: moved.amount, currency: prepared.currency)
            return (updated, "Moved \(spoken).")
        }
    }

    @MainActor
    static func applyTemplate(
        mode: BudgetTemplateApplicationMode,
        categoryID: String?,
        month: String?,
        session: ShortcutsBudgetSession
    ) async throws -> BudgetSummaryEntity {
        return try await session.withExclusiveWrite { prepared in
            let loaded = try await prepared.loadedMonth(preferred: month)
            let monthID = loaded.selectedMonth
            let command = BudgetTemplateCommand(
                mode: mode,
                categoryIDs: categoryID.map { [$0] } ?? []
            ).leavingOutBlockedCategories()
            let saved = try await committedMonth(in: prepared) {
                try await prepared.store.budget.applyBudgetTemplateAndRefresh(expectedMode: loaded.modeIdentity,
                    command: command, budgetID: prepared.budgetID, month: monthID,
                    actionSource: .shortcuts, didApply: {}
                )
            }
            if let saved { return BudgetSummaryEntity.make(from: saved) }
            return BudgetSummaryEntity(
                id: monthID, month: monthID, readyToAssign: nil, totalBudgeted: nil, totalSpent: nil,
                totalIncome: nil, fromLastMonth: nil, forNextMonth: nil, incomeAvailable: nil,
                budgetType: loaded.isTrackingBudget ? "Tracking" : "Envelope"
            )
        }
    }

    @MainActor
    static func setCarryover(
        categoryID: String,
        enabled: Bool,
        startMonth: String?,
        session: ShortcutsBudgetSession
    ) async throws -> CategoryEntity {
        return try await session.withExclusiveWrite { prepared in
            let loaded = try await prepared.loadedMonth(preferred: startMonth)
            let monthID = loaded.selectedMonth
            var before = try category(categoryID, in: loaded)
            let saved = try await committedMonth(in: prepared) {
                try await prepared.store.budget.setCategoryCarryoverAndRefresh(expectedMode: loaded.modeIdentity,
                    categoryID: categoryID, carryover: enabled, budgetID: prepared.budgetID,
                    startMonth: monthID, didSetCarryover: {}
                )
            }
            before.carryover = enabled
            return savedCategory(before, in: saved)
        }
    }

    @MainActor
    static func createPayee(name: String, session: ShortcutsBudgetSession) async throws -> PayeeEntity {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ShortcutsError.invalidName
        }
        return try await session.withExclusiveWrite { prepared in
            try prepared.requireCurrent()
            let id = try await prepared.store.payees.createPayeeReturningID(budgetID: prepared.budgetID, name: trimmed)
            return PayeeEntity(id: id, name: trimmed, isTransfer: false)
        }
    }

    @MainActor
    static func createAccount(
        name: String,
        offBudget: Bool,
        session: ShortcutsBudgetSession
    ) async throws -> AccountEntity {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ShortcutsError.invalidName
        }
        return try await session.withExclusiveWrite { prepared in
            try prepared.requireCurrent()
            let id = try await prepared.store.accounts.createAccountAndRefresh(
                budgetID: prepared.budgetID,
                name: trimmed,
                offbudget: offBudget,
                actionSource: .shortcuts
            )
            if let account = try? await prepared.account(id: id) { return account }
            return AccountEntity(id: id, name: trimmed, balance: nil, offBudget: offBudget, closed: false)
        }
    }

    @MainActor
    private static func assignLocked(
        categoryID: String,
        amountMinorUnits: Int,
        loaded: LoadedBudgetMonth,
        prepared: PreparedBudget
    ) async throws -> CategoryEntity {
        let before = try category(categoryID, in: loaded)
        #if DEBUG
        await prepared.store.testSeams?.userActionBeforeCommitHook?()
        #endif
        try prepared.requireCurrent()
        let saved = try await prepared.store.budget.assignCategoryBudgetAndRefresh(expectedMode: loaded.modeIdentity,
            categoryID: categoryID,
            budgeted: amountMinorUnits,
            budgetID: prepared.budgetID,
            month: loaded.selectedMonth,
            actionSource: .shortcuts,
            didAssign: {}
        )
        return savedCategory(before, in: saved, assigned: amountMinorUnits, currency: prepared.currency)
    }

    @MainActor
    private static func category(_ id: String, in loaded: LoadedBudgetMonth) throws -> CategoryEntity {
        guard let category = PreparedBudget.categories(in: loaded).first(where: { $0.id == id })
        else { throw ShortcutsError.categoryNotFound }
        return category
    }

    @MainActor
    private static func savedCategory(
        _ before: CategoryEntity, in saved: LoadedBudgetMonth?,
        assigned: Int? = nil, currency: BudgetCurrency? = nil
    ) -> CategoryEntity {
        if let saved, let updated = try? category(before.id, in: saved) { return updated }
        var result = before
        result.available = nil
        result.balance = nil
        result.spent = nil
        result.received = nil
        result.budgeted = assigned.map { ShortcutMoney.intentAmount(minorUnits: $0, currency: currency) }
        return result
    }

    // A context change after commitment still returns the saved fallback.
    @MainActor
    private static func committedMonth(
        in prepared: PreparedBudget,
        save: @MainActor () async throws -> LoadedBudgetMonth?
    ) async throws -> LoadedBudgetMonth? {
        try prepared.requireCurrent()
        let month = try await save()
        do {
            try prepared.requireCurrent()
            return month
        } catch {
            return nil
        }
    }
}
