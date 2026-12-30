import Foundation
import Observation

@MainActor
@Observable
final class TransactionBatchPresentation {
    enum SheetContent: Equatable {
        case categoryPicker(context: TransactionSelectionContext)
        case review
    }

    enum CommandSheet: Equatable {
        case duplicate
        case merge
    }

    let selection = TransactionSelectionCoordinator()
    let duplicate = TransactionDuplicateCoordinator()
    let merge = TransactionMergeCoordinator()
    private(set) var sheetContent: SheetContent?
    private(set) var commandSheet: CommandSheet?
    private(set) var categoryPicker: TransactionBatchCategoryPickerWorkflow?
    /// Bumped once per committed batch, duplicate or merge. The host plays the
    /// success haptic from it because the review sheet closes on commit.
    private(set) var commitFeedback = 0
    /// Why the last Make Transfer saved nothing. The selection stays usable, as after a failed Merge or
    /// Duplicate, so the same tap tries again with a new review.
    private(set) var transferFailure: String?
    /// The rows as they were when they were selected. A refresh of the list does not touch them.
    @ObservationIgnored private var selectedRows: [String: TransferSelectionRow] = [:]

    var selectedCount: Int { selection.selectedCount }

    var isSheetPresented: Bool { sheetContent != nil || commandSheet != nil }

    var isSelectionMode: Bool {
        if duplicate.hidesSelectionChrome || merge.hidesSelectionChrome { return false }
        switch selection.state {
        case .selecting, .failed: return true
        // Make Transfer opens no sheet, so its rows and controls stay as they are while it runs.
        case .preparing(let preparation): return preparation.intent.isMakeTransfer
        case .reviewing(let review), .submitting(let review): return review.intent.isMakeTransfer
        case .inactive: return false
        }
    }

    var isBatchFlowActive: Bool {
        if case .inactive = selection.state { return false }
        return true
    }

    var canActOnSelection: Bool {
        guard selectedCount > 0 else { return false }
        if case .selecting = selection.state { return true }
        return false
    }

    var selectionFailureMessage: String? {
        if case .failed(_, _, let message) = selection.state { return message }
        return duplicate.failureMessage ?? merge.failureMessage ?? transferFailure
    }

    var preventsSheetDismissal: Bool {
        selection.isSubmitting || duplicate.isSubmitting || merge.isSubmitting
    }

    func enter(context: TransactionSelectionContext?) {
        guard let context else { return }
        guard !selection.isSubmitting, !duplicate.isSubmitting, !merge.isSubmitting else { return }
        endCommandFlows()
        cancelCategoryPicker()
        sheetContent = nil
        selectedRows = [:]
        selection.enter(context: context)
    }

    func toggle(_ transaction: ActualTransaction) {
        guard !duplicate.hidesSelectionChrome, !merge.hidesSelectionChrome else { return }
        duplicate.dismissFailure()
        merge.dismissFailure()
        guard let identity = TransactionSelectionIdentity(transaction: transaction),
              selection.toggle(identity) else { return }
        transferFailure = nil
        selectedRows[identity.transactionID] = TransferSelectionRow(transaction)
    }

    func contextChanged(to context: TransactionSelectionContext?) {
        guard !selection.isSubmitting, !duplicate.isSubmitting, !merge.isSubmitting else { return }
        guard context != selection.activeContext else { return }
        endCommandFlows()
        if let context {
            selection.contextChanged(to: context)
        } else {
            selection.exit()
        }
        guard case .inactive = selection.state else { return }
        cancelCategoryPicker()
        sheetContent = nil
    }

    func sessionChanged() {
        guard !isProtectedFlow else {
            return
        }
        endCommandFlows()
        selection.exit()
        cancelCategoryPicker()
        sheetContent = nil
    }

    func feedDidDisappear() {
        guard !isProtectedFlow else {
            return
        }
        endCommandFlows()
        selection.exit()
        cancelCategoryPicker()
        sheetContent = nil
    }

    func exitSelection() {
        guard !duplicate.isSubmitting, !merge.isSubmitting else { return }
        endCommandFlows()
        selection.exit()
        cancelCategoryPicker()
        sheetContent = nil
    }

    func presentCategoryPicker(budgetID: String?, repository: any TransactionRepositoryProtocol) {
        guard canActOnSelection, !commandFlowLocksSelection, let budgetID,
              case .selecting(let context, _) = selection.state else { return }
        endCommandFlows()
        categoryPicker?.cancel()
        categoryPicker = TransactionBatchCategoryPickerWorkflow(
            budgetID: budgetID,
            repository: repository
        )
        let workflow = categoryPicker
        sheetContent = .categoryPicker(context: context)
        Task { @MainActor in await workflow?.load() }
    }

