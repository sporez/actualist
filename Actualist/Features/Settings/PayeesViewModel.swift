import Foundation
import Observation

@MainActor
@Observable
final class PayeesViewModel {
    enum ListFilter: String, CaseIterable, Identifiable {
        case all = "All"
        case unused = "Unused"

        var id: String { rawValue }
    }

    var snapshot: PayeeManagementSnapshot = .empty
    var searchText = ""
    var listFilter: ListFilter = .all
    var selectedPayeeIDs: Set<String> = []
    var isSelecting = false
    var isLoading = false
    var isSubmitting = false
    var errorMessage: String?
    /// Incremented once per created, renamed, merged or deleted payee; never on failure.
    /// Undo and favorite/learning toggles do not count.
    private(set) var successFeedback = 0
    /// The History record Undo acts on: the newest undoable action, while that is a
    /// payee or category-learning change.
    private var undoActionID: String?
    @ObservationIgnored private var undoCandidateGeneration = OperationGeneration()

    var canUndo: Bool { undoActionID != nil }

    var regularPayees: [ManagedPayee] {
        filtered(snapshot.payees.filter { payee in
            !payee.isTransfer && (listFilter == .all || payee.isUnused)
        })
    }

    var transferPayees: [ManagedPayee] {
        filtered(snapshot.payees.filter(\.isTransfer))
    }

    var selectedPayees: [ManagedPayee] {
        snapshot.payees.filter { selectedPayeeIDs.contains($0.id) && !$0.isTransfer }
    }

    var canBeginMerge: Bool {
        snapshot.supportsMerge && selectedPayeeIDs.count >= 2 && !isSubmitting
    }

    var unusedPayeeCount: Int {
        snapshot.payees.count { !$0.isTransfer && $0.isUnused }
    }

    var visibleRegularPayeeIDs: Set<String> {
        Set(regularPayees.map(\.id))
    }

    var areAllVisiblePayeesSelected: Bool {
        !visibleRegularPayeeIDs.isEmpty && visibleRegularPayeeIDs.isSubset(of: selectedPayeeIDs)
    }

    var canDeleteSelection: Bool {
        !selectedPayees.isEmpty && selectedPayees.allSatisfy(\.canDelete) && !isSubmitting
    }

    /// Confirmation text for deleting one payee: transactions keep their rows and lose the payee.
    func deleteMessage(for payee: ManagedPayee) -> String {
        payee.transactionCount > 0
            ? "Transactions that use this payee will show no payee. You can undo this from History."
            : "This payee is not used and will be deleted."
    }

    var bulkDeleteMessage: String {
        selectedPayees.contains { $0.transactionCount > 0 }
            ? "Transactions that use these payees will show no payee. You can undo this from History."
            : "The selected payees are not used and will be deleted. You can undo this from History."
    }

    var selectedAreAllFavorites: Bool {
        !selectedPayees.isEmpty && selectedPayees.allSatisfy(\.favorite)
    }

    var selectedAllLearnCategories: Bool {
        !selectedPayees.isEmpty && selectedPayees.allSatisfy(\.learnCategories)
    }

    func load(using appState: AppState) async {
        guard let context = context(using: appState) else {
            snapshot = .empty
            undoActionID = nil
            isLoading = false
            return
        }
        if let cached = context.repository.cachedPayeeManagementSnapshot(budgetID: context.budgetID) {
            snapshot = cached
        }
        isLoading = snapshot.payees.isEmpty
        errorMessage = nil
        do {
            try await context.repository.refreshPayeeManagementSnapshot(budgetID: context.budgetID)
            snapshot = context.repository.cachedPayeeManagementSnapshot(budgetID: context.budgetID) ?? snapshot
        } catch {
            errorMessage = error.userFacingMessage
        }
        await refreshUndoCandidate(using: appState, budgetID: context.budgetID)
        isLoading = false
    }

