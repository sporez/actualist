import Foundation
import Testing
@testable import Actualist

/// One filter at a time, and the question before a replacement loses conditions that are saved nowhere.
///
/// Oracle gap: Actual has no quick filters and never asks, so only its settled replacement of one saved
/// filter by another is compared, in `TransactionQueryOracleReplayTests`.
@MainActor
struct TransactionFilterReplacementTests {
    private static let budgetID = "budget"
    /// Two conditions that store the same, so that removing one changes no row.
    private static let twice = SavedTransactionFilter.stored(
        "twice", #"[{"field":"account","op":"onBudget","value":"x"},{"field":"account","op":"onBudget","value":"x"}]"#
    )
    private static let other = SavedTransactionFilter.saved("other", [.category(.equals("food"))])
    private static let custom = SavedFilterCondition.made([.payee(.equals("p"))])

    @MainActor
    private final class List {
        let model: AccountTransactionsViewModel
        let repository = AccountTransactionsRecordingRepository()
        let defaults = RecordingDefaultFilterStore()
        var isCurrent = true
        var saved: [String: SavedTransactionFilterLookup] = ["twice": .live(TransactionFilterReplacementTests.twice), "other": .live(TransactionFilterReplacementTests.other)]

        init(isSpending: Bool = true, _ state: Shown = .custom) {
            model = AccountTransactionsViewModel(
                scope: isSpending ? .spending : .account(AccountTransactionsViewModelTests.account)
            )
            model.changeFilters(budgetID: TransactionFilterReplacementTests.budgetID, repository: repository) { state.show(in: &$0) }
        }

        var replacement: TransactionFilterReplacement { model.filterReplacement }
        var filters: TransactionFilterSelection { model.filterSelection }
        var lookup: SavedTransactionFilterLookup { context.activeFilter(of: filters) }

        var context: TransactionFilterContext {
            TransactionFilterContext(
                budgetID: TransactionFilterReplacementTests.budgetID, generation: 1, repository: repository, defaultFilterStore: defaults,
                isCurrent: { self.isCurrent }, lookup: { self.saved[$0] ?? .missing }
            )
        }

        @discardableResult
        func pick(
            _ target: TransactionFilterTarget, setsDefault: Bool = false, from host: TransactionFilterReplacement.Host = .list
        ) -> TransactionFilterReplacement.Request? {
            replacement.replace(with: target, setsDefault: setsDefault, from: host, in: context)
            return replacement.question(in: host)
        }
    }

    enum Shown: CaseIterable, Sendable {
        case nothing, quickFilter, uncategorized, savedFilter
        case conditionAdded, duplicateRemoved, custom, uncategorizedNarrowed

        var isUnsaved: Bool {
            switch self {
            case .nothing, .quickFilter, .uncategorized, .savedFilter: false
            case .conditionAdded, .duplicateRemoved, .custom, .uncategorizedNarrowed: true
            }
        }

        @MainActor
        func show(in filters: inout TransactionFilterSelection) {
            switch self {
            case .nothing: break
            case .quickFilter: filters.replace(with: .preset(.cleared))
            case .uncategorized: filters.replace(with: .preset(.uncategorized))
            case .savedFilter: filters.replace(with: .saved(TransactionFilterReplacementTests.twice))
            case .conditionAdded:
                filters.replace(with: .saved(TransactionFilterReplacementTests.twice))
                filters.apply(TransactionFilterDraft(conditions: filters.conditions + TransactionFilterReplacementTests.custom))
            case .duplicateRemoved:
                filters.replace(with: .saved(TransactionFilterReplacementTests.twice))
                filters.apply(TransactionFilterDraft(conditions: Array(filters.conditions.dropFirst())))
            case .custom: filters.apply(TransactionFilterDraft(conditions: TransactionFilterReplacementTests.custom))
            case .uncategorizedNarrowed: filters.apply(TransactionFilterDraft(conditions: TransactionFilterReplacementTests.custom, isUncategorized: true))
            }
        }
    }

