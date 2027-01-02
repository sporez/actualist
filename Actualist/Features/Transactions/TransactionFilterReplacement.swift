import Foundation
import Observation

/// The budget opening a list belongs to, and what a change of its filter needs from it.
@MainActor
struct TransactionFilterContext {
    let budgetID: String
    let generation: Int
    let repository: any TransactionRepositoryProtocol
    let defaultFilterStore: any SpendingDefaultFilterStore
    /// Whether that opening is still the one shown.
    let isCurrent: @MainActor () -> Bool
    /// The saved filter with this ID, as the last read of the list has it.
    let lookup: @MainActor (String) -> SavedTransactionFilterLookup

    func activeFilter(of selection: TransactionFilterSelection) -> SavedTransactionFilterLookup {
        guard let id = selection.savedFilterID else { return .missing }
        return lookup(id)
    }

    /// The target as the last read has it: under its new name, with its new conditions, or nil once it is
    /// gone. An unread list says nothing, so the filter that was picked stands.
    func current(_ target: TransactionFilterTarget) -> TransactionFilterTarget? {
        guard case .saved(let filter) = target else { return target }
        switch lookup(filter.id) {
        case .live(let current): return .saved(current)
        case .unknown: return target
        case .missing, .deleted: return nil
        }
    }
}

extension TransactionFilterContext {
    init?(_ state: AppState) {
        guard let budgetID = state.settings.selectedBudgetID else { return nil }
        let store = state.localFirstStore
        let generation = store.budgetSessionGeneration
        self.init(
            budgetID: budgetID,
            generation: generation,
            repository: state.transactionRepository,
            defaultFilterStore: state,
            isCurrent: { state.settings.selectedBudgetID == budgetID && store.budgetSessionGeneration == generation },
            lookup: { store.savedFilters.savedFilterLookup(id: $0, budgetID: budgetID) }
        )
    }
}

/// The one gate for replacing a list's filter: with a quick filter, a saved filter or the default. It
/// asks first when the list has conditions that are saved nowhere and the replacement does not hold
/// the same ones. A list owns one, and a question belongs to the state it was asked about: once the
/// list, the opening, the active filter or the target changes, its buttons do nothing.
@MainActor
@Observable
final class TransactionFilterReplacement {
    /// Where the question appears.
    enum Host { case list, savedFilters }

    struct Request: Identifiable {
        let id: Int
        let message: String
        fileprivate let target: TransactionFilterTarget
        fileprivate let setsDefault: Bool
        fileprivate let host: Host
        fileprivate let context: TransactionFilterContext
        fileprivate let revision: UInt64
        fileprivate let activeFilter: SavedTransactionFilterLookup
        fileprivate let onReplaced: @MainActor () -> Void
    }

    @ObservationIgnored private unowned let model: AccountTransactionsViewModel
    @ObservationIgnored private var requests = OperationGeneration()
    private var pending: Request?

    init(model: AccountTransactionsViewModel) {
        self.model = model
    }

    /// Replaces the filter, or asks. Clearing with `.all` never asks. The menu or sheet may have shown a
    /// saved filter as it was, so what counts is the filter as it is now. Returns the list's read when
    /// the filter was replaced at once.
    @discardableResult
    func replace(
        with target: TransactionFilterTarget,
        setsDefault: Bool = false,
        from host: Host,
        in context: TransactionFilterContext?,
        onReplaced: @escaping @MainActor () -> Void = {}
    ) -> Task<Void, Never>? {
        guard let context, context.isCurrent(),
              let target = context.current(target), let draft = target.draft else { return nil }
        let selection = model.filterSelection
        let activeFilter = context.activeFilter(of: selection)
        let request = Request(
            id: requests.begin(),
            message: message(selection, activeFilter, target: target, setsDefault: setsDefault),
            target: target, setsDefault: setsDefault, host: host, context: context,
            revision: selection.revision, activeFilter: activeFilter, onReplaced: onReplaced
        )
        let losesNothing = target == .preset(.all)
            || !selection.isUnsaved(comparedWith: activeFilter) || draft.isSame(as: selection.draft)
        pending = losesNothing ? nil : request
        return losesNothing ? perform(request) : nil
    }