    func refresh(using appState: AppState) async {
        guard let context = context(using: appState) else {
            return
        }
        errorMessage = nil
        _ = await appState.refreshLocalFirstData(budgetID: context.budgetID)
        do {
            try await context.repository.refreshPayeeManagementSnapshot(budgetID: context.budgetID)
            snapshot = context.repository.cachedPayeeManagementSnapshot(budgetID: context.budgetID) ?? snapshot
        } catch {
            errorMessage = error.userFacingMessage
        }
        await refreshUndoCandidate(using: appState, budgetID: context.budgetID)
    }

    func create(name: String, using appState: AppState) async -> Bool {
        await mutateWithFeedback(using: appState) { repository, budgetID in
            try await repository.createPayeeAndRefresh(budgetID: budgetID, name: name)
        }
    }

    func rename(payeeID: String, name: String, using appState: AppState) async -> Bool {
        await mutateWithFeedback(using: appState) { repository, budgetID in
            try await repository.renamePayeeAndRefresh(
                budgetID: budgetID,
                payeeID: payeeID,
                name: name
            )
        }
    }

    func merge(into targetPayeeID: String, using appState: AppState) async -> Bool {
        let sources = selectedPayeeIDs.subtracting([targetPayeeID])
        guard !sources.isEmpty else {
            errorMessage = "Choose a different payee to merge."
            return false
        }
        let succeeded = await mutateWithFeedback(using: appState) { repository, budgetID in
            try await repository.mergePayeesAndRefresh(
                budgetID: budgetID,
                sourcePayeeIDs: sources,
                targetPayeeID: targetPayeeID
            )
        }
        if succeeded {
            endSelection()
        }
        return succeeded
    }

    func delete(payeeID: String, using appState: AppState) async -> Bool {
        await mutateWithFeedback(using: appState) { repository, budgetID in
            try await repository.deletePayeeAndRefresh(budgetID: budgetID, payeeID: payeeID)
        }
    }

    func deleteSelection(using appState: AppState) async -> Bool {
        let ids = Set(selectedPayees.filter(\.canDelete).map(\.id))
        guard ids.count == selectedPayees.count, !ids.isEmpty else {
            errorMessage = "Only payees that are not used in a transaction or a rule can be deleted."
            return false
        }
        let succeeded = await mutateWithFeedback(using: appState) { repository, budgetID in
            try await repository.deletePayeesAndRefresh(budgetID: budgetID, payeeIDs: ids)
        }
        if succeeded { endSelection() }
        return succeeded
    }

    func setFavoriteForSelection(_ favorite: Bool, using appState: AppState) async -> Bool {
        let updates = selectedPayees.map {
            PayeeManagementUpdate(payeeID: $0.id, favorite: favorite)
        }
        guard !updates.isEmpty else { return false }
        let succeeded = await mutate(using: appState) { repository, budgetID in
            try await repository.updatePayeesAndRefresh(budgetID: budgetID, updates: updates)
        }
        if succeeded { endSelection() }
        return succeeded
    }

    func setLearningForSelection(_ enabled: Bool, using appState: AppState) async -> Bool {
        let updates = selectedPayees.map {
            PayeeManagementUpdate(payeeID: $0.id, learnCategories: enabled)
        }
        guard !updates.isEmpty else { return false }
        let succeeded = await mutate(using: appState) { repository, budgetID in
            try await repository.updatePayeesAndRefresh(budgetID: budgetID, updates: updates)
        }
        if succeeded { endSelection() }
        return succeeded
    }

    func setFavorite(payeeID: String, favorite: Bool, using appState: AppState) async -> Bool {
        await mutate(using: appState) { repository, budgetID in
            try await repository.updatePayeesAndRefresh(
                budgetID: budgetID,
                updates: [PayeeManagementUpdate(payeeID: payeeID, favorite: favorite)]
            )
        }
    }

    func setLearning(payeeID: String, enabled: Bool, using appState: AppState) async -> Bool {
        await mutate(using: appState) { repository, budgetID in
            try await repository.updatePayeesAndRefresh(
                budgetID: budgetID,
                updates: [PayeeManagementUpdate(payeeID: payeeID, learnCategories: enabled)]
            )
        }
    }

