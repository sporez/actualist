import Foundation
@testable import Actualist

extension SavedFilterCondition {
    /// Conditions as Actualist itself stores them.
    static func made(_ queries: [TransactionQueryCondition]) -> [Self] {
        queries.compactMap { Self($0) }
    }

    /// Conditions as another client stored them.
    static func stored(_ json: String) -> [Self] {
        SavedTransactionFilter.stored("stored", json).filterConditions ?? []
    }
}

extension SavedTransactionFilter {
    static func stored(_ id: String, _ json: String, join: String = "and", name: String? = nil) -> Self {
        project(id: id, name: name ?? id, rawConditionsJSON: json, conditionsOperation: join, tombstone: false)
    }

    /// A saved filter with these conditions, as Actualist would have stored it.
    static func saved(_ id: String, _ queries: [TransactionQueryCondition], join: TransactionQueryJoin = .and) -> Self {
        let json = try? RuleStoredJSON.text(SavedFilterCondition.made(queries).map(\.stored))
        return stored(id, json ?? "", join: join.rawValue)
    }
}

extension TransactionFilterWorkflow {
    convenience init(
        conditions: [TransactionQueryCondition],
        join: TransactionQueryJoin = .and,
        onApply: @escaping ([TransactionQueryCondition], TransactionQueryJoin) -> Void = { _, _ in }
    ) {
        self.init(TransactionFilterDraft(conditions: SavedFilterCondition.made(conditions), join: join)) { draft in
            onApply(draft.conditions.map(\.query), draft.join)
        }
    }

    func validatedQueries() -> [TransactionQueryCondition]? { validatedConditions()?.map(\.query) }
}

/// Enters conditions with the filter editor's own controls.
extension TransactionFilterWorkflow {
    private static let dateOperations: [String: TransactionFilterDateDraft.Operation] = [
        "is": .isOn, "isapprox": .isApproximately, "gt": .isAfter, "gte": .isOnOrAfter, "lt": .isBefore, "lte": .isOnOrBefore,
    ]
    private static let amountOperations: [String: TransactionFilterAmountDraft.Operation] = [
        "is": .isEqual, "isapprox": .isApproximately, "gt": .isGreater, "gte": .isGreaterOrEqual, "lt": .isLess, "lte": .isLessOrEqual,
    ]

    /// Makes these the editor's conditions. One it opened with stays as it is. Any other is set on the
    /// field's row, over the condition that row opened with or on the empty one.
    func enter(_ conditions: [RuleJSONValue]) throws {
        for condition in conditions where !drafts.contains(where: { $0.source?.stored == condition }) {
            guard case .object(let object) = condition, case .string(let name)? = object["field"],
                  case .string(let operation)? = object["op"], let value = object["value"],
                  let index = drafts.firstIndex(where: { draft in
                      draft.field.rawValue == name && !conditions.contains { $0 == draft.source?.stored }
                  }) else { throw Self.unplanned(condition) }
            var options: [String: RuleJSONValue] = [:]
            if case .object(let values)? = object["options"] { options = values }
            var draft = drafts[index]
            guard Self.set(operation, value, options: options, in: &draft) else { throw Self.unplanned(condition) }
            drafts[index] = draft
        }
    }

    private static func unplanned(_ condition: RuleJSONValue) -> OracleReplayError {
        .malformedFixture("the editor has no control for \(condition)")
    }

    /// False for a condition these controls cannot make.
    private static func set(
        _ operation: String, _ value: RuleJSONValue, options: [String: RuleJSONValue], in draft: inout TransactionFilterConditionDraft
    ) -> Bool {
        switch (draft.field, value) {
        case (.date, .string(let text)):
            draft.date.isIncluded = true
            if let period = TransactionQueryPeriod(rawValue: text), let year = Int(text.prefix(4)) {
                draft.date.operation = period.isMonth ? .isInMonth : .isInYear
                draft.date.year = year
                if period.isMonth, let month = Int(text.suffix(2)) { draft.date.month = month }
                return operation == "is"
            }
            guard let choice = dateOperations[operation], let day = TransactionQueryDay(rawValue: text),
                  let date = TransactionFilterDateDraft.date(from: day) else { return false }
            draft.date.operation = choice
            draft.date.date = date
        case (.amount, .number(let amount)):
            guard let choice = amountOperations[operation], let minorUnits = Int(exactly: amount) else { return false }
            draft.amount.isIncluded = true
            draft.amount.choose(options["inflow"] != nil ? .inflow : options["outflow"] != nil ? .outflow : .signed)
            draft.amount.operation = choice
            draft.amount.text = BudgetMoneyInputFormat.editText(minorUnits: minorUnits, currency: .usd)
        case (.notes, .string(let text)):
            guard let choice = TransactionQueryNotesOperation(rawValue: operation) else { return false }
            draft.notes = TransactionFilterNotesDraft(operation: choice, text: text)
        case (.cleared, .bool(let isSet)), (.reconciled, .bool(let isSet)), (.transfer, .bool(let isSet)):
            draft.flag = isSet
            return operation == "is"
        case (.account, _), (.payee, _), (.category, _), (.categoryGroup, _):
            guard let choice = TransactionFilterIdentifierDraft.Operation(rawValue: operation) else { return false }
            draft.identifier.operation = choice
            for id in draft.identifier.selectedIDs { draft.identifier.toggle(id) }
            switch value {
            case .string(let text) where choice.nameOperation != nil: draft.identifier.text = text
            case .string(let id): draft.identifier.toggle(id)
            case .array(let ids):
                for case .string(let id) in ids { draft.identifier.toggle(id) }
            case .null: if !choice.isAccountBudget { draft.identifier.setIncludesNull(true) }
            default: return false
            }
        default:
            return false
        }
        return true
    }
}

