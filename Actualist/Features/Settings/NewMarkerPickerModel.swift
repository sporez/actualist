#if DEBUG
import Foundation
import Observation

/// Settings → Developer → Mark Transactions as New: the open budget's transactions by account, and the
/// ones chosen. Compiled into Debug and Dev builds only, like the rest of Developer.
@MainActor
@Observable
final class NewMarkerPickerModel {
    struct Row: Identifiable, Equatable {
        let id: String
        let payee: String
        let context: String
        let amount: String
        /// Already waiting to be seen, so there is nothing to mark.
        let isNew: Bool
    }

    struct AccountSection: Identifiable, Equatable {
        let account: ActualAccount
        let name: String
        /// Set for an off-budget or closed account.
        let detail: String?
        fileprivate(set) var rows: [Row]
        fileprivate(set) var reachedEnd: Bool
        fileprivate var nextOffset: Int

        var id: String { account.id }
    }

    enum Phase: Equatable {
        case loading
        case ready
        case failed(String)
    }

    /// Few enough to scan every account at once. Each one pages on its own, so none is left out.
    static let firstPageSize = 5
    static let nextPageSize = 25

    private(set) var phase = Phase.loading
    private(set) var sections: [AccountSection] = []
    private(set) var selectedIDs: Set<String> = []
    private(set) var loadingAccountID: String?
    private(set) var isMarking = false
    private(set) var errorMessage: String?
    private let installation: AppInstallationIdentity
    /// The opening the rows were read from, and the only one they can be marked in.
    private var opening: (budgetID: String, generation: Int)?

    init(installation: AppInstallationIdentity = .current) {
        self.installation = installation
    }

    func load(state: AppState) async {
        guard let budgetID = state.settings.selectedBudgetID,
              state.canMarkTransactionsAsNew(installation: installation) else {
            phase = .failed(NewMarkerError.budgetUnavailable.localizedDescription)
            return
        }
        let opening = (budgetID: budgetID, generation: state.localFirstStore.budgetSessionGeneration)
        do {
            if state.accountRepository.accountDisplays(budgetID: budgetID).isEmpty {
                try await state.accountRepository.refreshAccountsWithBalances(budgetID: budgetID)
            }
            var sections: [AccountSection] = []
            for account in state.orderedAccounts(
                state.accountRepository.accountDisplays(budgetID: budgetID).map(\.account), budgetID: budgetID
            ) {
                let section = try await Self.adding(
                    Self.firstPageSize, to: Self.section(account, state: state), budgetID: budgetID, state: state
                )
                guard !Task.isCancelled, isCurrent(opening, state: state) else { return }
                if !section.rows.isEmpty { sections.append(section) }
            }
            self.opening = opening
            self.sections = sections
            phase = .ready
        } catch {
            guard let message = error.userFacingMessage else { return }
            phase = .failed(message)
        }
    }

    func showMore(in section: AccountSection, state: AppState) async {
        guard loadingAccountID == nil, !section.reachedEnd, let opening, isCurrent(opening, state: state) else { return }
        loadingAccountID = section.id
        defer { loadingAccountID = nil }
        do {
            let longer = try await Self.adding(Self.nextPageSize, to: section, budgetID: opening.budgetID, state: state)
            guard isCurrent(opening, state: state), let index = sections.firstIndex(where: { $0.id == section.id }) else { return }
            sections[index] = longer
        } catch {
            errorMessage = error.userFacingMessage
        }
    }

    func toggle(_ row: Row) {
        guard !isMarking, !row.isNew else { return }
        if selectedIDs.remove(row.id) == nil { selectedIDs.insert(row.id) }
    }

    /// The number of transactions marked, or nil when nothing was.
    func mark(state: AppState) async -> Int? {
        guard !isMarking, !selectedIDs.isEmpty, let opening else { return nil }
        isMarking = true
        errorMessage = nil
        defer { isMarking = false }
        let chosen = selectedIDs
        let idsByAccount = sections.reduce(into: [String: [String]]()) { result, section in
            let ids = section.rows.map(\.id).filter(chosen.contains)
            if !ids.isEmpty { result[section.id] = ids }
        }
        do {
            try await state.markTransactionsAsNew(
                idsByAccount, budgetID: opening.budgetID, generation: opening.generation, installation: installation
            )
            return chosen.count
        } catch {
            // The write is refused, not saved, once its opening is gone.
            errorMessage = error.isCancellation
                ? NewMarkerError.budgetUnavailable.localizedDescription
                : error.sanitizedMessage(fallback: "Nothing was marked. Try again.")
            return nil
        }
    }

    private func isCurrent(_ opening: (budgetID: String, generation: Int), state: AppState) -> Bool {
        state.settings.selectedBudgetID == opening.budgetID
            && state.localFirstStore.budgetSessionGeneration == opening.generation
    }

    private static func section(_ account: ActualAccount, state: AppState) -> AccountSection {
        AccountSection(
            account: account,
            name: PrivacyDisplay.name(
                account.name, enabled: state.settings.randomizedDisplayValuesEnabled, kind: .account, id: account.id
            ),
            detail: account.offbudget ? "Off budget" : account.closed ? "Closed" : nil,
            rows: [], reachedEnd: false, nextOffset: 0
        )
    }

    private static func adding(
        _ count: Int, to section: AccountSection, budgetID: String, state: AppState
    ) async throws -> AccountSection {
        let page = try await state.transactionRepository.transactionPage(
            budgetID: budgetID, scope: .account(section.id), query: .all, limit: count, offset: section.nextOffset
        )
        let isPrivacyModeEnabled = state.settings.randomizedDisplayValuesEnabled
        let currency = state.localFirstStore.budgetCurrency(budgetID: budgetID)
        let projection = AccountTransactionFeedProjection(
            scope: .account(section.account), loaded: page, activePage: page, statusFilter: .all, query: "",
            pendingNewTransactionIDs: state.pendingNewTransactionIDs(budgetID: budgetID),
            privacyModeEnabled: isPrivacyModeEnabled, currency: currency
        )
        let known = Set(section.rows.map(\.id))
        var section = section
        section.rows += projection.displayState.groups.flatMap(\.rows).compactMap { row in
            guard let id = row.transaction.id, !known.contains(id) else { return nil }
            return Row(
                id: id,
                payee: row.payeeName,
                context: [
                    TransactionCommandReviewFormatting.dateText(row.transaction.date, locale: .current),
                    // The heading already says off budget.
                    section.account.offbudget ? "" : row.semantics.categoryText,
                ].filter { !$0.isEmpty }.joined(separator: " · "),
                amount: TransactionCommandReviewFormatting.amountText(
                    row.transaction.amount ?? 0, seed: "new-marker-\(id)",
                    currency: currency, isPrivacyModeEnabled: isPrivacyModeEnabled
                ),
                isNew: row.isNew
            )
        }
        section.nextOffset = page.nextOffset
        section.reachedEnd = page.reachedEnd
        return section
    }
}
#endif