    func setGlobalCategoryLearning(_ enabled: Bool, using appState: AppState) async -> Bool {
        await mutate(using: appState) { repository, budgetID in
            try await repository.setGlobalCategoryLearningAndRefresh(budgetID: budgetID, enabled: enabled)
        }
    }

    func undo(using appState: AppState) async -> Bool {
        guard let undoActionID else { return false }
        let history: any BudgetHistoryRepositoryProtocol = appState.localFirstStore.history
        return await mutate(using: appState) { repository, budgetID in
            try await history.undoBudgetActionAndRefresh(actionID: undoActionID, budgetID: budgetID)
            // The undo is committed; a failed read here must not report it as failed.
            try? await repository.refreshPayeeManagementSnapshot(budgetID: budgetID)
        }
    }

    private func refreshUndoCandidate(using appState: AppState, budgetID: String) async {
        let request = undoCandidateGeneration.begin()
        let records = try? await appState.localFirstStore.history.recentBudgetActions(budgetID: budgetID)
        guard undoCandidateGeneration.isCurrent(request, requiringNotCancelled: false) else { return }
        undoActionID = Self.undoActionID(in: records ?? [])
    }

    static func undoActionID(in records: [BudgetActionRecord]) -> String? {
        guard let candidate = BudgetActionUndoOrder.undoCandidate(in: records) else { return nil }
        switch candidate.kind {
        case .payee, .learningPref: return candidate.id
        default: return nil
        }
    }

    func toggleSelection(_ payeeID: String) {
        if selectedPayeeIDs.contains(payeeID) {
            selectedPayeeIDs.remove(payeeID)
        } else {
            selectedPayeeIDs.insert(payeeID)
        }
    }

    func beginSelection() {
        selectedPayeeIDs = []
        isSelecting = true
    }

    func endSelection() {
        selectedPayeeIDs = []
        isSelecting = false
    }

    func toggleAllVisibleSelection() {
        if areAllVisiblePayeesSelected {
            selectedPayeeIDs.subtract(visibleRegularPayeeIDs)
        } else {
            selectedPayeeIDs.formUnion(visibleRegularPayeeIDs)
        }
    }

    /// A `mutate` that also counts toward `successFeedback`: create, rename, merge and delete.
    private func mutateWithFeedback(
        using appState: AppState,
        operation: (any PayeeRepositoryProtocol, String) async throws -> Void
    ) async -> Bool {
        let succeeded = await mutate(using: appState, operation: operation)
        if succeeded { successFeedback += 1 }
        return succeeded
    }

    private func mutate(
        using appState: AppState,
        operation: (any PayeeRepositoryProtocol, String) async throws -> Void
    ) async -> Bool {
        guard !appState.settings.randomizedDisplayValuesEnabled else {
            errorMessage = "Turn off Sample Values before changing payees."
            return false
        }
        guard let context = context(using: appState) else {
            errorMessage = "Payees cannot be changed right now."
            return false
        }
        // A second trigger while a write runs would issue a second write; the
        // running write keeps ownership of `isSubmitting` until it ends.
        guard !isSubmitting else { return false }
        isSubmitting = true
        errorMessage = nil
        do {
            try await operation(context.repository, context.budgetID)
            snapshot = context.repository.cachedPayeeManagementSnapshot(budgetID: context.budgetID) ?? snapshot
            appState.recordLocalDataMutation()
            await refreshUndoCandidate(using: appState, budgetID: context.budgetID)
            isSubmitting = false
            return true
        } catch {
            errorMessage = error.userFacingMessage
            await refreshUndoCandidate(using: appState, budgetID: context.budgetID)
            isSubmitting = false
            return false
        }
    }

    private func context(
        using appState: AppState
    ) -> (repository: any PayeeRepositoryProtocol, budgetID: String)? {
        guard let budgetID = appState.settings.selectedBudgetID else {
            return nil
        }
        return (appState.payeeRepository, budgetID)
    }

    private func filtered(_ payees: [ManagedPayee]) -> [ManagedPayee] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else {
            return payees
        }
        return payees.filter { payee in
            ((payee.isTransfer ? "Transfer: " : "") + payee.displayName).matchesSearch(query)
        }
    }
}
