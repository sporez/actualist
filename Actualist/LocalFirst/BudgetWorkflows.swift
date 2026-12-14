import Foundation

/// The budget month on the store: assign and move money, category carryover
/// and visibility, and applying a template, each with the reload that follows,
/// plus the month selection and mode reads. The money gestures commit with
/// their action-log row in one transaction; the default source is `.ui`, while
/// Shortcuts passes `.shortcuts`. The store owns it; the month cache and its
/// read machinery stay on the store, which notes, launch and Shortcuts also
/// use. It refreshes the month, the months list and the category and
/// uncategorized feeds after a change.
@MainActor
final class BudgetWorkflows {
    // The store creates this lazily and keeps it for its whole life, so the
    // store outlives every holder of it.
    private unowned let store: LocalFirstActualStore

    init(store: LocalFirstActualStore) {
        self.store = store
    }

    func budgetModeIdentity(budgetID: String) async throws -> BudgetModeIdentity? {
        let database = try store.requireDatabase(for: budgetID)
        return try await BudgetModeSQL.fetchBudgetModeIdentity(in: database)
    }

    func currentBudgetMonth(
        budgetID: String,
        preferredMonth: String
    ) async throws -> LoadedBudgetMonth {
        let months = try await store.availableMonths(budgetID: budgetID)
        let tracking = try await LaunchSignpost.measure(LaunchStage.budgetModeLookup) {
            try await store.requireDatabase(for: budgetID).isTrackingBudget()
        }
        let selected = tracking || months.contains(preferredMonth) ? preferredMonth : (months.last ?? preferredMonth)
        return try await store.budgetMonth(budgetID: budgetID, selectedMonth: selected)
    }

    func budgetMonth(budgetID: String, selectedMonth: String) async throws -> LoadedBudgetMonth {
        try await store.budgetMonth(budgetID: budgetID, selectedMonth: selectedMonth)
    }

