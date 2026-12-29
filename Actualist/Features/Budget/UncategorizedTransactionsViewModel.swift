import Foundation
import Observation

@MainActor
@Observable
final class UncategorizedTransactionsViewModel {
    var transactions: [ActualTransaction] = []
    var categoryNames: [String: String] = [:]
    var payeeNames: [String: String] = [:]
    var transferPayeeIDs: Set<String> = []
    var transferAccountIDsByPayeeID: [String: String] = [:]
    var offBudgetAccountIDs: Set<String> = []
    var categoryGroups: [TransactionEditorCategoryGroup] = []
    var isLoading = true
    var errorMessage: String?
    var categorizingTransactionID: String?
    var selectedTransactionIDs: Set<String> { Set(selectedRows.keys) }
    /// The selected rows as they were when they were selected. A reload does not touch them.
    private var selectedRows: [String: ActualTransaction] = [:]
    var isSelecting = false
    var isBulkCategorizing = false
    private(set) var hasLoadedSnapshot = false
    /// Only the newest `load` may publish, so an older one finishing last cannot win.
    @ObservationIgnored private var loadGeneration = OperationGeneration()
    @ObservationIgnored private var changes = BudgetChangeCursor()
    private(set) var reconciledCategorization: UncategorizedReconciledCategorization?
    /// Make Transfer for the selected rows, through the same flow as the registers. Idle otherwise.
    let transfer = TransactionBatchPresentation()

    private let sessionGeneration: Int

    init(sessionGeneration: Int, cachedSnapshot: LoadedUncategorizedTransactions? = nil) {
        self.sessionGeneration = sessionGeneration
        guard let cachedSnapshot else {
            return
        }
        apply(cachedSnapshot)
        hasLoadedSnapshot = true
        isLoading = false
    }

    var isCategorizing: Bool {
        categorizingTransactionID != nil || isBulkCategorizing || transfer.isBatchFlowActive
    }

    var selectedTransactions: [ActualTransaction] {
        transactions.filter(isSelected)
    }

    func isSelected(_ transaction: ActualTransaction) -> Bool {
        selectedRows[transaction.rowID] != nil
    }

    var canBeginSelection: Bool {
        transactions.filter(canCategorize).count >= 2 && !isCategorizing
    }

    var canSubmitSelection: Bool {
        !selectedTransactionIDs.isEmpty && !isCategorizing
    }

    var canMakeTransfer: Bool {
        isSelecting && !isCategorizing && TransferPairing.canLink(selectedTransactions)
    }

    var transactionGroups: [TransactionDateGroup] {
        TransactionGrouping.grouped(transactions)
    }

    func canCategorize(_ transaction: ActualTransaction) -> Bool {
        guard let transactionID = transaction.id,
              !transactionID.isEmpty,
              transaction.date.actualYearMonth != nil,
              transaction.subtransactions.isEmpty,
              !transaction.isParent,
              !offBudgetAccountIDs.contains(transaction.account) else {
            return false
        }

        guard let payeeID = transaction.payee,
              let destinationAccountID = transferAccountIDsByPayeeID[payeeID] else {
            return true
        }
        return offBudgetAccountIDs.contains(destinationAccountID)
    }

    func beginSelection() {
        guard canBeginSelection else {
            return
        }
        selectedRows = [:]
        isSelecting = true
    }

    func endSelection() {
        selectedRows = [:]
        isSelecting = false
    }

    func toggleSelection(_ transaction: ActualTransaction) {
        guard isSelecting, canCategorize(transaction), !isCategorizing else {
            return
        }
        if selectedRows.removeValue(forKey: transaction.rowID) == nil {
            selectedRows[transaction.rowID] = transaction
        }
    }

    enum CategorizationResult: Equatable {
        case failed
        case categorized(hasRemainingTransactions: Bool)

        var didChange: Bool {
            if case .categorized = self {
                return true
            }
            return false
        }

        var resolvedAll: Bool {
            self == .categorized(hasRemainingTransactions: false)
        }
    }

    /// The cache the sheet copies; it reloads when a change touches it.
    static let followedCaches: Set<BudgetCache> = [.uncategorizedFeeds]

