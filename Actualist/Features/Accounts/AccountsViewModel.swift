import Foundation
import Observation

@MainActor
@Observable
final class AccountsViewModel {
    enum GroupEditor: Equatable {
        case create
        case rename(ActualAccountGroup)

        var title: String {
            switch self {
            case .create: "New Group"
            case .rename: "Rename Group"
            }
        }
    }

    struct DeleteReview: Equatable, Identifiable, Sendable {
        var group: ActualAccountGroup
        var memberNames: [String]

        var id: String { group.id }
    }

    var isLoading = true
    var errorMessage: String?
    var isAddAccountPresented = false
    var addAccountViewModel = AddAccountViewModel()
    var contentRevision: UInt64 = 0
    var groupEditor: GroupEditor?
    var groupEditorName = ""
    var deleteReview: DeleteReview?

    private var budgetID: String?
    @ObservationIgnored private var submitGeneration = OperationGeneration()
    /// Supersede token for `loadLocal`, separate from the write token above.
    @ObservationIgnored private var loadGeneration = OperationGeneration()
    /// The write that owns the busy state. Cleared by that write when it ends,
    /// or by a budget change, which detaches the write without erasing busy
    /// state for a later one.
    private var runningOperationID: Int?
    private var operationCounter = 0

    var isSubmitting: Bool { runningOperationID != nil }

    private struct LayoutInputs: Equatable {
        var displays: [AccountDisplay]
        var groups: [ActualAccountGroup]
        var preferredIDs: [String]
    }

    /// The last layout and the inputs it was built from. Not observed: reading
    /// the sections during a render must not invalidate it.
    @ObservationIgnored private var layoutMemo: (inputs: LayoutInputs, sections: [AccountListLayout.Section])?
    /// Layouts actually built, for the work-count test.
    @ObservationIgnored private(set) var layoutBuildCount = 0

    /// One layout per distinct inputs, however many times a render asks.
    func sections(
        displays: [AccountDisplay],
        groups: [ActualAccountGroup],
        preferredIDs: [String]
    ) -> [AccountListLayout.Section] {
        let inputs = LayoutInputs(displays: displays, groups: groups, preferredIDs: preferredIDs)
        if let layoutMemo, layoutMemo.inputs == inputs { return layoutMemo.sections }
        let sections = AccountListLayout.sections(displays: displays, groups: groups, preferredIDs: preferredIDs)
        layoutBuildCount += 1
        layoutMemo = (inputs, sections)
        return sections
    }

    /// Wallet health can change without any change to grouping, ordering or balances.
    func syncState(
        for account: ActualAccount, wallet: (links: [WalletLink], currency: BudgetCurrency, isAvailable: Bool)?
    ) -> ActualBankSyncState? {
        if let remote = account.bankSyncState { return remote }
        guard let wallet, let link = wallet.links.first(where: { $0.accountID == account.id }) else { return nil }
        return link.health(destination: account, currency: wallet.currency, isAvailable: wallet.isAvailable).state
    }

    var canSubmitGroupEditor: Bool {
        !trimmedGroupEditorName.isEmpty && !isSubmitting
    }