    func assignCategoryBudgetAndRefresh(expectedMode: BudgetModeIdentity? = nil,
        categoryID: String,
        budgeted: Int,
        budgetID: String,
        month: String,
        actionSource: BudgetActionSource = .ui,
        didAssign: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> LoadedBudgetMonth? {
        let database = try store.requireDatabase(for: budgetID)
        let generation = store.budgetSessionGeneration
        let mode = try await BudgetModeSQL.requireBudgetMode(expectedMode, in: database)
        var builder = LocalFirstSyncMessageBuilder()
        let messages = try await BudgetAssignmentSQL.assignCategoryBudgetMessages(
            categoryID: categoryID,
            budgeted: budgeted,
            month: month,
            builder: &builder,
            in: database
        )

        let change = try await database.commitUserAction(
            messages,
            descriptor: .assign(month: month, categoryID: categoryID, budgeted: budgeted),
            source: actionSource,
            expectedMode: mode
        ).change
        await didAssign()
        return await store.finishDurableBudgetWrite(
            database: database,
            budgetID: budgetID,
            generation: generation,
            change: change,
            month: month
        )
    }

    func moveMoneyAndRefresh(expectedMode: BudgetModeIdentity? = nil,
        commands: [BudgetMoveMoneyCommand],
        budgetID: String,
        month: String,
        actionSource: BudgetActionSource = .ui,
        didMove: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> LoadedBudgetMonth? {
        let database = try store.requireDatabase(for: budgetID)
        let generation = store.budgetSessionGeneration
        let mode = try await BudgetModeSQL.requireBudgetMode(expectedMode, in: database)
        #if DEBUG
        await store.testSeams?.userActionBeforeCommitHook?()
        #endif
        let change = try await database.commitUserActionPlan(
            source: actionSource,
            expectedMode: mode
        ) { database, db in
            var builder = LocalFirstSyncMessageBuilder()
            let resolved = try BudgetAssignmentSQL.resolvedMoveMoneyCommands(commands, month: month, in: database, db: db)
            return UserActionPlan(
                drafts: try BudgetAssignmentSQL.moveMoneyMessages(
                    commands: resolved,
                    month: month,
                    builder: &builder,
                    in: database,
                    db: db
                ),
                // A move limited to nothing records no History row; a transfer-available still writes its row.
                descriptor: resolved.allSatisfy { $0.amount == 0 } ? nil : .move(
                    month: month,
                    legs: resolved.filter { $0.amount > 0 }.map {
                        BudgetMoveLeg(
                            fromCategoryID: $0.fromCategoryID,
                            toCategoryID: $0.toCategoryID,
                            amount: $0.amount
                        )
                    }
                ),
                outcome: ()
            )
        }.change
        await didMove()
        return await store.finishDurableBudgetWrite(
            database: database,
            budgetID: budgetID,
            generation: generation,
            change: change,
            month: month
        )
    }

    func setCategoryCarryoverAndRefresh(expectedMode: BudgetModeIdentity? = nil,
        categoryID: String,
        carryover: Bool,
        budgetID: String,
        startMonth: String,
        didSetCarryover: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> LoadedBudgetMonth {
        let database = try store.requireDatabase(for: budgetID)
        let mode = try await BudgetModeSQL.requireBudgetMode(expectedMode, in: database)
        let change = try await commitCarryover(
            .category(categoryID), carryover: carryover, startMonth: startMonth, expectedMode: mode, in: database
        )
        await didSetCarryover()
        await store.finishCommittedWrite(database: database, budgetID: budgetID, change: change)
        return try await store.budgetMonth(budgetID: budgetID, selectedMonth: startMonth)
    }

    func setAllExpenseCategoryCarryoverAndRefresh(expectedMode: BudgetModeIdentity? = nil,
        carryover: Bool,
        budgetID: String,
        startMonth: String
    ) async throws -> LoadedBudgetMonth {
        let database = try store.requireDatabase(for: budgetID)
        let mode = try await BudgetModeSQL.requireBudgetMode(expectedMode, in: database)
        let change = try await commitCarryover(
            .allExpenses, carryover: carryover, startMonth: startMonth, expectedMode: mode, in: database
        )
        await store.finishCommittedWrite(database: database, budgetID: budgetID, change: change)
        return try await store.budgetMonth(budgetID: budgetID, selectedMonth: startMonth)
    }

    private func commitCarryover(
        _ scope: BudgetCarryoverSQL.Scope,
        carryover: Bool,
        startMonth: String,
        expectedMode: BudgetModeIdentity,
        in database: BudgetDatabase
    ) async throws -> BudgetDataChange {
        let currentMonth = YearMonth(date: Date()).rawValue
        return try await database.commitUserActionPlan(source: .ui, expectedMode: expectedMode) { database, db in
            try BudgetCarryoverSQL.carryoverPlan(
                scope: scope,
                carryover: carryover,
                startMonth: startMonth,
                horizon: .planned(currentMonth: currentMonth),
                in: database,
                db: db
            )
        }.change
    }

    func setCategoryHiddenAndRefresh(
        categoryID: String,
        hidden: Bool,
        budgetID: String,
        month: String,
        didUpdate: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> LoadedBudgetMonth {
        let database = try store.requireDatabase(for: budgetID)
        var builder = LocalFirstSyncMessageBuilder()
        let messages = try await CategorySQL.setCategoryHiddenMessages(
            categoryID: categoryID,
            hidden: hidden,
            builder: &builder,
            in: database
        )
        let change = try await messages.isEmpty
            ? .none : database.commitLocalSyncMessagesAndEnqueue(messages).change
        await didUpdate()
        await store.finishCommittedWrite(database: database, budgetID: budgetID, change: change)
        return try await store.budgetMonth(budgetID: budgetID, selectedMonth: month)
    }

    func setCategoryGroupHiddenAndRefresh(
        groupID: String,
        hidden: Bool,
        budgetID: String,
        month: String,
        didUpdate: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> LoadedBudgetMonth {
        let database = try store.requireDatabase(for: budgetID)
        var builder = LocalFirstSyncMessageBuilder()
        let messages = try await CategorySQL.setCategoryGroupHiddenMessages(
            groupID: groupID,
            hidden: hidden,
            builder: &builder,
            in: database
        )
        let change = try await messages.isEmpty
            ? .none : database.commitLocalSyncMessagesAndEnqueue(messages).change
        await didUpdate()
        await store.finishCommittedWrite(database: database, budgetID: budgetID, change: change)
        return try await store.budgetMonth(budgetID: budgetID, selectedMonth: month)
    }

    // BudgetRepositoryProtocol witness; records the gesture with a UI source.
    func applyBudgetTemplateAndRefresh(expectedMode: BudgetModeIdentity? = nil,
        command: BudgetTemplateCommand,
        budgetID: String,
        month: String,
        didApply: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> LoadedBudgetMonth {
        try await applyBudgetTemplateAndRefresh(reviewRevision: nil,
            expectedMode: expectedMode,
            command: command,
            budgetID: budgetID,
            month: month,
            actionSource: .ui,
            didApply: didApply
        )
    }

    func applyReviewedBudgetTemplateAndRefresh(
        reviewRevision: BudgetTemplateReviewRevision,
        command: BudgetTemplateCommand,
        budgetID: String,
        month: String,
        didApply: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> LoadedBudgetMonth {
        guard reviewRevision.month == month else {
            throw LocalFirstError.budgetTemplateReviewStale
        }
        return try await applyBudgetTemplateAndRefresh(
            reviewRevision: reviewRevision,
            expectedMode: nil,
            command: command,
            budgetID: budgetID,
            month: month,
            actionSource: .ui,
            didApply: didApply
        )
    }

    func applyBudgetTemplateAndRefresh(reviewRevision: BudgetTemplateReviewRevision? = nil,
        expectedMode: BudgetModeIdentity? = nil,
        command: BudgetTemplateCommand,
        budgetID: String,
        month: String,
        actionSource: BudgetActionSource,
        didApply: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> LoadedBudgetMonth {
        let database = try store.requireDatabase(for: budgetID)
        let mode = try await BudgetModeSQL.requireBudgetMode(expectedMode, in: database)
        #if DEBUG
        await store.testSeams?.userActionBeforeCommitHook?()
        #endif
        let change = try await database.commitUserActionPlan(
            source: actionSource,
            expectedMode: reviewRevision?.modeIdentity ?? mode,
            expectedTemplateReviewRevision: reviewRevision
        ) { database, db in
            var builder = LocalFirstSyncMessageBuilder()
            let result = try TemplateApplySQL.budgetTemplateApply(
                command: command,
                month: month,
                builder: &builder,
                in: database,
                db: db
            )
            // An apply that changes only goals is recorded too, so its undo can
            // put the goals back. One that changes nothing stored is not.
            return UserActionPlan(
                drafts: result.messages,
                descriptor: !result.changesStoredCells
                    ? nil
                    : .template(month: month, mode: command.mode, assignments: result.assignments, cells: result.cells),
                outcome: ()
            )
        }.change
        await didApply()
        await store.finishCommittedWrite(database: database, budgetID: budgetID, change: change)
        return try await store.budgetMonth(budgetID: budgetID, selectedMonth: month)
    }
}

extension BudgetWorkflows: BudgetRepositoryProtocol {}

extension BudgetWorkflows: BudgetCacheOwner {
    /// Clears the months list, replaces the loaded category and uncategorized
    /// feeds, then re-reads the selected month even for a backdated change:
    /// its balance can depend on any earlier rollover month. Open feeds
    /// observe these snapshots, so they are replaced, never evicted.
    func refreshCaches(
        _ caches: Set<BudgetCache>,
        after change: BudgetDataChange,
        database: BudgetDatabase,
        budgetID: String
    ) async throws {
        let generation = store.budgetSessionGeneration
        if caches.contains(.budgetMonth) { store.budgetReadGeneration &+= 1 }
        if caches.contains(.monthList) { store.monthsByBudget[budgetID] = nil }
        try await republishFeeds(
            categories: caches.contains(.categoryFeeds),
            uncategorized: caches.contains(.uncategorizedFeeds),
            database: database,
            budgetID: budgetID,
            generation: generation
        )
        guard caches.contains(.budgetMonth),
              let selected = store.loadedBudgetMonthsByBudget[budgetID]?.selectedMonth else { return }
        let loaded = try await store.readBudgetMonth(budgetID: budgetID, month: selected)
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
        guard store.loadedBudgetMonthsByBudget[budgetID]?.selectedMonth == selected else { return }
        store.loadedBudgetMonthsByBudget[budgetID] = loaded
        store.currencyByBudget[budgetID] = loaded.currency
    }

    /// One name-map read and one table read serve every cached feed.
    private func republishFeeds(
        categories: Bool,
        uncategorized: Bool,
        database: BudgetDatabase,
        budgetID: String,
        generation: Int
    ) async throws {
        let categoryScopes = categories
            ? store.categoryTransactionsByKey.keys.filter { $0.budgetID == budgetID } : []
        let uncategorizedMonths = uncategorized
            ? store.uncategorizedTransactionsByKey.keys.filter { $0.budgetID == budgetID }.map(\.month) : []
        guard !categoryScopes.isEmpty || !uncategorizedMonths.isEmpty else { return }
        let publicationRevision = store.cachePublicationRevision
        let maps = try await TransactionReadSQL.nameMaps(database)
        if !categoryScopes.isEmpty {
            let transactions = try await TransactionReadSQL.fetchTransactions(in: database)
            for scope in categoryScopes {
                try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
                store.transactions.publishCategoryTransactions(
                    budgetID: budgetID, categoryID: scope.categoryID, month: scope.month,
                    allTransactions: transactions, maps: maps
                )
            }
        }
        if !uncategorizedMonths.isEmpty {
            let rows = try await TransactionReadSQL.fetchUncategorizedTransactions(in: database)
            #if DEBUG
            await store.testSeams?.readPublicationHook?(.uncategorizedFeed)
            #endif
            for month in uncategorizedMonths {
                _ = try await store.transactions.publishUncategorizedTransactions(
                    database: database, budgetID: budgetID, month: month,
                    generation: generation, revision: publicationRevision, rows: rows, maps: maps
                )
            }
        }
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
    }
}