    @Test(arguments: Shown.allCases, [true, false])
    func eachPickReplacesEverythingAndAsksOnlyWhenSomethingUnsavedWouldBeLost(_ shown: Shown, isSpending: Bool) {
        let targets: [TransactionFilterTarget] = [
            .preset(.all), .preset(.cleared), .preset(.uncategorized), .saved(Self.twice), .saved(Self.other),
        ]
        for target in targets {
            let list = List(isSpending: isSpending, shown)
            let before = list.filters
            #expect(before.isUnsaved(comparedWith: list.lookup) == shown.isUnsaved)
            let wasShowing = before.isShowing(target, comparedWith: list.lookup)

            let question = list.pick(target)

            #expect((question != nil) == (shown.isUnsaved && target != .preset(.all)), "\(target)")
            if let question {
                #expect(list.filters == before)
                list.replacement.confirm(question.id)
            }
            #expect(list.replacement.question(in: .list) == nil)
            #expect(list.filters.isShowing(target, comparedWith: list.lookup), "\(target)")
            #expect(list.filters.draft.isSame(as: target.draft ?? TransactionFilterDraft()), "\(target)")
            #expect((list.filters == before) == wasShowing, "\(target)")
        }
    }

    /// Conditions typed by hand can be the very ones picked. The question names a changed saved filter.
    @Test func theSameConditionsAreReplacedWithoutAsking() {
        let typed = List()
        typed.model.changeFilters(budgetID: Self.budgetID, repository: typed.repository) {
            $0.apply(TransactionFilterDraft(conditions: SavedFilterCondition.made([.category(.equals("food"))])))
        }
        #expect(typed.pick(.saved(Self.other)) == nil && typed.filters.savedFilterID == "other")
        typed.model.changeFilters(budgetID: Self.budgetID, repository: typed.repository) {
            $0.apply(TransactionFilterDraft(preset: .cleared))
        }
        #expect(typed.pick(.preset(.cleared)) == nil && typed.filters.chosenPreset == .cleared)

        #expect(List(.custom).pick(.preset(.cleared))?.message == "Your unsaved filters will be lost.")
        let changed = List(.duplicateRemoved)
        #expect(changed.pick(.saved(Self.other), setsDefault: true)?.message
            == "Your unsaved changes to “twice” will be lost. “other” will also become the default.")
        // More Filters is a deliberate edit and clearing is explicit. Neither asks.
        #expect(changed.pick(.preset(.all)) == nil && changed.filters.isEmpty)
    }

    enum Meanwhile: CaseIterable, Sendable { case renamed, edited, deleted, unsupported }

    /// A menu or sheet can still show a filter as it was. The list holds those same conditions by hand, so
    /// judged by them nothing would be lost.
    @Test(arguments: Meanwhile.allCases, [false, true])
    func aPickIsJudgedByTheFilterAsItIsNow(_ meanwhile: Meanwhile, setsDefault: Bool) throws {
        let list = List(.nothing)
        list.model.changeFilters(budgetID: Self.budgetID, repository: list.repository) {
            $0.apply(TransactionFilterDraft(conditions: Self.other.filterConditions ?? []))
        }
        let before = list.filters
        list.saved["other"] = switch meanwhile {
        case .renamed: .live(.stored("other", Self.other.rawConditionsJSON ?? "", name: "Renamed"))
        case .edited: .live(.saved("other", [.category(.equals("rent"))]))
        case .deleted: .deleted
        case .unsupported: .live(.stored("other", #"[{"field":"notes","op":"hasTags","value":"trip","type":"string","customName":"Tag: trip","queryFilter":{"$and":[]}}]"#))
        }
        var closed = 0

        let read = list.replacement.replace(
            with: .saved(Self.other), setsDefault: setsDefault, from: .savedFilters, in: list.context, onReplaced: { closed += 1 }
        )

        let question = list.replacement.question(in: .savedFilters)
        #expect((question != nil) == (meanwhile == .edited))
        if meanwhile == .renamed {
            #expect(list.filters.savedFilterID == "other" && list.filters.savedFilterName(list.lookup) == "Renamed")
            #expect(closed == 1 && list.defaults.writes == (setsDefault ? ["other"] : []))
        } else {
            #expect(read == nil && list.filters == before && closed == 0 && list.defaults.writes.isEmpty)
        }
        guard let question else { return }
        list.replacement.confirm(question.id)
        #expect(list.filters.conditions.map(\.query) == [.category(.equals("rent"))])
        #expect(closed == 1 && list.defaults.writes == (setsDefault ? ["other"] : []))
    }

    @Test func cancelChangesNothingAndReplaceActsOnce() async throws {
        let list = List()
        list.model.searchText = "market"
        let before = list.filters
        let first = try #require(list.pick(.saved(Self.other), setsDefault: true, from: .savedFilters))
        #expect(list.replacement.question(in: .list) == nil)
        #expect(list.defaults.writes.isEmpty && list.filters == before)
        list.replacement.cancel(first.id)
        #expect(list.replacement.question(in: .savedFilters) == nil)
        #expect(list.replacement.confirm(first.id) == nil)
        #expect(list.defaults.writes.isEmpty && list.filters == before && list.model.searchText == "market")

        // The late answers to the first question leave the second and its result alone.
        let second = try #require(list.pick(.saved(Self.other), setsDefault: true, from: .savedFilters))
        list.replacement.cancel(first.id)
        list.replacement.confirm(first.id)
        #expect(list.replacement.question(in: .savedFilters)?.id == second.id && list.filters == before)
        list.replacement.confirm(second.id)
        let after = list.filters
        #expect(after.savedFilterID == "other" && list.defaults.writes == ["other"])
        list.replacement.confirm(second.id)
        list.replacement.cancel(second.id)
        #expect(list.filters == after && list.defaults.writes == ["other"])
        #expect(list.model.activeFeedQuery.text == "market")

        // One switch starts one read.
        let quick = List()
        let question = try #require(quick.pick(.preset(.cleared)))
        #expect(quick.repository.refreshFilters.isEmpty)
        await quick.replacement.confirm(question.id)?.value
        #expect(quick.replacement.confirm(question.id) == nil)
        #expect(quick.repository.refreshFilters == [.cleared])
    }

    enum Change: CaseIterable, Sendable {
        case budgetClosed, listReplaced, listChangedAndBack, activeDeleted, activeEdited
        case targetEdited, targetDeleted, targetUnreadable, listGone
        case targetRenamed, listUnread, searchChanged

        var withdraws: Bool {
            switch self {
            case .targetRenamed, .listUnread, .searchChanged: false
            default: true
            }
        }
    }

    @Test(arguments: Change.allCases)
    func aQuestionBelongsToTheStateItWasAskedAbout(_ change: Change) throws {
        let list = List(.duplicateRemoved)
        let question = try #require(list.pick(.saved(Self.other), setsDefault: true))
        let edited = SavedTransactionFilter.saved("other", [.category(.equals("rent"))])
        let renamed = SavedTransactionFilter.stored("other", Self.other.rawConditionsJSON ?? "", name: "Renamed")
        switch change {
        case .budgetClosed: list.isCurrent = false
        case .listReplaced: list.model.resetFeedSelection()
        case .listChangedAndBack:
            let draft = list.filters.draft
            list.model.changeFilters(budgetID: Self.budgetID, repository: list.repository) { $0.apply(TransactionFilterDraft()) }
            list.model.changeFilters(budgetID: Self.budgetID, repository: list.repository) { $0.apply(draft) }
        case .activeDeleted:
            list.saved["twice"] = .deleted
            DeletedSavedFilter.forget(in: list.context, list: list.model)
        case .activeEdited: list.saved["twice"] = .live(.saved("twice", [.accountOnBudget(false)]))
        case .targetEdited: list.saved["other"] = .live(edited)
        case .targetDeleted: list.saved["other"] = .deleted
        case .targetUnreadable: list.saved["other"] = .live(.stored("other", #"[{"field":"notes","op":"contains","value":""}]"#))
        case .listGone: list.replacement.withdraw(from: .list)
        case .targetRenamed: list.saved["other"] = .live(renamed)
        case .listUnread: list.saved = ["twice": .unknown, "other": .unknown]
        case .searchChanged: list.model.searchText = "market"
        }
        let before = list.filters

        #expect((list.replacement.question(in: .list) == nil) == change.withdraws)
        list.replacement.confirm(question.id)

        #expect((list.filters == before) == change.withdraws)
        #expect(list.defaults.writes == (change.withdraws ? [] : ["other"]))
        if change == .targetRenamed { #expect(list.filters.savedFilterName(list.lookup) == "Renamed") }
    }

    /// Only a read that returns the filter as deleted counts. The rows and their stored conditions stay.
    @Test func aDeletionLeavesOrdinaryConditionsAndClearsTheDefault() {
        for lookup in [SavedTransactionFilterLookup.unknown, .missing, .deleted] {
            let list = List(.savedFilter)
            let before = list.filters
            let query = list.model.activeFeedQuery
            list.defaults.filterID = "twice"
            list.saved["twice"] = lookup
            DeletedSavedFilter.forget(in: list.context, list: list.model)

            let isDeleted = if case .deleted = lookup { true } else { false }
            #expect(list.filters.savedFilterID == (isDeleted ? nil : "twice"))
            #expect(list.defaults.filterID == (isDeleted ? nil : "twice"))
            #expect(list.filters.conditions == before.conditions && list.model.activeFeedQuery == query)
            #expect(list.repository.refreshFilters.isEmpty)
            if isDeleted {
                #expect(SavedTransactionFilterPresentation.pill(list.filters, savedAs: list.lookup, defaultFilterID: nil)
                    == .conditions(count: 2, savedFilterTitle: nil, isDefault: false))
                #expect(list.pick(.preset(.cleared)) != nil)
            }
        }
    }

    @Test func onePillNamesWhatTheListShows() {
        func pill(_ shown: Shown, defaultFilterID: String? = nil) -> TransactionFilterPill? {
            let list = List(shown)
            return SavedTransactionFilterPresentation.pill(list.filters, savedAs: list.lookup, defaultFilterID: defaultFilterID)
        }
        #expect(pill(.nothing) == nil)
        #expect(pill(.quickFilter) == .preset(.cleared))
        #expect(pill(.uncategorized) == .preset(.uncategorized))
        #expect(pill(.savedFilter) == .conditions(count: 2, savedFilterTitle: "twice", isDefault: false))
        #expect(pill(.savedFilter, defaultFilterID: "twice") == .conditions(count: 2, savedFilterTitle: "twice", isDefault: true))
        #expect(pill(.duplicateRemoved) == .conditions(count: 1, savedFilterTitle: "twice (modified)", isDefault: false))
        #expect(pill(.custom) == .conditions(count: 1, savedFilterTitle: nil, isDefault: false))
        #expect(pill(.uncategorizedNarrowed) == .conditions(count: 2, savedFilterTitle: nil, isDefault: false))
        // Changed back it is the saved filter again. Edited elsewhere it is not.
        let list = List(.duplicateRemoved)
        list.model.changeFilters(budgetID: Self.budgetID, repository: list.repository) {
            $0.apply(TransactionFilterDraft(Self.twice) ?? TransactionFilterDraft())
        }
        #expect(!list.filters.isUnsaved(comparedWith: list.lookup))
        list.saved["twice"] = .live(Self.other)
        #expect(list.filters.isUnsaved(comparedWith: list.lookup))
    }
}