    func load(month: String, using appState: AppState, keepingError: Bool = false) async {
        guard let budgetID = appState.settings.selectedBudgetID else {
            return
        }
        let repository = appState.transactionRepository
        changes.readStarting(latest: appState.localFirstStore.cacheCoherence.revisions.latest)
        await load(budgetID: budgetID, month: month, repository: repository, keepingError: keepingError)
    }

    /// Reloads once for a newer change than the list shows. A change that
    /// lands while the sheet categorizes waits for it: that write reads the
    /// remaining rows back, and one that fails follows the change itself.
    func followChange(
        _ revision: UInt64?, month: String, using appState: AppState, keepingError: Bool = false
    ) async {
        guard !isCategorizing, changes.isStale(revision) else { return }
        await load(month: month, using: appState, keepingError: keepingError)
    }

    /// Follows a change published while a categorization ran. `latestAtStart`
    /// is the published revision before it.
    private func followChanges(
        after result: CategorizationResult, latestAtStart: UInt64, month: String, using appState: AppState
    ) async {
        // The remaining rows were read after the write's own change was published.
        if result.didChange, errorMessage == nil {
            changes.ownWriteReturnedFreshValue(
                latestAtStart: latestAtStart, latest: appState.localFirstStore.cacheCoherence.revisions.latest
            )
        }
        await followChange(
            appState.dataRevision(of: Self.followedCaches), month: month, using: appState,
            keepingError: !result.didChange
        )
    }

    func loadIfNeeded(month: String, using appState: AppState) async {
        guard !hasLoadedSnapshot else {
            return
        }
        await load(month: month, using: appState)
    }

    /// `keepingError` leaves the error of a write that just failed on screen.
    func load(
        budgetID: String,
        month: String,
        repository: any TransactionRepositoryProtocol,
        keepingError: Bool = false
    ) async {
        let generation = loadGeneration.begin()
        isLoading = true
        if !keepingError { errorMessage = nil }

        do {
            let loaded = try await repository.uncategorizedTransactions(budgetID: budgetID, month: month)
            guard loadGeneration.isCurrent(generation, requiringNotCancelled: false) else { return }
            apply(loaded)
            hasLoadedSnapshot = true
        } catch {
            guard loadGeneration.isCurrent(generation, requiringNotCancelled: false) else { return }
            if !keepingError { errorMessage = error.userFacingMessage }
        }

        isLoading = false
    }

    func categorize(
        _ transaction: ActualTransaction,
        as option: TransactionEditorCategoryOption,
        month: String,
        using appState: AppState
    ) async -> CategorizationResult {
        guard sessionGeneration == appState.localFirstStore.budgetSessionGeneration else { return .failed }
        let latestAtStart = appState.localFirstStore.cacheCoherence.revisions.latest
        let result = await categorize(
            transaction,
            as: option,
            month: month,
            budgetID: appState.settings.selectedBudgetID,
            repository: appState.transactionRepository
        )
        await followChanges(after: result, latestAtStart: latestAtStart, month: month, using: appState)
        return result
    }

    func categorize(
        _ transaction: ActualTransaction,
        as option: TransactionEditorCategoryOption,
        month: String,
        budgetID: String?,
        repository: (any TransactionRepositoryProtocol)?
    ) async -> CategorizationResult {
        guard let budgetID,
              let repository else {
            return .failed
        }

        return await categorize(
            transaction,
            categoryID: option.id,
            budgetID: budgetID,
            monthForRemainingRefresh: month,
            repository: repository
        )
    }

    func categorize(
        _ transaction: ActualTransaction,
        categoryID: String,
        budgetID: String,
        repository: any TransactionRepositoryProtocol
    ) async -> Bool {
        let result = await categorize(
            transaction,
            categoryID: categoryID,
            budgetID: budgetID,
            monthForRemainingRefresh: nil,
            repository: repository
        )
        return result.didChange
    }

    func categorizeSelection(
        as option: TransactionEditorCategoryOption,
        month: String,
        using appState: AppState
    ) async -> CategorizationResult {
        guard sessionGeneration == appState.localFirstStore.budgetSessionGeneration else { return .failed }
        let latestAtStart = appState.localFirstStore.cacheCoherence.revisions.latest
        let result = await categorizeSelection(
            as: option,
            month: month,
            budgetID: appState.settings.selectedBudgetID,
            repository: appState.transactionRepository,
            reconciliationRepository: appState.reconciliationRepository
        )
        await followChanges(after: result, latestAtStart: latestAtStart, month: month, using: appState)
        return result
    }

