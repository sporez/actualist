import Foundation

@MainActor
struct WatchTransactionReceiver {
    let session: ShortcutsBudgetSession

    func receive(_ request: WatchTransactionRequest) async -> WatchTransactionResult {
        let outcome: WatchTransactionResult.Outcome
        do {
            let prepared = try await session.prepare(
                access: .watch, matching: request.budgetID, fileID: request.budgetFileID
            )
            outcome = try await session.withExclusiveWrite(in: prepared) { budget in
                try await save(request, in: budget)
            }
        } catch {
            outcome = failure(ShortcutsError.mapping(error))
        }
        return WatchTransactionResult(requestID: request.id, outcome: outcome)
    }

    private func save(
        _ request: WatchTransactionRequest, in budget: PreparedBudget, retryAccountID: String? = nil
    ) async throws -> WatchTransactionResult.Outcome {
        let id = request.id.uuidString
        // Both channels can deliver the same request. Check inside the queue, before
        // consulting anything that may have changed since the first delivery.
        let lookup = try await budget.store.transactions.sharedTransactionLookup(budgetID: budget.budgetID, id: id)
        try budget.requireCurrent()
        switch lookup {
        case .deleted:
            return .saved(categoryName: nil)
        case .found(let row):
            return await saved(row, in: budget)
        case .missing:
            break
        }

        guard (1...WatchEntryDraft.maximumMinorUnits).contains(request.amountMinorUnits) else {
            throw ShortcutsError.amountInvalid
        }
        let zone = TimeZone(identifier: request.timeZoneIdentifier) ?? .autoupdatingCurrent
        let day = ActualDateOnly.dayID(from: request.createdAt, timeZone: zone)
        guard let date = ActualDateOnly.noonDate(fromDayID: day) else { throw ShortcutsError.writeFailed }
        let account = try await budget.accountForLogging(id: retryAccountID ?? request.accountID)
        let categoryID = account.offbudget ? nil : request.categoryID
        if let categoryID {
            guard let category = try await budget.store.watchSource.category(id: categoryID, budgetID: budget.budgetID),
                  (category.isIncome == true) == (request.direction == .income) else {
                throw ShortcutsError.categoryNotFound
            }
        }
        var payee: ActualPayee?
        if let payeeID = request.payeeID {
            payee = try await budget.store.watchSource.payee(id: payeeID, budgetID: budget.budgetID)
        }
        try budget.requireCurrent()
        let input = ShortcutTransactionCommand.LogInput(
            amountMinorUnits: request.amountMinorUnits, direction: request.direction == .expense ? .spend : .inflow,
            accountID: account.id, payeeID: payee?.id, payeeName: payee?.name ?? request.payeeName,
            categoryID: categoryID, date: date, transactionID: id
        )
        do {
            _ = try await ShortcutTransactionCommand.log(input, holdingWriteIn: budget, actionSource: .watch)
        } catch LocalFirstError.referencedRowUnavailable {
            // A remote change can land after validation. Reread once under the same
            // lock, keeping the chosen account even if it was the default.
            guard retryAccountID == nil else { throw ShortcutsError.budgetBusy }
            try budget.requireCurrent()
            try await budget.store.accounts.refreshAccountsWithBalances(budgetID: budget.budgetID)
            try budget.requireCurrent()
            return try await save(request, in: budget, retryAccountID: account.id)
        }
        // Rules can choose a different category. A failed reread cannot undo a durable save.
        let row = try? await budget.actualTransaction(id: id)
        return await saved(row, in: budget)
    }

    private func saved(_ row: ActualTransaction?, in budget: PreparedBudget) async -> WatchTransactionResult.Outcome {
        guard let id = row?.category, (try? budget.requireCurrent()) != nil,
              let category = try? await budget.store.watchSource.category(id: id, budgetID: budget.budgetID),
              (try? budget.requireCurrent()) != nil else { return .saved(categoryName: nil) }
        return .saved(categoryName: PrivacyDisplay.name(
            category.name, enabled: budget.appState.settings.randomizedDisplayValuesEnabled, kind: .category, id: id
        ))
    }

    private func failure(_ error: ShortcutsError) -> WatchTransactionResult.Outcome {
        switch error {
        case .budgetFileMissing where session.isDeviceLocked(), .noBudgetSelected where session.isSelectionUnreadable:
            .postponed(ShortcutsError.deviceLocked.localizedDescription)
        case .encryptedBudgetNeedsUnlock:
            session.isDeviceLocked() ? .postponed(error.localizedDescription) : .refused(error.localizedDescription)
        case .budgetBusy, .deviceLocked:
            .postponed(error.localizedDescription)
        case .noBudgetSelected:
            .refused("Open this entry's budget on your iPhone, then try again.")
        case .categoryNotFound:
            .refused("That category is no longer in this budget.")
        case .accountClosed, .accountNotFound, .defaultAccountMissing, .amountInvalid, .budgetFileMissing:
            .refused(error.localizedDescription)
        default:
            .refused(ShortcutsError.writeFailed.localizedDescription)
        }
    }
}
