import Foundation
import Observation

@MainActor
@Observable
final class BudgetMonthCacheState {
    fileprivate(set) var availableMonths: [String]?
    // Keep the selection and currency for recovery, but never seed a screen with stale balances.
    fileprivate(set) var loaded: LoadedBudgetMonth? {
        didSet { isInvalidated = false }
    }
    fileprivate var isInvalidated = false
    var current: LoadedBudgetMonth? { isInvalidated ? nil : loaded }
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
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let identity = try await BudgetModeSQL.fetchBudgetModeIdentity(in: opening.database)
        try store.requireSyncSession(database: opening.database, budgetID: budgetID, generation: opening.generation)
        return identity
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
        guard revision == store.cachePublicationRevision, cache.listReads.accept(ticket) else {
            if let current = cache.availableMonths { return current }
            throw CancellationError()
        }
        cache.availableMonths = months
        return months
    }

    func beginSelection(in opening: BudgetSession) -> (ticket: Int, revision: UInt64) {
        (opening.budgetMonth.selectionReads.begin(), store.cacheCoherence.revisions.latest)
    }

    func selectMonth(
        _ month: String, in opening: BudgetSession, request: (ticket: Int, revision: UInt64)
    ) async throws -> LoadedBudgetMonth {
        try store.requireSyncSession(database: opening.database, budgetID: opening.budgetID, generation: opening.generation)
        var loaded = try await store.readBudgetMonth(budgetID: opening.budgetID, month: month)
        try store.requireSyncSession(database: opening.database, budgetID: opening.budgetID, generation: opening.generation)
        loaded.changeRevision = request.revision
        if opening.budgetMonth.selectionReads.accept(request.ticket) {
            opening.budgetMonth.loaded = loaded
        }
        return loaded
    }

    /// A missing month signals a pending refresh. Only an unchanged category
    /// outline or name skips the attached tail entirely.
    func reloadAfterSave(_ month: String, in opening: BudgetSession, change: BudgetDataChange?) async -> LoadedBudgetMonth? {
        let database = opening.database
        let budgetID = opening.budgetID
        guard store.ownsSyncSession(database: database, budgetID: budgetID, generation: opening.generation) else { return nil }
        if let change, await store.finishCommittedWrite(database: database, budgetID: budgetID, change: change) != nil {
            return nil
        }
        do {
            try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
            return try await readBudgetMonth(budgetID: budgetID, month: month, allowingFallback: false)
        } catch {
            return nil
        }
    }

    func readBudgetMonth(budgetID: String, month: String, allowingFallback: Bool) async throws -> LoadedBudgetMonth {
        let revision = store.cacheCoherence.revisions.latest
        var loaded = try await store.readBudgetMonth(budgetID: budgetID, month: month, allowingFallback: allowingFallback)
        loaded.changeRevision = revision
        return loaded
    }

    func currentBudgetMonth(
        budgetID: String,
        preferredMonth: String
    ) async throws -> LoadedBudgetMonth {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let request = beginSelection(in: opening)
        let cache = opening.budgetMonth
        let listTicket = cache.listReads.begin()
        var loaded = try await store.readBudgetMonth(budgetID: budgetID, month: preferredMonth, allowingFallback: true)
        try store.requireSyncSession(database: opening.database, budgetID: budgetID, generation: opening.generation)
        loaded.changeRevision = request.revision
        // Neither order advances if a newer list or an explicit selection already won.
        var listReads = cache.listReads
        if listReads.accept(listTicket), cache.selectionReads.accept(request.ticket) {
            cache.listReads = listReads
            cache.loaded = loaded
            cache.availableMonths = loaded.availableMonths
        }
        return loaded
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
        try await moveMoneyWithReceipt(
            expectedMode: expectedMode, commands: commands, budgetID: budgetID, month: month,
            actionSource: actionSource, didMove: didMove
        ).month
    }

    /// The commit decides how much was available. Its result survives a missed refresh.
    func moveMoneyWithReceipt(
        expectedMode: BudgetModeIdentity?,
        commands: [BudgetMoveMoneyCommand],
        budgetID: String,
        month: String,
        actionSource: BudgetActionSource,
        didMove: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> (month: LoadedBudgetMonth?, moves: [BudgetMoveMoneyCommand]) {
        let database = try store.requireDatabase(for: budgetID)
        let generation = store.budgetSessionGeneration
        let mode = try await BudgetModeSQL.requireBudgetMode(expectedMode, in: database)
        #if DEBUG
        await store.testSeams?.userActionBeforeCommitHook?()
        #endif
        let commit = try await database.commitUserActionPlan(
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
                outcome: resolved
            )
        }
        await didMove()
        let refreshed = await store.finishDurableBudgetWrite(
            database: database,
            budgetID: budgetID,
            generation: generation,
            change: commit.change,
            month: month
        )
        return (refreshed, commit.outcome)
    }

    func setCategoryCarryoverAndRefresh(expectedMode: BudgetModeIdentity? = nil,
        categoryID: String,
        carryover: Bool,
        budgetID: String,
        startMonth: String,
        didSetCarryover: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> LoadedBudgetMonth? {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let database = opening.database
        let mode = try await BudgetModeSQL.requireBudgetMode(expectedMode, in: database)
        let change = try await commitCarryover(
            .category(categoryID), carryover: carryover, startMonth: startMonth, expectedMode: mode, in: database
        )
        await didSetCarryover()
        return await reloadAfterSave(startMonth, in: opening, change: change)
    }

    func setAllExpenseCategoryCarryoverAndRefresh(expectedMode: BudgetModeIdentity? = nil,
        carryover: Bool,
        budgetID: String,
        startMonth: String
    ) async throws -> LoadedBudgetMonth? {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let database = opening.database
        let mode = try await BudgetModeSQL.requireBudgetMode(expectedMode, in: database)
        let change = try await commitCarryover(
            .allExpenses, carryover: carryover, startMonth: startMonth, expectedMode: mode, in: database
        )
        return await reloadAfterSave(startMonth, in: opening, change: change)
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
    ) async throws -> LoadedBudgetMonth? {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let database = opening.database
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
        return await reloadAfterSave(month, in: opening, change: change)
    }

    func setCategoryGroupHiddenAndRefresh(
        groupID: String,
        hidden: Bool,
        budgetID: String,
        month: String,
        didUpdate: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> LoadedBudgetMonth? {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let database = opening.database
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
        return await reloadAfterSave(month, in: opening, change: change)
    }

    // BudgetRepositoryProtocol witness; records the gesture with a UI source.
    func applyBudgetTemplateAndRefresh(expectedMode: BudgetModeIdentity? = nil,
        command: BudgetTemplateCommand,
        budgetID: String,
        month: String,
        didApply: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> LoadedBudgetMonth? {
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
    ) async throws -> LoadedBudgetMonth? {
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
    ) async throws -> LoadedBudgetMonth? {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let database = opening.database
        if let reviewRevision, reviewRevision.sessionGeneration != opening.generation {
            throw LocalFirstError.budgetTemplateReviewStale
        }
        // Only persisted facts participate in SQLite's atomic revision check.
        var storageRevision = reviewRevision
        storageRevision?.sessionGeneration = nil
        let mode = try await BudgetModeSQL.requireBudgetMode(expectedMode, in: database)
        #if DEBUG
        await store.testSeams?.userActionBeforeCommitHook?()
        #endif
        let change = try await database.commitUserActionPlan(
            source: actionSource,
            expectedMode: reviewRevision?.modeIdentity ?? mode,
            expectedTemplateReviewRevision: storageRevision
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
        return await reloadAfterSave(month, in: opening, change: change)
    }
}

extension BudgetWorkflows: BudgetRepositoryProtocol {}

extension BudgetWorkflows: BudgetCacheOwner {
    func invalidateCaches(_ caches: Set<BudgetCache>, in opening: BudgetSession) {
        let cache = opening.budgetMonth
        if caches.contains(.monthList) { cache.availableMonths = nil }
        if caches.contains(.budgetMonth) {
            cache.readGeneration &+= 1
            cache.isInvalidated = true
        }
        store.transactionFeedCache.invalidateBudgetFeeds(caches, in: opening)
    }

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
        try await store.transactionFeedCache.republishFeeds(
            categories: caches.contains(.categoryFeeds),
            uncategorized: caches.contains(.uncategorizedFeeds),
            in: opening
        )
        guard caches.contains(.budgetMonth),
              let selected = cache.loaded?.selectedMonth else { return }
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
        let loaded = try await store.readBudgetMonth(budgetID: budgetID, month: selected)
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
        guard cache.loaded?.selectedMonth == selected else { return }
        cache.loaded = loaded
    }
}