    /// The question to show there, while its buttons would still act.
    func question(in host: Host) -> Request? {
        pending.flatMap { $0.host == host && isCurrent($0) ? $0 : nil }
    }

    /// Each question is answered once. A late tap on an older one finds another ID.
    @discardableResult
    func confirm(_ id: Request.ID) -> Task<Void, Never>? {
        guard let request = pending, request.id == id else { return nil }
        pending = nil
        guard isCurrent(request) else { return nil }
        return perform(request)
    }

    func cancel(_ id: Request.ID) {
        if pending?.id == id { pending = nil }
    }

    /// The list or the sheet that asked is gone.
    func withdraw(from host: Host) {
        if pending?.host == host { pending = nil }
    }

    /// Drops a question that no longer applies, so that it cannot come back with a later change.
    func withdrawIfStale() {
        if let pending, !isCurrent(pending) { self.pending = nil }
    }

    private func perform(_ request: Request) -> Task<Void, Never>? {
        let context = request.context
        // Renamed while the question showed, it is applied under its new name.
        guard let target = context.current(request.target) else { return nil }
        if request.setsDefault, case .saved(let filter) = target {
            context.defaultFilterStore.setDefaultSpendingFilterID(filter.id, budgetID: context.budgetID)
        }
        var read: Task<Void, Never>?
        if !model.filterSelection.isShowing(target, comparedWith: request.activeFilter) {
            read = model.changeFilters(budgetID: context.budgetID, repository: context.repository) {
                $0.replace(with: target)
            }
        }
        request.onReplaced()
        return read
    }

    private func isCurrent(_ request: Request) -> Bool {
        guard request.context.isCurrent(), model.filterSelection.revision == request.revision,
              request.context.activeFilter(of: model.filterSelection).isSameVersion(as: request.activeFilter) else { return false }
        guard case .saved(let filter) = request.target else { return true }
        return request.context.lookup(filter.id).isSameVersion(as: .live(filter))
    }

    private func message(
        _ selection: TransactionFilterSelection, _ activeFilter: SavedTransactionFilterLookup,
        target: TransactionFilterTarget, setsDefault: Bool
    ) -> String {
        var message = selection.savedFilterName(activeFilter).map { "Your unsaved changes to “\($0)” will be lost." }
            ?? "Your unsaved filters will be lost."
        if setsDefault, case .saved(let filter) = target {
            message += " “\(SavedTransactionFilterPresentation.name(of: filter))” will also become the default."
        }
        return message
    }
}

private extension SavedTransactionFilterLookup {
    /// Whether a question asked with one still holds with the other. A new name does not matter, and an
    /// unread list says nothing.
    func isSameVersion(as other: Self) -> Bool {
        switch (self, other) {
        case (.unknown, _), (_, .unknown): return true
        case (.missing, .missing), (.deleted, .deleted): return true
        case (.live(let lhs), .live(let rhs)):
            guard let left = TransactionFilterDraft(lhs), let right = TransactionFilterDraft(rhs) else {
                return lhs.isSupported == rhs.isSupported
            }
            return left.isSame(as: right)
        default: return false
        }
    }
}

/// Clears what still points at a saved filter that was deleted, here or on another device: the list it
/// filters and Spending's default. Only a read that returns the filter as deleted counts.
@MainActor
enum DeletedSavedFilter {
    /// The deleted filters that the list or the default still points at.
    static func references(in context: TransactionFilterContext, list: AccountTransactionsViewModel) -> Set<String> {
        let ids = [list.filterSelection.savedFilterID, context.defaultFilterStore.defaultSpendingFilterID(budgetID: context.budgetID)]
        return Set(ids.compactMap { $0 }.filter { if case .deleted = context.lookup($0) { true } else { false } })
    }

    static func forget(in context: TransactionFilterContext?, list: AccountTransactionsViewModel?) {
        guard let context, context.isCurrent() else { return }
        if let list, case .deleted = context.activeFilter(of: list.filterSelection) { list.forgetSavedFilter() }
        let store = context.defaultFilterStore
        if let id = store.defaultSpendingFilterID(budgetID: context.budgetID), case .deleted = context.lookup(id) {
            store.setDefaultSpendingFilterID(nil, budgetID: context.budgetID)
        }
    }
}
