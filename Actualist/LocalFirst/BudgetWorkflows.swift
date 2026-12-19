import Foundation
import Observation

@MainActor
@Observable
final class BudgetMonthCacheState {
    fileprivate(set) var availableMonths: [String]?
    fileprivate(set) var loaded: LoadedBudgetMonth?
    @ObservationIgnored fileprivate var listReads = CacheReadOrder()
    @ObservationIgnored fileprivate var selectionReads = CacheReadOrder()
    // A write between the financial and alert reads invalidates both, regardless of selection order.
    @ObservationIgnored fileprivate(set) var readGeneration = 0
}

/// The repository survives a switch. Each opening orders list reads and month selections independently.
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

    var cachedMonthCounts: (budgets: Int, months: Int) {
        guard let months = store.session?.budgetMonth.availableMonths else { return (0, 0) }
        return (1, months.count)
    }

    func installLaunchMonth(_ restored: LoadedBudgetMonth, in opening: BudgetSession) {
        // Observers of the list must already see the complete month and currency.
        let cache = opening.budgetMonth
        if cache.loaded == nil { cache.loaded = restored }
        if cache.availableMonths == nil { cache.availableMonths = restored.availableMonths }
    }

    func availableMonths(in opening: BudgetSession) async throws -> [String] {
        let cache = opening.budgetMonth
        if let months = cache.availableMonths { return months }
        let ticket = cache.listReads.begin()
        let revision = store.cachePublicationRevision
        let months = try await LaunchSignpost.measure(LaunchStage.budgetAvailableMonths) {
            try await BudgetMonthSQL.fetchAvailableMonths(in: opening.database)
        }
        #if DEBUG
        await store.testSeams?.readPublicationHook?(.availableMonths)
        #endif
        try store.requireSyncSession(database: opening.database, budgetID: opening.budgetID, generation: opening.generation)
        if revision == store.cachePublicationRevision, cache.listReads.accept(ticket) {
            cache.availableMonths = months
        }
        return months
    }

    func beginSelection(in opening: BudgetSession) -> (ticket: Int, revision: UInt64) {
        (opening.budgetMonth.selectionReads.begin(), store.cacheCoherence.revisions.latest)
    }

    func selectMonth(
        _ month: String, in opening: BudgetSession, request: (ticket: Int, revision: UInt64)
    ) async throws -> LoadedBudgetMonth {
        var loaded = try await store.readBudgetMonth(budgetID: opening.budgetID, month: month)
        try store.requireSyncSession(database: opening.database, budgetID: opening.budgetID, generation: opening.generation)
        loaded.changeRevision = request.revision
        if opening.budgetMonth.selectionReads.accept(request.ticket) {
            opening.budgetMonth.loaded = loaded
        }
        return loaded
    }

    func currentBudgetMonth(
        budgetID: String,
        preferredMonth: String
    ) async throws -> LoadedBudgetMonth {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let request = beginSelection(in: opening)
        let months = try await availableMonths(in: opening)
        let tracking = try await LaunchSignpost.measure(LaunchStage.budgetModeLookup) {
            try await opening.database.isTrackingBudget()
        }
        try store.requireSyncSession(database: opening.database, budgetID: budgetID, generation: opening.generation)
        let selected = tracking || months.contains(preferredMonth) ? preferredMonth : (months.last ?? preferredMonth)
        return try await selectMonth(selected, in: opening, request: request)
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
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let generation = opening.generation
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
        let cache = opening.budgetMonth
        if caches.contains(.budgetMonth) { cache.readGeneration &+= 1 }
        if caches.contains(.monthList) { cache.availableMonths = nil }
        try await republishFeeds(
            categories: caches.contains(.categoryFeeds),
            uncategorized: caches.contains(.uncategorizedFeeds),
            database: database,
            budgetID: budgetID,
            generation: generation
        )
        guard caches.contains(.budgetMonth),
              let selected = cache.loaded?.selectedMonth else { return }
        let loaded = try await store.readBudgetMonth(budgetID: budgetID, month: selected)
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
        guard cache.loaded?.selectedMonth == selected else { return }
        cache.loaded = loaded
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