    func categorizeSelection(
        as option: TransactionEditorCategoryOption,
        month: String,
        budgetID: String?,
        repository: (any TransactionRepositoryProtocol)?,
        reconciliationRepository: any AccountReconciliationRepositoryProtocol
    ) async -> CategorizationResult {
        guard let budgetID,
              let repository,
              canSubmitSelection else {
            return .failed
        }
        return await submitSelection(
            categoryID: option.id,
            month: month,
            budgetID: budgetID,
            repository: repository,
            reconciliationRepository: reconciliationRepository,
            authorizations: [:]
        )
    }

    private func submitSelection(
        categoryID: String,
        month: String,
        budgetID: String,
        repository: any TransactionRepositoryProtocol,
        reconciliationRepository: any AccountReconciliationRepositoryProtocol,
        authorizations: [String: ReconciledTransactionMutationAuthorization]
    ) async -> CategorizationResult {
        let selected = selectedTransactions
        guard selected.count == selectedTransactionIDs.count,
              selected.allSatisfy(canCategorize) else {
            errorMessage = "Some selected transactions cannot be categorized anymore."
            return .failed
        }

        isBulkCategorizing = true
        errorMessage = nil
        defer {
            isBulkCategorizing = false
        }

        do {
            _ = try await repository.categorizeTransactionsAndRefresh(
                selected,
                categoryID: categoryID,
                budgetID: budgetID,
                reconciliationAuthorizations: authorizations
            ) {}
            let resolvedIDs = selectedTransactionIDs
            transactions.removeAll { resolvedIDs.contains($0.rowID) }

            do {
                isLoading = true
                apply(try await repository.uncategorizedTransactions(budgetID: budgetID, month: month))
                isLoading = false
            } catch {
                isLoading = false
                errorMessage = error.userFacingMessage
                endSelection()
                return .categorized(hasRemainingTransactions: true)
            }

            endSelection()
            return .categorized(hasRemainingTransactions: !transactions.isEmpty)
        } catch {
            if error is ReconciledTransactionMutationError {
                await presentSelectionReview(
                    categoryID: categoryID,
                    month: month,
                    selected: selected,
                    budgetID: budgetID,
                    reconciliationRepository: reconciliationRepository,
                    refusal: error
                )
            } else {
                errorMessage = error.userFacingMessage
            }
            return .failed
        }
    }

    /// Reviews every selected row so one confirmation covers the whole batch
    /// instead of prompting row by row as the store refuses each in turn.
    private func presentSelectionReview(
        categoryID: String,
        month: String,
        selected: [ActualTransaction],
        budgetID: String,
        reconciliationRepository: any AccountReconciliationRepositoryProtocol,
        refusal: Error
    ) async {
        var reviews: [ReconciledTransactionMutationReview] = []
        do {
            for transaction in selected {
                if let review = try await reconciliationRepository.reconciledMutationReview(
                    budgetID: budgetID,
                    transactionID: transaction.rowID
                ) {
                    reviews.append(review)
                }
            }
        } catch {
            errorMessage = error.userFacingMessage
            return
        }
        if reviews.isEmpty,
           case .confirmationRequired(let review) = refusal as? ReconciledTransactionMutationError {
            reviews = [review]
        }
        guard !reviews.isEmpty else {
            errorMessage = refusal.userFacingMessage
            return
        }
        reconciledCategorization = UncategorizedReconciledCategorization(
            budgetID: budgetID, sessionGeneration: sessionGeneration,
            scope: .selection(Set(selected.map(\.rowID))),
            categoryID: categoryID,
            month: month,
            reviews: reviews
        )
        errorMessage = nil
    }