    var trimmedGroupEditorName: String {
        groupEditorName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var isGroupEditorPresented: Bool {
        get { groupEditor != nil }
        set {
            if !newValue {
                groupEditor = nil
                groupEditorName = ""
            }
        }
    }

    func loadLocal(
        budgetID: String?,
        hasCachedAccounts: Bool,
        repository: any AccountRepositoryProtocol
    ) async {
        let generation = loadGeneration.begin()
        if budgetID != self.budgetID {
            self.budgetID = budgetID
            submitGeneration.begin()
            runningOperationID = nil
            groupEditor = nil
            groupEditorName = ""
            deleteReview = nil
            errorMessage = nil
        }

        guard let budgetID else {
            isLoading = false
            errorMessage = nil
            return
        }

        isLoading = !hasCachedAccounts
        errorMessage = nil
        do {
            try await repository.refreshAccountsWithBalances(budgetID: budgetID)
        } catch {
            guard loadGeneration.isCurrent(generation, requiringNotCancelled: false) else { return }
            errorMessage = hasCachedAccounts ? nil : error.userFacingMessage
        }
        guard loadGeneration.isCurrent(generation, requiringNotCancelled: false) else { return }
        isLoading = false
        noteContentChange()
    }

    /// The account list observes these caches on the store.
    static let followedCaches: Set<BudgetCache> = [.accounts, .accountGroups]

    /// The store refreshes the observed accounts before it publishes a
    /// change, so only a budget whose accounts were never read loads here.
    func followChange(
        budgetID: String?,
        hasCachedAccounts: Bool,
        repository: any AccountRepositoryProtocol
    ) async {
        guard !hasCachedAccounts else { return }
        await loadLocal(budgetID: budgetID, hasCachedAccounts: false, repository: repository)
    }

    func refresh(
        budgetID: String?,
        hasCachedAccounts: Bool,
        repository: any AccountRepositoryProtocol,
        sync: () async -> Void
    ) async {
        guard budgetID != nil else {
            return
        }
        await sync()
        await loadLocal(
            budgetID: budgetID,
            hasCachedAccounts: hasCachedAccounts,
            repository: repository
        )
    }

    func presentCreateGroup() {
        groupEditor = .create
        groupEditorName = ""
        errorMessage = nil
    }

    func presentRename(_ group: ActualAccountGroup) {
        groupEditor = .rename(group)
        groupEditorName = group.name
        errorMessage = nil
    }

    func presentDelete(_ group: ActualAccountGroup, displays: [AccountDisplay]) {
        deleteReview = DeleteReview(
            group: group,
            memberNames: displays
                .filter { $0.account.accountGroupId == group.id }
                .map(\.account.name)
        )
        errorMessage = nil
    }

    func cancelDelete() {
        deleteReview = nil
    }

    func submitGroupEditor(
        budgetID: String?,
        repository: any AccountRepositoryProtocol
    ) async -> Bool {
        errorMessage = nil
        guard !isSubmitting else {
            return false
        }
        guard let budgetID, let editor = groupEditor else {
            errorMessage = "Choose a budget before editing groups."
            return false
        }
        let name = trimmedGroupEditorName
        guard !name.isEmpty else {
            errorMessage = "Enter a group name."
            return false
        }

        let (operationID, generation) = beginOperation()
        defer { endOperation(operationID) }

        do {
            switch editor {
            case .create:
                try await repository.createAccountGroupAndRefresh(budgetID: budgetID, name: name)
            case .rename(let group):
                try await repository.renameAccountGroupAndRefresh(
                    budgetID: budgetID,
                    groupID: group.id,
                    name: name
                )
            }
            guard submitGeneration.isCurrent(generation, requiringNotCancelled: false) else {
                return false
            }
            groupEditor = nil
            groupEditorName = ""
            noteContentChange()
            return true
        } catch {
            guard submitGeneration.isCurrent(generation, requiringNotCancelled: false) else {
                return false
            }
            errorMessage = error.userFacingMessage
            return false
        }
    }

    /// Takes the group its dialog was built with: SwiftUI clears the presented item as the dialog
    /// closes, before a task started by its button runs.
    func confirmDelete(
        _ group: ActualAccountGroup,
        budgetID: String?,
        repository: any AccountRepositoryProtocol
    ) async {
        guard let budgetID, !isSubmitting else {
            return
        }
        let (operationID, generation) = beginOperation()
        defer { endOperation(operationID) }
        do {
            try await repository.deleteAccountGroupAndRefresh(
                budgetID: budgetID,
                groupID: group.id
            )
            guard submitGeneration.isCurrent(generation, requiringNotCancelled: false) else {
                return
            }
            deleteReview = nil
            noteContentChange()
        } catch {
            guard submitGeneration.isCurrent(generation, requiringNotCancelled: false) else {
                return
            }
            errorMessage = error.userFacingMessage
        }
    }

    func moveAccount(
        _ account: AccountDisplay,
        toGroupID groupID: String?,
        budgetID: String?,
        repository: any AccountRepositoryProtocol
    ) async {
        guard let budgetID, !isSubmitting else {
            return
        }
        let (operationID, generation) = beginOperation()
        defer { endOperation(operationID) }
        do {
            try await repository.moveAccountToGroupAndRefresh(
                budgetID: budgetID,
                accountID: account.account.id,
                groupID: groupID
            )
            guard submitGeneration.isCurrent(generation, requiringNotCancelled: false) else {
                return
            }
            noteContentChange()
        } catch {
            guard submitGeneration.isCurrent(generation, requiringNotCancelled: false) else {
                return
            }
            errorMessage = error.userFacingMessage
        }
    }

    func moveGroup(
        _ group: ActualAccountGroup,
        beforeGroupID: String?,
        budgetID: String?,
        repository: any AccountRepositoryProtocol
    ) async {
        guard let budgetID, !isSubmitting else {
            return
        }
        let (operationID, generation) = beginOperation()
        defer { endOperation(operationID) }
        do {
            try await repository.moveAccountGroupAndRefresh(
                budgetID: budgetID,
                groupID: group.id,
                beforeGroupID: beforeGroupID
            )
            guard submitGeneration.isCurrent(generation, requiringNotCancelled: false) else {
                return
            }
            noteContentChange()
        } catch {
            guard submitGeneration.isCurrent(generation, requiringNotCancelled: false) else {
                return
            }
            errorMessage = error.userFacingMessage
        }
    }

    private func beginOperation() -> (id: Int, generation: Int) {
        operationCounter += 1
        runningOperationID = operationCounter
        return (operationCounter, submitGeneration.begin())
    }

    private func endOperation(_ id: Int) {
        if runningOperationID == id {
            runningOperationID = nil
        }
    }

    private func noteContentChange() {
        contentRevision &+= 1
    }

    func moveGroupUp(
        _ group: ActualAccountGroup,
        groups: [ActualAccountGroup],
        budgetID: String?,
        repository: any AccountRepositoryProtocol
    ) async {
        guard let index = groups.firstIndex(where: { $0.id == group.id }), index > 0 else {
            return
        }
        await moveGroup(
            group,
            beforeGroupID: groups[index - 1].id,
            budgetID: budgetID,
            repository: repository
        )
    }

    func moveGroupDown(
        _ group: ActualAccountGroup,
        groups: [ActualAccountGroup],
        budgetID: String?,
        repository: any AccountRepositoryProtocol
    ) async {
        guard let index = groups.firstIndex(where: { $0.id == group.id }),
              index < groups.count - 1 else {
            return
        }
        let beforeID = index + 2 < groups.count ? groups[index + 2].id : nil
        await moveGroup(
            group,
            beforeGroupID: beforeID,
            budgetID: budgetID,
            repository: repository
        )
    }
}