    func cancelSheet() {
        switch selection.state {
        case .preparing(let preparation): selection.cancelPreparation(preparation)
        case .reviewing: selection.cancelReview()
        case .submitting: return
        case .inactive, .selecting, .failed: break
        }
        guard !duplicate.isSubmitting, !merge.isSubmitting else { return }
        duplicate.cancelActive()
        merge.cancelActive()
        cancelCategoryPicker()
        sheetContent = nil
        commandSheet = nil
    }

    func selectCategory(
        _ categoryID: String?,
        feedContext: TransactionSelectionContext?,
        repository: any TransactionBatchRepositoryProtocol
    ) {
        guard case .categoryPicker(let pickerContext) = sheetContent,
              let feedContext,
              case .selecting(let currentContext, _) = selection.state,
              pickerContext == currentContext,
              pickerContext == feedContext else {
            if case .categoryPicker = sheetContent {
                contextChanged(to: feedContext)
            }
            return
        }
        cancelCategoryPicker()
        prepare(
            intent: .categorize(categoryID: categoryID),
            feedContext: feedContext,
            repository: repository
        )
    }

    @discardableResult
    func prepare(
        intent: TransactionBatchIntent,
        feedContext: TransactionSelectionContext?,
        repository: any TransactionBatchRepositoryProtocol
    ) -> Task<Void, Never>? {
        guard let feedContext,
              case .selecting(let context, _) = selection.state,
              context == feedContext,
              !commandFlowLocksSelection else {
            if case .selecting(let context, _) = selection.state, context != feedContext {
                contextChanged(to: feedContext)
            }
            return nil
        }
        endCommandFlows()
        guard let preparation = selection.beginPreparation(for: intent) else { return nil }
        sheetContent = intent.isMakeTransfer ? nil : .review
        return Task { @MainActor [self] in
            do {
                let review = try await repository.reviewTransactionBatch(
                    context: preparation.context,
                    intent: preparation.intent,
                    selections: preparation.selections
                )
                guard isCurrentPreparation(preparation) else { return }
                if intent.isMakeTransfer, let reason = review.blockedExplanation {
                    failPreparation(preparation, message: reason)
                    return
                }
                guard selection.accept(review, for: preparation) else {
                    guard isCurrentPreparation(preparation) else { return }
                    failPreparation(preparation, message: "This selection changed. Review it again before continuing.")
                    sheetContent = nil
                    return
                }
            } catch {
                guard isCurrentPreparation(preparation) else { return }
                if let message = error.userFacingMessage {
                    failPreparation(preparation, message: message)
                } else {
                    selection.cancelPreparation(preparation)
                }
                sheetContent = nil
            }
        }
    }

    /// Whether the two selected rows can become one transfer. `rows` are the ones the list shows now,
    /// so a row that changed or left the list since it was selected does not count.
    func canMakeTransfer(among rows: some Sequence<ActualTransaction>) -> Bool {
        guard canActOnSelection, selectedCount == 2 else { return false }
        let selectedIDs = Set(selection.orderedSelectedIdentities.map(\.transactionID))
        return TransferPairing.canLink(rows.filter { $0.id.map(selectedIDs.contains) ?? false })
    }

    /// A Make Transfer that waits for the reconciled warning. Nil while a link that needs none is on
    /// its way from review to commit, or the warning would flash.
    var transferConfirmation: TransactionBatchReview? {
        guard let review = reviewedTransfer, review.authorization != nil else { return nil }
        return review
    }

    private var reviewedTransfer: TransactionBatchReview? {
        guard case .reviewing(let review) = selection.state, review.intent.isMakeTransfer else { return nil }
        return review
    }

    /// Links the two selected rows. It commits at once unless a row is reconciled; then
    /// `transferConfirmation` is set and `confirm` commits it.
    @discardableResult
    func makeTransfer(
        feedContext: TransactionSelectionContext?,
        repository: any TransactionBatchRepositoryProtocol,
        currentFeedContext: @escaping @MainActor () -> TransactionSelectionContext?,
        onCommitted: @escaping @MainActor (TransactionBatchOutcome) -> Void
    ) -> Task<TransactionBatchOutcome?, Never>? {
        let selected = selection.orderedSelectedIdentities.compactMap { selectedRows[$0.transactionID] }
        guard let preparation = prepare(
            intent: .makeTransfer(selected: selected), feedContext: feedContext, repository: repository
        ) else { return nil }
        return Task { @MainActor [self] in
            await preparation.value
            guard let review = reviewedTransfer, review.authorization == nil else { return nil }
            return await confirm(
                repository: repository, currentFeedContext: currentFeedContext, onCommitted: onCommitted
            )?.value
        }
    }