    // Consume the presented review synchronously, before dialog dismissal
    // clears its binding. Check the opening again when the scheduled write starts.
    func confirmReconciledCategorization(
        _ pending: UncategorizedReconciledCategorization,
        using appState: AppState
    ) -> Task<CategorizationResult, Never>? {
        guard consumeReview(pending) else { return nil }
        return Task {
            guard pending.budgetID == appState.settings.selectedBudgetID,
                  pending.sessionGeneration == appState.localFirstStore.budgetSessionGeneration else { return .failed }
            let latestAtStart = appState.localFirstStore.cacheCoherence.revisions.latest
            let result = await submitConfirmed(
                pending, repository: appState.transactionRepository,
                reconciliationRepository: appState.reconciliationRepository
            )
            if let month = pending.month {
                await followChanges(after: result, latestAtStart: latestAtStart, month: month, using: appState)
            }
            return result
        }
    }

    private func consumeReview(_ pending: UncategorizedReconciledCategorization) -> Bool {
        guard reconciledCategorization == pending else { return false }
        reconciledCategorization = nil
        return true
    }

    func confirmReconciledCategorization(
        _ pending: UncategorizedReconciledCategorization,
        budgetID: String,
        repository: any TransactionRepositoryProtocol,
        reconciliationRepository: any AccountReconciliationRepositoryProtocol
    ) async -> CategorizationResult {
        guard pending.budgetID == budgetID, consumeReview(pending) else { return .failed }
        return await submitConfirmed(pending, repository: repository, reconciliationRepository: reconciliationRepository)
    }

    private func submitConfirmed(
        _ pending: UncategorizedReconciledCategorization,
        repository: any TransactionRepositoryProtocol,
        reconciliationRepository: any AccountReconciliationRepositoryProtocol
    ) async -> CategorizationResult {
        let budgetID = pending.budgetID
        switch pending.scope {
        case .single(let transaction):
            return await categorize(
                transaction,
                categoryID: pending.categoryID,
                budgetID: budgetID,
                monthForRemainingRefresh: pending.month,
                repository: repository,
                authorizations: pending.authorizations
            )
        case .selection(let ids):
            guard ids == selectedTransactionIDs, let month = pending.month else {
                return .failed
            }
            return await submitSelection(
                categoryID: pending.categoryID,
                month: month,
                budgetID: budgetID,
                repository: repository,
                reconciliationRepository: reconciliationRepository,
                authorizations: pending.authorizations
            )
        }
    }

    func dismissReconciledCategorization() {
        reconciledCategorization = nil
    }

    func categorize(
        _ transaction: ActualTransaction,
        categoryID: String,
        budgetID: String,
        monthForRemainingRefresh month: String?,
        repository: any TransactionRepositoryProtocol,
        authorizations: [String: ReconciledTransactionMutationAuthorization] = [:]
    ) async -> CategorizationResult {
        guard !isCategorizing, canCategorize(transaction) else {
            return .failed
        }

        let transactionID = transaction.rowID
        categorizingTransactionID = transactionID
        errorMessage = nil
        defer {
            categorizingTransactionID = nil
        }

        do {
            _ = try await repository.categorizeTransactionAndRefresh(
                transaction,
                categoryID: categoryID,
                budgetID: budgetID,
                reconciliationAuthorizations: authorizations
            ) {}
            transactions.removeAll { $0.rowID == transactionID }

            if let month {
                do {
                    isLoading = true
                    apply(try await repository.uncategorizedTransactions(budgetID: budgetID, month: month))
                    isLoading = false
                } catch {
                    isLoading = false
                    errorMessage = error.userFacingMessage
                    return .categorized(hasRemainingTransactions: true)
                }
            }

            return .categorized(hasRemainingTransactions: !transactions.isEmpty)
        } catch {
            if case .confirmationRequired(let review) = error as? ReconciledTransactionMutationError {
                reconciledCategorization = UncategorizedReconciledCategorization(
                    budgetID: budgetID, sessionGeneration: sessionGeneration,
                    scope: .single(transaction),
                    categoryID: categoryID,
                    month: month,
                    reviews: [review]
                )
            } else {
                errorMessage = error.userFacingMessage
            }
            return .failed
        }
    }