/// Accepted changes, without the question `TransactionFilterReplacement` may ask first.
extension AccountTransactionsViewModel {
    var activeSavedFilterID: String? { filterSelection.savedFilterID }

    func selectFilter(
        _ filter: TransactionStatusFilter, budgetID: String?, repository: any TransactionRepositoryProtocol
    ) async {
        await changeFilters(budgetID: budgetID, repository: repository) { $0.replace(with: .preset(filter)) }?.value
    }

    func selectSavedFilter(
        _ filter: SavedTransactionFilter, budgetID: String?, repository: any TransactionRepositoryProtocol
    ) async {
        await changeFilters(budgetID: budgetID, repository: repository) { $0.replace(with: .saved(filter)) }?.value
    }

    /// Conditions set under More Filters, or with an ID those of a saved filter.
    func applyStructuredConditions(
        _ conditions: [TransactionQueryCondition],
        join: TransactionQueryJoin,
        savedFilterID: String?,
        budgetID: String?,
        repository: any TransactionRepositoryProtocol
    ) async {
        await changeFilters(budgetID: budgetID, repository: repository) { filters in
            if let savedFilterID {
                filters.replace(with: .saved(.saved(savedFilterID, conditions, join: join)))
            } else {
                filters.apply(TransactionFilterDraft(conditions: SavedFilterCondition.made(conditions), join: join))
            }
        }?.value
    }
}

@MainActor
final class RecordingDefaultFilterStore: SpendingDefaultFilterStore {
    var filterID: String?
    private(set) var writes: [String?] = []

    func defaultSpendingFilterID(budgetID: String) -> String? { filterID }

    func setDefaultSpendingFilterID(_ filterID: String?, budgetID: String) {
        self.filterID = filterID
        writes.append(filterID)
    }
}

@MainActor
private final class ShownFilters {
    var selection = TransactionFilterSelection()
}

extension SavedTransactionFiltersCoordinator {
    /// Beside a list of its own, which follows what the sheet saves.
    convenience init(
        mutationContext: SavedTransactionFilterMutationContext,
        repository: any SavedTransactionFilterRepositoryProtocol,
        conditions: [TransactionQueryCondition],
        join: TransactionQueryJoin,
        activeFilterID: String? = nil,
        defaultFilterStore: (any SpendingDefaultFilterStore)? = nil,
        currentRevisions: @escaping () -> (filters: UInt64, latest: UInt64)? = { (0, 0) },
        onActiveFilterSaved: @escaping FilterHandler = { _ in },
        onDeleted: @escaping () -> Void = {},
        onSetDefault: @escaping FilterHandler = { _ in },
        onApply: @escaping FilterHandler
    ) {
        let shown = ShownFilters()
        if let activeFilterID {
            shown.selection.replace(with: .saved(.saved(activeFilterID, conditions, join: join)))
        } else {
            shown.selection.apply(TransactionFilterDraft(conditions: SavedFilterCondition.made(conditions), join: join))
        }
        self.init(
            mutationContext: mutationContext,
            repository: repository,
            filters: { shown.selection },
            defaultFilterStore: defaultFilterStore,
            currentRevisions: currentRevisions,
            onSaved: { filter in
                shown.selection.replace(with: .saved(filter))
                onActiveFilterSaved(filter)
            },
            onDeleted: onDeleted,
            onSetDefault: onSetDefault,
            onApply: onApply
        )
    }
}