    /// Commits the link its warning asked about. Nil when that review is no longer the one waiting.
    @discardableResult
    func confirmTransfer(
        reviewID: String,
        repository: any TransactionBatchRepositoryProtocol,
        currentFeedContext: @escaping @MainActor () -> TransactionSelectionContext?,
        onCommitted: @escaping @MainActor (TransactionBatchOutcome) -> Void
    ) -> Task<TransactionBatchOutcome?, Never>? {
        guard transferConfirmation?.id == reviewID else { return nil }
        return confirm(repository: repository, currentFeedContext: currentFeedContext, onCommitted: onCommitted)
    }

    /// Closes the warning and keeps the selection. False when that review is no longer the one waiting.
    @discardableResult
    func cancelTransfer(reviewID: String) -> Bool {
        guard transferConfirmation?.id == reviewID else { return false }
        cancelSheet()
        return true
    }

    /// Commits the review. The task gives the outcome, or nil when nothing was saved.
    @discardableResult
    func confirm(
        repository: any TransactionBatchRepositoryProtocol,
        currentFeedContext: @escaping @MainActor () -> TransactionSelectionContext?,
        onCommitted: @escaping @MainActor (TransactionBatchOutcome) -> Void
    ) -> Task<TransactionBatchOutcome?, Never>? {
        guard let review = selection.beginSubmission() else { return nil }
        return Task { @MainActor [self] in
            do {
                let outcome = try await repository.commitTransactionBatch(
                    review: review,
                    authorization: review.authorization
                )
                if selection.completeSubmission(reviewID: review.id) {
                    sheetContent = nil
                    commitFeedback &+= 1
                }
                onCommitted(outcome)
                return outcome
            } catch {
                if error.isCancellation {
                    selection.cancelSubmission(reviewID: review.id)
                } else {
                    let message = error.sanitizedMessage(fallback: "The selected transactions were not changed. Try again.")
                    if review.intent.isMakeTransfer {
                        selection.cancelSubmission(reviewID: review.id)
                        transferFailure = message
                    } else {
                        selection.failSubmission(reviewID: review.id, message: message)
                    }
                }
                let currentContext = currentFeedContext()
                if currentContext != review.context {
                    contextChanged(to: currentContext)
                } else {
                    sheetContent = nil
                }
                return nil
            }
        }
    }

    @discardableResult
    func prepareDuplicate(
        feedContext: TransactionSelectionContext?,
        repository: any TransactionDuplicateRepositoryProtocol
    ) -> Task<Void, Never>? {
        guard let selections = commandSelections(matching: feedContext) else { return nil }
        merge.cancelActive()
        guard let preparation = duplicate.beginPreparation(
            context: selections.context,
            selections: selections.identities
        ) else { return nil }
        cancelCategoryPicker()
        sheetContent = nil
        commandSheet = .duplicate
        return Task { @MainActor [self] in
            do {
                let review = try await repository.reviewTransactionDuplicate(
                    context: preparation.context,
                    selections: preparation.selections
                )
                guard duplicate.isCurrent(preparation) else { return }
                guard duplicate.accept(review, for: preparation) else {
                    guard duplicate.isCurrent(preparation) else { return }
                    duplicate.failPreparation(
                        preparation,
                        message: "This selection changed. Review it again before continuing."
                    )
                    commandSheet = nil
                    return
                }
            } catch {
                guard duplicate.isCurrent(preparation) else { return }
                if let message = error.userFacingMessage {
                    duplicate.failPreparation(preparation, message: message)
                } else {
                    duplicate.cancelPreparation(preparation)
                }
                commandSheet = nil
            }
        }
    }

    @discardableResult
    func prepareMerge(
        feedContext: TransactionSelectionContext?,
        repository: any TransactionMergeRepositoryProtocol
    ) -> Task<Void, Never>? {
        guard let selections = commandSelections(matching: feedContext) else { return nil }
        duplicate.cancelActive()
        guard let preparation = merge.beginPreparation(
            context: selections.context,
            selections: selections.identities
        ) else { return nil }
        cancelCategoryPicker()
        sheetContent = nil
        commandSheet = .merge
        return Task { @MainActor [self] in
            do {
                let review = try await repository.reviewTransactionMerge(
                    context: preparation.context,
                    orderedTransactionIDs: preparation.orderedTransactionIDs
                )
                guard merge.isCurrent(preparation) else { return }
                guard merge.accept(review, for: preparation) else {
                    guard merge.isCurrent(preparation) else { return }
                    merge.failPreparation(
                        preparation,
                        message: "This selection changed. Review it again before continuing."
                    )
                    commandSheet = nil
                    return
                }
            } catch {
                guard merge.isCurrent(preparation) else { return }
                if let message = error.userFacingMessage {
                    merge.failPreparation(preparation, message: message)
                } else {
                    merge.cancelPreparation(preparation)
                }
                commandSheet = nil
            }
        }
    }

