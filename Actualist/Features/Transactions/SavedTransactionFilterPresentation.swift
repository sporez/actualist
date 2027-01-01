import Foundation

/// What the pill over a filtered list names.
enum TransactionFilterPill: Equatable {
    case preset(TransactionStatusFilter)
    case conditions(count: Int, savedFilterTitle: String?, isDefault: Bool)
}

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
        case .failing(let text): "“\(text)” does not name text a transaction can be compared with, so the filter cannot be used"
        case .unreadable: "A condition in this filter could not be read, so the filter cannot be used"
        }
    }

    static func name(of filter: SavedTransactionFilter) -> String {
        displayName(filter.name)
    }

    static func displayName(_ name: String) -> String {
        name.isEmpty ? "Unnamed Filter" : name
    }

    /// The list's one filter pill. Actual names the active saved filter too, and marks it once the
    /// list's conditions differ from it. Nil without a filter.
    static func pill(
        _ filters: TransactionFilterSelection, savedAs lookup: SavedTransactionFilterLookup, defaultFilterID: String?
    ) -> TransactionFilterPill? {
        guard !filters.isEmpty else { return nil }
        if let preset = filters.chosenPreset { return .preset(preset) }
        let title = filters.savedFilterName(lookup).map {
            filters.isUnsaved(comparedWith: lookup) ? "\($0) (modified)" : $0
        }
        return .conditions(
            // The Uncategorized scope is one more row of the editor.
            count: filters.conditions.count + (filters.preset == .uncategorized ? 1 : 0),
            savedFilterTitle: title,
            isDefault: title != nil && filters.savedFilterID == defaultFilterID
        )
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
        } else if let text = notesText(condition) {
            parts = ["notes", text]
        } else if condition.operation != "onBudget", condition.operation != "offBudget" {
            parts.append(RulePresentation.valueText(
                condition.value, field: condition.field, options: options, currency: currency, locale: locale
            ))
        }
        return RulePresentation.capitalizingFirst(parts.joined(separator: " "))
    }

    /// Nil for a condition whose value reads as it is stored.
    private static func notesText(_ condition: RuleCondition) -> String? {
        guard case .notes(let notes)? = TransactionQueryCondition(savedRuleCondition: condition),
              let operand = notes.operand else { return nil }
        switch (notes.operation, operand) {
        case (.isEqual, .text("")): return "is empty"
        case (.isNotEqual, .text("")): return "is not empty"
        case (.isEqual, .field(let field)): return "is the same as the \(field.title)"
        case (.isNotEqual, .field(let field)): return "is not the same as the \(field.title)"
        case (_, .field(let field)): return "matches the pattern in the \(field.title)"
        default: return nil
        }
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
