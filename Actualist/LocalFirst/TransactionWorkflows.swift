import Foundation

/// The stable transaction repository adapts feed requests to typed keys
/// and owns transaction writes and editor reads.
@MainActor
final class TransactionWorkflows {
    private unowned let store: LocalFirstActualStore

    init(store: LocalFirstActualStore) {
        self.store = store
    }

    func cachedTransactions(
        budgetID: String,
        scope: TransactionQueryScope,
        query: TransactionFeedQuery
    ) -> LoadedAccountTransactions? {
        let key = TransactionFeedCacheKey(budgetID: budgetID, queryScope: scope, query: query)
        return store.transactionFeedCache.cachedPage(for: key)
    }

    func refreshTransactions(
        budgetID: String,
        scope: TransactionQueryScope,
        query: TransactionFeedQuery
    ) async throws {
        let key = TransactionFeedCacheKey(budgetID: budgetID, queryScope: scope, query: query)
        try await store.transactionFeedCache.refresh(key)
    }

    func loadOlderTransactions(
        budgetID: String,
        scope: TransactionQueryScope,
        query: TransactionFeedQuery
    ) async throws {
        let key = TransactionFeedCacheKey(budgetID: budgetID, queryScope: scope, query: query)
        try await store.transactionFeedCache.loadOlder(key)
    }

    func transactionPage(
        budgetID: String,
        scope: TransactionQueryScope,
        query: TransactionFeedQuery,
        limit: Int,
        offset: Int
    ) async throws -> LoadedAccountTransactions {
        let key = TransactionFeedCacheKey(budgetID: budgetID, queryScope: scope, query: query)
        return try await store.transactionFeedCache.page(key, limit: limit, offset: offset)
    }

    func invalidateTransactionFeedCaches(budgetID: String) {
        guard let opening = store.session, opening.budgetID == budgetID else { return }
        store.transactionFeedCache.invalidatePages(in: opening)
    }