    func confirmDuplicate(
        repository: any TransactionDuplicateRepositoryProtocol,
        currentFeedContext: @escaping @MainActor () -> TransactionSelectionContext?,
        onCommitted: @escaping @MainActor (TransactionDuplicateOutcome) -> Void
    ) {
        guard let review = duplicate.beginSubmission() else { return }
        Task { @MainActor [self] in
            do {
                let outcome = try await repository.commitTransactionDuplicate(review: review)
                if duplicate.completeSubmission(reviewID: review.id) {
                    finishCommandCommit()
                }
                onCommitted(outcome)
            } catch {
                if error.isCancellation {
                    duplicate.cancelSubmission(reviewID: review.id)
                } else {
                    duplicate.failSubmission(
                        reviewID: review.id,
                        message: error.sanitizedMessage(fallback: "The selected transactions were not duplicated. Try again.")
                    )
                }
                let currentContext = currentFeedContext()
                if currentContext != review.context {
                    contextChanged(to: currentContext)
                } else {
                    commandSheet = nil
                }
            }
        }
    }

    func confirmMerge(
        repository: any TransactionMergeRepositoryProtocol,
        currentFeedContext: @escaping @MainActor () -> TransactionSelectionContext?,
        onCommitted: @escaping @MainActor (TransactionMergeOutcome) -> Void
    ) {
        guard let review = merge.beginSubmission() else { return }
        Task { @MainActor [self] in
            do {
                let outcome = try await repository.commitTransactionMerge(
                    review: review,
                    authorization: TransactionMergeCoordinator.authorization(for: review)
                )
                if merge.completeSubmission(reviewID: review.id) {
                    finishCommandCommit()
                }
                onCommitted(outcome)
            } catch {
                if error.isCancellation {
                    merge.cancelSubmission(reviewID: review.id)
                } else {
                    merge.failSubmission(
                        reviewID: review.id,
                        message: error.sanitizedMessage(fallback: "The transactions were not merged. Try again.")
                    )
                }
                let currentContext = currentFeedContext()
                if currentContext != review.context {
                    contextChanged(to: currentContext)
                } else {
                    commandSheet = nil
                }
            }
        }
    }

    private func finishCommandCommit() {
        commandSheet = nil
        selection.exit()
        commitFeedback &+= 1
    }

    private var commandFlowLocksSelection: Bool {
        duplicate.hidesSelectionChrome || merge.hidesSelectionChrome
    }

    private var isProtectedFlow: Bool {
        switch selection.state {
        case .submitting:
            return true
        case .inactive, .selecting, .preparing, .reviewing, .failed:
            return duplicate.isSubmitting || merge.isSubmitting
        }
    }

    private func commandSelections(
        matching feedContext: TransactionSelectionContext?
    ) -> (context: TransactionSelectionContext, identities: [TransactionSelectionIdentity])? {
        guard let feedContext,
              case .selecting(let context, let selections) = selection.state,
              context == feedContext,
              !commandFlowLocksSelection else {
            if case .selecting(let context, _) = selection.state, context != feedContext {
                contextChanged(to: feedContext)
            }
            return nil
        }
        return (context, selections.identities)
    }

    private func failPreparation(_ preparation: TransactionSelectionCoordinator.Preparation, message: String) {
        guard preparation.intent.isMakeTransfer else {
            selection.failPreparation(preparation, message: message)
            return
        }
        selection.cancelPreparation(preparation)
        transferFailure = message
    }

    private func endCommandFlows() {
        duplicate.invalidate()
        merge.invalidate()
        transferFailure = nil
        commandSheet = nil
    }

    private func cancelCategoryPicker() {
        categoryPicker?.cancel()
        categoryPicker = nil
    }

    private func isCurrentPreparation(_ preparation: TransactionSelectionCoordinator.Preparation) -> Bool {
        guard case .preparing(let current) = selection.state else { return false }
        return current.id == preparation.id && current.generation == preparation.generation
    }
}