    /// Links the two selected rows, or leaves `transfer` waiting for the reconciled warning. A linked
    /// row between on-budget accounts needs no category, so both leave the list.
    func makeTransfer(month: String, using appState: AppState) -> Task<CategorizationResult, Never>? {
        guard canMakeTransfer, let context = transferContext(using: appState) else { return nil }
        errorMessage = nil
        transfer.enter(context: context)
        selectedTransactions.compactMap { selectedRows[$0.rowID] }.forEach(transfer.toggle)
        return transferResult(
            of: transfer.makeTransfer(
                feedContext: context,
                repository: appState.localFirstStore.transactionCommands,
                currentFeedContext: { [weak self] in self?.transferContext(using: appState) },
                onCommitted: { _ in }
            ),
            month: month,
            using: appState
        )
    }

    /// Starts the commit before it returns, because closing the alert cancels a review still waiting.
    func confirmTransfer(
        reviewID: String, month: String, using appState: AppState
    ) -> Task<CategorizationResult, Never>? {
        transferResult(
            of: transfer.confirmTransfer(
                reviewID: reviewID,
                repository: appState.localFirstStore.transactionCommands,
                currentFeedContext: { [weak self] in self?.transferContext(using: appState) },
                onCommitted: { _ in }
            ),
            month: month,
            using: appState
        )
    }

    /// Keeps the selection and loads a change that landed while the alert was open.
    @discardableResult
    func cancelTransferConfirmation(
        reviewID: String, month: String, using appState: AppState
    ) -> Task<Void, Never>? {
        guard transfer.cancelTransfer(reviewID: reviewID) else { return nil }
        transfer.exitSelection()
        return Task { await followChangeAfterTransfer(month: month, using: appState) }
    }

    /// The list follows no change while a transfer runs. One that saved nothing catches up here.
    private func followChangeAfterTransfer(month: String, using appState: AppState) async {
        await followChange(
            appState.dataRevision(of: Self.followedCaches), month: month, using: appState, keepingError: true
        )
    }

    private func transferContext(using appState: AppState) -> TransactionSelectionContext? {
        guard let budgetID = appState.settings.selectedBudgetID,
              sessionGeneration == appState.localFirstStore.budgetSessionGeneration else { return nil }
        return TransactionSelectionContext(
            budgetID: budgetID,
            sessionGeneration: sessionGeneration,
            scope: .spending,
            querySignature: TransactionFeedQuery().signature
        )
    }

    private func transferResult(
        of commit: Task<TransactionBatchOutcome?, Never>?,
        month: String,
        using appState: AppState
    ) -> Task<CategorizationResult, Never>? {
        guard let commit else { return nil }
        let linkedIDs = selectedTransactionIDs
        return Task {
            let outcome = await commit.value
            guard transfer.transferConfirmation == nil else { return .failed }
            guard let outcome, outcome.sessionCurrent else {
                errorMessage = transfer.selectionFailureMessage
                transfer.exitSelection()
                await followChangeAfterTransfer(month: month, using: appState)
                return .failed
            }
            transactions.removeAll { linkedIDs.contains($0.rowID) }
            endSelection()
            await load(month: month, using: appState)
            return .categorized(hasRemainingTransactions: !transactions.isEmpty)
        }
    }

    func rowSemantics(
        for transaction: ActualTransaction,
        privacyEnabled: Bool = false
    ) -> TransactionRowSemantics {
        TransactionRowSemantics.project(
            transaction,
            lookup: TransactionRowLookup(
                payeeNames: payeeNames,
                categoryNames: categoryNames,
                transferPayeeIDs: transferPayeeIDs,
                transferAccountIDsByPayeeID: transferAccountIDsByPayeeID,
                offBudgetAccountIDs: offBudgetAccountIDs
            ),
            privacyEnabled: privacyEnabled
        )
    }

    private func apply(_ loaded: LoadedUncategorizedTransactions) {
        transactions = loaded.transactions
        categoryNames = loaded.categoryNames
        payeeNames = loaded.payeeNames
        transferPayeeIDs = loaded.transferPayeeIDs
        transferAccountIDsByPayeeID = loaded.transferAccountIDsByPayeeID
        offBudgetAccountIDs = loaded.offBudgetAccountIDs
        categoryGroups = loaded.categoryGroups
        let currentEligibleIDs = Set(transactions.filter(canCategorize).map(\.rowID))
        selectedRows = selectedRows.filter { currentEligibleIDs.contains($0.key) }
    }
}
