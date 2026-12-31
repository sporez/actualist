import Foundation

/// The conditions a filter holds, as the editor shows them and a save stores them.
struct TransactionFilterDraft: Hashable, Sendable {
    var conditions: [SavedFilterCondition] = []
    var join: TransactionQueryJoin = .and
    /// The Uncategorized list's own scope, which the conditions narrow. No saved condition means the
    /// same rows, so it is never one of `conditions`.
    var isUncategorized = false

    init(conditions: [SavedFilterCondition] = [], join: TransactionQueryJoin = .and, isUncategorized: Bool = false) {
        self.conditions = conditions
        self.join = join
        self.isUncategorized = isUncategorized
    }

    /// Nil for a saved filter Actualist cannot run.
    init?(_ filter: SavedTransactionFilter) {
        guard let conditions = filter.filterConditions, let join = filter.queryJoin else { return nil }
        self.init(conditions: conditions, join: join)
    }

    /// The conditions that state what a quick filter means. They need not list the same rows: a missing
    /// flag counts as no for the quick filter and matches no condition.
    init(preset: TransactionStatusFilter) {
        let flags: [(TransactionQueryFlag, Bool)] = switch preset {
        case .all, .uncategorized: []
        case .cleared: [(.cleared, true), (.reconciled, false)]
        case .uncleared: [(.cleared, false), (.reconciled, false)]
        case .reconciled: [(.reconciled, true)]
        }
        self.init(
            conditions: flags.compactMap { SavedFilterCondition(.flag($0, $1)) },
            isUncategorized: preset == .uncategorized
        )
    }

    func isSame(as other: Self) -> Bool {
        isUncategorized == other.isUncategorized
            && SavedFilterCondition.areSame(conditions, joinedBy: join, other.conditions, joinedBy: other.join)
    }
}

/// What takes the place of a list's filter in one step.
enum TransactionFilterTarget: Hashable, Sendable {
    case preset(TransactionStatusFilter)
    case saved(SavedTransactionFilter)

    /// Nil for a saved filter Actualist cannot run.
    var draft: TransactionFilterDraft? {
        switch self {
        case .preset(let preset): TransactionFilterDraft(preset: preset)
        case .saved(let filter): TransactionFilterDraft(filter)
        }
    }
}

/// The one filter of a transaction list: nothing, a quick filter, a saved filter, or conditions set by
/// hand, with the Uncategorized list as their scope when they narrow it. The search and the account
/// are not part of it.
///
/// `AccountTransactionsViewModel.changeFilters` is the only way a list changes it. A replacement that
/// can lose something goes through `TransactionFilterReplacement` first.
struct TransactionFilterSelection: Hashable, Sendable {
    /// The saved filter the conditions came from, as this list last read it.
    private struct Origin: Hashable, Sendable {
        let id: String
        let name: String
        let saved: TransactionFilterDraft
    }

    /// A quick filter without conditions, or `.uncategorized` with or without them.
    private(set) var preset: TransactionStatusFilter = .all
    private(set) var conditions: [SavedFilterCondition] = []
    private(set) var join: TransactionQueryJoin = .and
    private var origin: Origin?
    /// Rises with every accepted change, also one that ends where it began. Work that waited compares
    /// it, because a list that looks untouched may have been changed and cleared meanwhile.
    private(set) var revision: UInt64 = 0

    var savedFilterID: String? { origin?.id }
    var isEmpty: Bool { preset == .all && conditions.isEmpty }
    /// The quick filter to mark as chosen. Nil when conditions decide the list.
    var chosenPreset: TransactionStatusFilter? { conditions.isEmpty ? preset : nil }

    /// Decides only which rows the list shows. It drops repeated conditions and their order, so
    /// nothing that saves or compares conditions may start from it.
    var query: TransactionFeedQuery {
        TransactionFeedQuery(status: preset, conditionsJoin: join, conditions: conditions.map(\.query))
    }

    /// The filter as conditions, a quick filter included.
    var draft: TransactionFilterDraft {
        guard !conditions.isEmpty else { return TransactionFilterDraft(preset: preset) }
        return TransactionFilterDraft(conditions: conditions, join: join, isUncategorized: preset == .uncategorized)
    }

    // MARK: - Changes

    mutating func replace(with target: TransactionFilterTarget) {
        switch target {
        case .preset(let preset):
            guard self.preset != preset || !conditions.isEmpty else { return }
            set(preset: preset, TransactionFilterDraft(), origin: nil)
        case .saved(let filter):
            guard let saved = TransactionFilterDraft(filter) else { return }
            set(preset: .all, saved, origin: Origin(id: filter.id, name: filter.name, saved: saved))
        }
    }

    /// What More Filters applies. Conditions keep the saved filter they came from until none is left.
    mutating func apply(_ draft: TransactionFilterDraft) {
        set(
            preset: draft.isUncategorized ? .uncategorized : .all,
            draft.conditions.isEmpty ? TransactionFilterDraft() : draft,
            origin: draft.conditions.isEmpty || draft.isUncategorized ? nil : origin
        )
    }

    /// The saved filter is gone. What it filtered stays, as conditions of its own.
    mutating func forgetSavedFilter() {
        guard origin != nil else { return }
        origin = nil
        revision &+= 1
    }

    mutating func reset() {
        set(preset: .all, TransactionFilterDraft(), origin: nil)
    }

    private mutating func set(preset: TransactionStatusFilter, _ draft: TransactionFilterDraft, origin: Origin?) {
        self.preset = preset
        conditions = draft.conditions
        join = draft.join
        self.origin = origin
        revision &+= 1
    }

    // MARK: - Compared with what is saved

    /// Whether these conditions are kept nowhere else. Without a readable list of saved filters, the
    /// version this list last read decides; when nothing can be compared they count as unsaved.
    func isUnsaved(comparedWith lookup: SavedTransactionFilterLookup) -> Bool {
        guard !conditions.isEmpty else { return false }
        guard let origin else { return true }
        let saved: TransactionFilterDraft? = switch lookup {
        case .live(let filter): TransactionFilterDraft(filter)
        case .unknown: origin.saved
        case .missing, .deleted: nil
        }
        return saved.map { !$0.isSame(as: draft) } ?? true
    }

    /// Whether the list already shows the target, so that picking it again changes nothing.
    func isShowing(_ target: TransactionFilterTarget, comparedWith lookup: SavedTransactionFilterLookup) -> Bool {
        switch target {
        case .preset(let preset): chosenPreset == preset
        case .saved(let filter): savedFilterID == filter.id && !isUnsaved(comparedWith: lookup)
        }
    }

    /// The saved filter's current name, or the last one this list read.
    func savedFilterName(_ lookup: SavedTransactionFilterLookup) -> String? {
        guard let origin else { return nil }
        let name = if case .live(let filter) = lookup { filter.name } else { origin.name }
        return SavedTransactionFilterPresentation.displayName(name)
    }
}
