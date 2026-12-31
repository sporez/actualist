import Foundation

/// A saved filter's conditions in words, including the ones Actualist cannot run.
enum SavedTransactionFilterPresentation {
    static func conditionTexts(
        _ conditions: [RuleCondition]?,
        options: RuleEditorOptions?,
        currency: BudgetCurrency,
        locale: Locale = .current
    ) -> [String] {
        (conditions ?? []).map { conditionText($0, options: options, currency: currency, locale: locale) }
    }

    /// Nil for one condition, where all and any are the same.
    static func joinText(conditionCount: Int, join: TransactionQueryJoin) -> String? {
        guard conditionCount > 1 else { return nil }
        return join == .and ? "Match all" : "Match any"
    }

    /// Why a filter in the list cannot be used. Nil for one that can. A condition Actual itself cannot
    /// build is not one Actualist merely lacks.
    static func unusableText(_ filter: SavedTransactionFilter) -> String? {
        switch filter.compatibility {
        case .supported: nil
        case .unsupported: "Includes conditions Actualist does not support"
        case .unreadable: "A condition in this filter could not be read, so the filter cannot be used"
        }
    }

    static func name(of filter: SavedTransactionFilter) -> String {
        filter.name.isEmpty ? "Unnamed Filter" : filter.name
    }

    /// Actual names the active saved filter and marks it once the list's conditions differ from it.
    /// A status is one more condition in Actual, so picking one after the saved filter marks it too.
    static func activeTitle(of filter: SavedTransactionFilter, filters: TransactionFilterSelection) -> String {
        isApplied(filter, filters: filters) ? name(of: filter) : "\(name(of: filter)) (modified)"
    }

    /// Whether the list shows exactly this filter. A search does not count.
    static func isApplied(_ filter: SavedTransactionFilter, filters: TransactionFilterSelection) -> Bool {
        filters.status == .all && !isModified(filter, filters: filters)
    }

    static func isModified(_ filter: SavedTransactionFilter, filters: TransactionFilterSelection) -> Bool {
        guard let saved = filter.filterConditions, let join = filter.queryJoin else { return true }
        return !SavedFilterCondition.areSame(saved, joinedBy: join, filters.conditions, joinedBy: filters.join)
    }

    private static func conditionText(
        _ condition: RuleCondition,
        options: RuleEditorOptions?,
        currency: BudgetCurrency,
        locale: Locale
    ) -> String {
        guard let kind = RuleCondition.valueKind(for: condition.field) else { return "Unsupported condition" }
        var parts = [
            RulePresentation.fieldName(condition.editorField).lowercased(),
            operationText(condition, kind: kind),
        ]
        if condition.value == .null, kind == .id {
            if condition.operation == "is" || condition.operation == "isNot" { parts.append("empty") }
        } else if condition.operation != "onBudget", condition.operation != "offBudget" {
            parts.append(RulePresentation.valueText(
                condition.value, field: condition.field, options: options, currency: currency, locale: locale
            ))
        }
        return RulePresentation.capitalizingFirst(parts.joined(separator: " "))
    }

    private static func operationText(_ condition: RuleCondition, kind: RuleCondition.ValueKind) -> String {
        guard kind == .date else { return RulePresentation.operationName(condition.operation).lowercased() }
        switch condition.operation {
        case "is":
            // A whole month or year is stored without its day.
            if case .string(let value) = condition.value, value.count < 10 { return "is in" }
            return "is"
        case "gt": return "is after"
        case "gte": return "is on or after"
        case "lt": return "is before"
        case "lte": return "is on or before"
        default: return RulePresentation.operationName(condition.operation).lowercased()
        }
    }
}