    /// `transactionID` is chosen once per editor presentation so a retried save
    /// is idempotent: when that row already exists (live or tombstoned) the
    /// commit writes nothing and the call succeeds. `nil` mints a fresh id.
    func createTransactionAndRefresh(
        _ draft: TransactionDraft,
        budgetID: String,
        transactionID callerTransactionID: String? = nil,
        actionSource: BudgetActionSource = .ui,
        requiresLiveReferences: Bool = false,
        didCreate: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> TransactionMutationResult {
        let database = try store.requireDatabase(for: budgetID)
        let generation = store.budgetSessionGeneration
        let (scheduled, skippedRule) = try await ScheduleSQL.resolveDraftSchedule(draft, in: database)
        var resolved = scheduled
        if scheduled.isTransfer, let payeeID = scheduled.payeeID {
            resolved.isTransfer = try await TransferSQL.transferAccountID(ifPayee: payeeID, requiresTransfer: true, in: database) != nil
        }
        let draft = resolved
        let transactionID = callerTransactionID ?? UUID().uuidString
        var builder = LocalFirstSyncMessageBuilder()
        let payeeResolution = try await resolvePayeeIfNeeded(
            draft: draft, validatesPayeeAtCommit: requiresLiveReferences,
            database: database,
            builder: &builder
        )

        let transactionMessages: [ActualSyncDecodedMessage]
        var changedAccounts = [draft.accountID]
        var affectedTransactionIDs = [transactionID]
        var graph: BudgetTransactionGraph = .simple
        var editedIDs: Set = [transactionID]
        if draft.isTransfer {
            guard let payeeID = payeeResolution.payeeID else {
                throw LocalFirstError.invalidLocalWrite("missing payee")
            }
            let transfer = try await TransactionCreationSQL.createTransferTransactionMessages(
                draft: draft,
                sourceTransactionID: transactionID,
                payeeID: payeeID,
                builder: &builder,
                in: database
            )
            transactionMessages = transfer.messages
            changedAccounts.append(transfer.destinationAccountID)
            affectedTransactionIDs.append(transfer.pairedTransactionID)
            graph = .transfer(pairedID: transfer.pairedTransactionID)
        } else if draft.isSplit {
            let split = try await SplitFamilySQL.createSplitFamilyWrite(
                draft: draft,
                parentTransactionID: transactionID,
                payeeID: payeeResolution.payeeID,
                builder: &builder,
                in: database
            )
            transactionMessages = split.messages
            changedAccounts.append(contentsOf: split.affectedAccountIDs)
            affectedTransactionIDs = split.affectedTransactionIDs
            editedIDs = split.editedTransactionIDs
            let childIDs = split.affectedTransactionIDs.filter { $0 != transactionID }
            graph = .split(childIDs: childIDs)
        } else {
            transactionMessages = try await TransactionCreationSQL.createSimpleTransactionMessages(
                draft,
                transactionID: transactionID,
                payeeID: payeeResolution.payeeID,
                builder: &builder,
                in: database
            )
        }

        let learningIDs = transactionMessages.categoryAssignedIDs(among: editedIDs)
        let typedPayeeName = trimmedPayeeName(draft.payeeName)
        let creation = PendingPayeeCreation(
            payeeID: payeeResolution.payeeID, name: typedPayeeName, messages: payeeResolution.messages
        )
        let finalGraph = graph
        let finalAffectedIDs = affectedTransactionIDs
        let absence = callerTransactionID.map { TransactionCreationSQL.TransactionIDAbsence(transactionID: $0) }
        #if DEBUG
        await store.testSeams?.userActionBeforeCommitHook?()
        #endif
        let commit = try await database.commitUserActionPlan(source: actionSource) { database, db in
            if let absence, try absence.isViolated(in: database, db: db) {
                return UserActionPlan(drafts: [], descriptor: nil, outcome: true)
            }
            // A payee another writer created with this name since resolution
            // is reused instead of creating a duplicate (5.2b).
            let settled = try PayeeSQL.settlePayeeCreation(
                resolvedPayeeID: payeeResolution.payeeID, creation: creation, in: database, db: db
            )
            if requiresLiveReferences {
                try TransactionCreationSQL.validateLiveReferences(
                    draft: draft, existingPayeeID: settled.createdPayeeID == nil ? settled.payeeID : nil,
                    in: database, db: db
                )
            }
            let settledTransactionMessages: [ActualSyncDecodedMessage]
            if let built = payeeResolution.payeeID, let final = settled.payeeID {
                settledTransactionMessages = PayeeSQL.retargetingPayee(
                    transactionMessages, from: built, to: final
                )
            } else {
                settledTransactionMessages = transactionMessages
            }
            return UserActionPlan(
                drafts: settled.creationMessages + settledTransactionMessages,
                descriptor: .createTransaction(CreateTransactionDescriptor(
                    month: draft.month.rawValue,
                    amount: draft.amountMinorUnits,
                    payeeName: typedPayeeName,
                    categoryID: draft.categoryID,
                    primaryTransactionID: transactionID,
                    transactionIDs: finalAffectedIDs,
                    graph: finalGraph,
                    createdPayeeID: settled.createdPayeeID
                )),
                learningTransactionIDs: learningIDs,
                outcome: false
            )
        }
        let alreadyCommitted = commit.outcome
        await didCreate()

        let uniqueAccounts = Array(Set(changedAccounts))
        let tail = await store.finishDurableWrite(
            database: database,
            budgetID: budgetID,
            generation: generation,
            change: commit.change.adding(accountIDs: uniqueAccounts)
        )
        return TransactionMutationResult(
            ok: true,
            changed: ChangedResources(
                accounts: uniqueAccounts,
                months: [draft.month.rawValue],
                transactions: [transactionID]
            ),
            refreshPending: tail.refreshPending, skippedUnsupportedRule: skippedRule && !alreadyCommitted
        )
    }

    func updateTransactionAndRefresh(
        _ transactionID: String,
        with draft: TransactionDraft,
        budgetID: String,
        originalAccountID: String,
        originalMonth: String,
        reconciliationAuthorization: ReconciledTransactionMutationAuthorization? = nil,
        baseline: ActualTransaction? = nil,
        actionSource: BudgetActionSource = .ui,
        didUpdate: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> TransactionMutationResult {
        let database = try store.requireDatabase(for: budgetID)
        let generation = store.budgetSessionGeneration
        let (draft, skippedRule) = try await ScheduleSQL.resolveDraftSchedule(
            draft,
            existingTransactionID: transactionID,
            in: database
        )
        var builder = LocalFirstSyncMessageBuilder()
        let payeeResolution = try await resolvePayeeIfNeeded(
            draft: draft,
            database: database,
            builder: &builder
        )
        let typedPayeeName = trimmedPayeeName(draft.payeeName)
        let creation = PendingPayeeCreation(
            payeeID: payeeResolution.payeeID, name: typedPayeeName, messages: payeeResolution.messages
        )
        let payeeBuilder = builder
        #if DEBUG
        await store.testSeams?.userActionBeforeCommitHook?()
        #endif
        // The existing row, its family and the History decision are read inside
        // the write transaction so a remote edit that landed since the editor
        // opened is not judged against stale state.
        let committed = try await database.commitUserActionPlan(
            source: actionSource,
            reconciledMutationPrecondition: ReconciledTransactionMutationPrecondition(
                transactionID: transactionID,
                authorization: reconciliationAuthorization
            )
        ) { database, db in
            var builder = payeeBuilder
            let settled = try PayeeSQL.settlePayeeCreation(
                resolvedPayeeID: payeeResolution.payeeID, creation: creation, in: database, db: db
            )
            let resolvedPayeeID = settled.payeeID
            let createdPayeeID = settled.createdPayeeID
            let existing = try TransactionReadSQL.fetchTransaction(id: transactionID, in: database, db: db)
            let existingState = try TransactionEditSQL.existingTransactionState(
                id: transactionID,
                columns: try TransactionRowColumns.resolve(in: database, db: db),
                in: database,
                db: db
            )
            let update = try TransactionEditSQL.updateTransactionMessages(
                transactionID: transactionID,
                draft: draft,
                payeeID: resolvedPayeeID,
                reconciliationAuthorization: reconciliationAuthorization,
                baseline: baseline,
                builder: &builder,
                in: database,
                db: db
            )
            let descriptor: BudgetActionDescriptor?
            let shouldRecord = existing.map {
                BudgetTransactionLogging.shouldRecordUpdate(
                    existing: $0,
                    draft: draft,
                    resolvedPayeeID: resolvedPayeeID
                )
            } ?? true
            if shouldRecord {
                descriptor = .editTransaction(EditTransactionDescriptor(
                    month: draft.month.rawValue,
                    payeeName: typedPayeeName ?? existing?.payeeName,
                    transactionID: transactionID,
                    affectedIDs: update.affectedTransactionIDs,
                    unsafeGraph: BudgetTransactionLogging.topologyChanged(
                        existing: existingState,
                        draft: draft,
                        primaryID: transactionID,
                        affectedIDs: update.affectedTransactionIDs
                    ),
                    createdPayeeID: createdPayeeID
                ))
            } else if let existing {
                let metadata = BudgetTransactionLogging.metadataChanges(existing: existing, draft: draft)
                descriptor = metadata.notes || metadata.cleared
                    ? .transactionMetadata(TransactionMetadataActionDescriptor(
                        month: draft.month.rawValue,
                        payeeName: typedPayeeName ?? existing.payeeName,
                        notesChanged: metadata.notes,
                        clearedChanged: metadata.cleared
                    ))
                    : nil
            } else {
                descriptor = nil
            }
            // loot-core learns only from an update whose diff carries a category.
            let learningIDs = update.messages.categoryAssignedIDs(among: update.editedTransactionIDs)
            return UserActionPlan(
                drafts: settled.creationMessages + update.messages,
                descriptor: descriptor,
                learningTransactionIDs: learningIDs,
                outcome: update
            )
        }
        let update = committed.outcome
        await didUpdate()

        let changedAccounts = Array(Set(update.affectedAccountIDs + [originalAccountID, draft.accountID]))
        let changedMonths = Array(Set([originalMonth, draft.month.rawValue]))
        let tail = await store.finishDurableWrite(
            database: database,
            budgetID: budgetID,
            generation: generation,
            change: committed.change.adding(accountIDs: changedAccounts)
        )
        return TransactionMutationResult(
            ok: true,
            changed: ChangedResources(
                accounts: changedAccounts,
                months: changedMonths,
                transactions: update.affectedTransactionIDs
            ),
            refreshPending: tail.refreshPending, skippedUnsupportedRule: skippedRule
        )
    }

    func categorizeTransactionAndRefresh(
        _ transaction: ActualTransaction,
        categoryID: String,
        budgetID: String,
        reconciliationAuthorizations: [String: ReconciledTransactionMutationAuthorization] = [:],
        actionSource: BudgetActionSource = .ui,
        didUpdate: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> TransactionMutationResult {
        try await categorize(
            [transaction], categoryID: categoryID, budgetID: budgetID, learnsCategory: true,
            reconciliationAuthorizations: reconciliationAuthorizations, actionSource: actionSource, didUpdate: didUpdate
        )
    }

    func categorizeTransactionsAndRefresh(
        _ transactions: [ActualTransaction],
        categoryID: String,
        budgetID: String,
        reconciliationAuthorizations: [String: ReconciledTransactionMutationAuthorization] = [:],
        actionSource: BudgetActionSource = .ui,
        didUpdate: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> TransactionMutationResult {
        try await categorize(
            transactions, categoryID: categoryID, budgetID: budgetID, learnsCategory: false,
            reconciliationAuthorizations: reconciliationAuthorizations, actionSource: actionSource, didUpdate: didUpdate
        )
    }

    /// Actual learns a payee's category from an edit of one row and nothing from a batch edit.
    private func categorize(
        _ transactions: [ActualTransaction],
        categoryID: String,
        budgetID: String,
        learnsCategory: Bool,
        reconciliationAuthorizations: [String: ReconciledTransactionMutationAuthorization],
        actionSource: BudgetActionSource,
        didUpdate: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> TransactionMutationResult {
        let selection = try CategorizeSelection(transactions, categoryID: categoryID)
        let database = try store.requireDatabase(for: budgetID)
        let generation = store.budgetSessionGeneration
        let learningIDs: Set<String> = learnsCategory ? Set(selection.transactionIDs) : []
        #if DEBUG
        await store.testSeams?.userActionBeforeCommitHook?()
        #endif
        let change = try await database.commitUserActionPlan(source: actionSource) { database, db in
            var builder = LocalFirstSyncMessageBuilder()
            var messages: [ActualSyncDecodedMessage] = []
            for transactionID in selection.transactionIDs {
                messages += try TransactionEditSQL.categorizeTransactionMessages(
                    transactionID: transactionID,
                    categoryID: categoryID,
                    reconciliationAuthorization: reconciliationAuthorizations[transactionID],
                    builder: &builder,
                    in: database,
                    db: db
                )
            }
            return UserActionPlan(
                drafts: messages,
                descriptor: selection.descriptor,
                learningTransactionIDs: learningIDs,
                outcome: ()
            )
        }.change
        await didUpdate()
        let tail = await store.finishDurableWrite(
            database: database,
            budgetID: budgetID,
            generation: generation,
            change: change.adding(accountIDs: selection.accountIDs)
        )
        return TransactionMutationResult(
            ok: true,
            changed: ChangedResources(
                accounts: selection.accountIDs,
                months: selection.monthIDs,
                transactions: selection.transactionIDs.sorted()
            ),
            refreshPending: tail.refreshPending
        )
    }

    func deleteTransactionAndRefresh(
        _ transaction: ActualTransaction,
        budgetID: String,
        reconciliationAuthorization: ReconciledTransactionMutationAuthorization? = nil,
        actionSource: BudgetActionSource = .ui,
        didDelete: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> TransactionMutationResult {
        guard let transactionID = transaction.id, !transactionID.isEmpty else {
            throw LocalFirstError.invalidLocalWrite("missing transaction")
        }
        guard let monthID = transaction.date.actualYearMonth else {
            throw LocalFirstError.invalidLocalWrite("invalid transaction date")
        }

        let database = try store.requireDatabase(for: budgetID)
        let generation = store.budgetSessionGeneration
        let amount = transaction.amount ?? 0
        let payeeName = transaction.payeeName
        let categoryID = transaction.category
        #if DEBUG
        await store.testSeams?.userActionBeforeCommitHook?()
        #endif
        let committed = try await database.commitUserActionPlan(
            source: actionSource,
            reconciledMutationPrecondition: ReconciledTransactionMutationPrecondition(
                transactionID: transactionID,
                authorization: reconciliationAuthorization
            )
        ) { database, db in
            var builder = LocalFirstSyncMessageBuilder()
            let delete = try TransactionEditSQL.deleteTransactionMessages(
                transactionID: transactionID,
                reconciliationAuthorization: reconciliationAuthorization,
                builder: &builder,
                in: database,
                db: db
            )
            let existingState = try TransactionEditSQL.existingTransactionState(
                id: transactionID,
                columns: try TransactionRowColumns.resolve(in: database, db: db),
                in: database,
                db: db
            )
            let graph: BudgetTransactionGraph
            if existingState.isParent {
                graph = .split(childIDs: existingState.childIDs)
            } else if let pairedID = existingState.transferID {
                graph = .transfer(pairedID: pairedID)
            } else {
                graph = .simple
            }
            return UserActionPlan(
                drafts: delete.messages,
                descriptor: .deleteTransaction(DeleteTransactionDescriptor(
                    month: monthID,
                    amount: amount,
                    payeeName: payeeName,
                    categoryID: categoryID,
                    transactionIDs: delete.affectedTransactionIDs,
                    graph: graph
                )),
                outcome: delete
            )
        }
        let delete = committed.outcome
        await didDelete()

        let changedAccounts = Array(Set(delete.affectedAccountIDs + [transaction.account]))
        let tail = await store.finishDurableWrite(
            database: database,
            budgetID: budgetID,
            generation: generation,
            change: committed.change.adding(accountIDs: changedAccounts)
        )
        return TransactionMutationResult(
            ok: true,
            changed: ChangedResources(
                accounts: changedAccounts,
                months: [monthID],
                transactions: delete.affectedTransactionIDs
            ),
            refreshPending: tail.refreshPending
        )
    }

    private func resolvePayeeIfNeeded(
        draft: TransactionDraft,
        validatesPayeeAtCommit: Bool = false,
        database: BudgetDatabase,
        builder: inout LocalFirstSyncMessageBuilder
    ) async throws -> (payeeID: String?, messages: [ActualSyncDecodedMessage]) {
        let trimmedName = draft.payeeName.trimmingCharacters(in: .whitespacesAndNewlines)
        // Actual saves a transaction without a payee; a transfer is the payee, so it needs one.
        if (draft.payeeID ?? "").isEmpty && trimmedName.isEmpty && !draft.isTransfer {
            return (nil, [])
        }
        if !validatesPayeeAtCommit, let selectedPayeeID = draft.payeeID, !selectedPayeeID.isEmpty {
            try await TransactionCreationSQL.requireLivePayee(selectedPayeeID, in: database)
        }
        let resolved = try await TransactionCreationSQL.resolveOrCreatePayeeMessages(
            selectedPayeeID: draft.payeeID,
            payeeName: draft.payeeName,
            builder: &builder,
            in: database
        )
        return (resolved.payeeID, resolved.messages)
    }

    private func trimmedPayeeName(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func fetchTransaction(budgetID: String, id: String) async throws -> ActualTransaction? {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let transaction = try await TransactionReadSQL.fetchTransaction(id: id, in: opening.database)
        try store.requireSyncSession(database: opening.database, budgetID: budgetID, generation: opening.generation)
        return transaction
    }

    func sharedTransactionLookup(budgetID: String, id: String) async throws -> SharedTransactionLookup {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let lookup = try await TransactionReadSQL.sharedTransactionLookup(id: id, in: opening.database)
        try store.requireSyncSession(database: opening.database, budgetID: budgetID, generation: opening.generation)
        return lookup
    }

    func cachedCategoryTransactions(
        budgetID: String,
        categoryID: String,
        month: String
    ) -> LoadedAccountTransactions? {
        store.transactionFeedCache.cachedCategory(.init(budgetID: budgetID, categoryID: categoryID, month: month))
    }

    func cachedUncategorizedTransactions(
        budgetID: String,
        month: String
    ) -> LoadedUncategorizedTransactions? {
        store.transactionFeedCache.cachedUncategorized(.init(budgetID: budgetID, month: month))
    }

    func refreshCategoryTransactions(
        budgetID: String,
        categoryID: String,
        month: String
    ) async throws {
        try await store.transactionFeedCache.refreshCategory(.init(budgetID: budgetID, categoryID: categoryID, month: month))
    }

    func uncategorizedTransactions(
        budgetID: String,
        month: String
    ) async throws -> LoadedUncategorizedTransactions {
        try await store.transactionFeedCache.uncategorized(.init(budgetID: budgetID, month: month))
    }

    func editorOptions(budgetID: String, month: String) async throws -> TransactionEditorOptions {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let monthGraph = try await BudgetMonthSQL.fetchBudgetMonth(month: month, in: opening.database)
        let accounts = try await AccountSQL.fetchAccounts(in: opening.database)
        let payees = try await PayeeSQL.fetchPayees(in: opening.database)
        try store.requireSyncSession(database: opening.database, budgetID: budgetID, generation: opening.generation)
        return TransactionEditorOptions(
            accounts: accounts,
            categories: editorVisibleCategories(from: monthGraph),
            categoryGroups: monthGraph.editorCategoryGroups(currency: store.budgetCurrency(budgetID: budgetID)),
            payees: payees
        )
    }

    func editorVisibleCategories(from month: BudgetMonth) -> [ActualCategory] {
        month.categoryGroups.flatMap { group in
            BudgetCategoryVisibility.visibleCategories(in: group).compactMap { category in
                ActualCategory(
                    id: category.id,
                    name: category.name,
                    isIncome: category.isIncome,
                    hidden: category.hidden,
                    groupID: category.groupID
                )
            }
        }
    }

    /// Actual's running-balance preferences (`RunningBalancePreference`), so
    /// the setting follows the budget to both web layouts. The current column
    /// layout is read inside the commit. Last write wins; History records nothing.
    func setShowsRunningBalance(budgetID: String, accountID: String, enabled: Bool) async throws {
        let database = try store.requireDatabase(for: budgetID)
        let written = try await database.commitSyncedPreferences(
            reading: RunningBalancePreference.keys(accountID: accountID)
        ) { stored in
            RunningBalancePreference.writes(
                enabled: enabled,
                accountID: accountID,
                current: RunningBalancePreference.values(stored, accountID: accountID)
            )
        }
        guard written.appliedCount > 0 else { return }
        await store.finishCommittedWrite(database: database, budgetID: budgetID, change: written.change)
    }

    func previewRules(for draft: TransactionDraft, budgetID: String) async throws -> TransactionRulePreview {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let preview = try await RulePreviewSQL.previewRules(for: draft, in: opening.database)
        try store.requireSyncSession(database: opening.database, budgetID: budgetID, generation: opening.generation)
        return preview
    }
}

extension TransactionWorkflows: TransactionRepositoryProtocol {
    func createTransactionAndRefresh(
        _ draft: TransactionDraft,
        budgetID: String,
        transactionID: String?,
        actionSource: BudgetActionSource,
        didCreate: @escaping @MainActor @Sendable () async -> Void
    ) async throws -> TransactionMutationResult {
        try await createTransactionAndRefresh(
            draft, budgetID: budgetID, transactionID: transactionID, actionSource: actionSource,
            requiresLiveReferences: false, didCreate: didCreate
        )
    }
}

extension TransactionWorkflows: BudgetCacheOwner {
    func invalidateCaches(_ caches: Set<BudgetCache>, in opening: BudgetSession) {
        store.transactionFeedCache.invalidatePages(in: opening)
    }

    /// Refreshes every loaded account and Spending page, and the feeds of the
    /// accounts the change names (`BudgetDataChange.accountIDs`).
    func refreshCaches(_ caches: Set<BudgetCache>, after change: BudgetDataChange, database: BudgetDatabase, budgetID: String) async throws {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
        try await store.transactionFeedCache.refreshLoadedPages(in: opening, accountIDs: change.accountIDs)
    }
}
