import Foundation

/// Pure, stateless owner of payee-rule editor draft interpretation and payload
/// normalization.
///
/// This type holds no `AppState`, repository, or SwiftUI dependency and exists so
/// the rule-editor views can render layout and bind controls while a single,
/// testable seam decides Actual-compatible `RuleCondition`/`RuleAction` field,
/// type, operation, and value shapes.
///
/// It owns:
/// - the default `RuleJSONValue` for each `RuleCondition.ValueKind`;
/// - value-shape normalization when a condition's operation changes
///   (``valueForChangedOperation(currentValue:operation:field:)``);
/// - field-change re-derivation for `RuleCondition`
///   (``condition(afterFieldChange:from:)``);
/// - date range bounds and recurring date values;
/// - action opening, operation, field and allocation changes, and split grouping;
/// - native amount values <-> Actual minor-units conversion;
/// - range `num1`/`num2` get/set for `isbetween` values;
/// - exact Actual day ids <-> native calendar selections;
/// - multi-value array add/remove and payee selection.
///
/// Behavior intentionally mirrors the inline logic previously embedded in the
/// rule-editor SwiftUI views; the views now call these functions and assign the
/// result rather than interpreting payload values in binding setters.
enum RuleEditorDraftState {
    // MARK: Default value for a value kind

    /// The default `RuleJSONValue` a freshly-changed field/operation should hold.
    /// `date` uses the shared gregorian `yyyy-MM-dd` formatter so a new date
    /// condition round-trips through Actual's strict date parser.
    static func defaultValue(for kind: RuleCondition.ValueKind?) -> RuleJSONValue {
        switch kind {
        case .boolean: .bool(false)
        case .number: .number(0)
        case .date: dateValue(from: Date())
        case .string: .string("")
        case .id, nil: .null
        }
    }

    // MARK: Condition — operation change

    /// The value a condition holds after its operator changes. `oneOf`/`notOneOf` take a list and
    /// every other operator collapses one to its first entry, including on and off budget, which
    /// keep the account. `isbetween` takes both bounds (Actual's `rangeForCondition`) and leaving
    /// it keeps the first one. A recurrence passes through.
    static func valueForChangedOperation(
        currentValue: RuleJSONValue,
        operation: String,
        field: String
    ) -> RuleJSONValue {
        if operation == "oneOf" || operation == "notOneOf" {
            if case .array = currentValue { return currentValue }
            return currentValue == .null ? .array([]) : .array([currentValue])
        }
        let kind = RuleCondition.valueKind(for: field)
        if case .array(let values) = currentValue {
            return values.first ?? emptyConditionValue(for: kind)
        }
        if operation == "isbetween" {
            let range = range(for: currentValue, kind: kind)
            return .object(["num1": range.first, "num2": range.second])
        }
        if case .object = currentValue, !currentValue.isRecurrence {
            return range(for: currentValue, kind: kind).first
        }
        return currentValue
    }

    /// Both bounds from a range, half a range or a single value. A missing bound copies the other;
    /// with neither, an amount starts at zero and a date at today, as Actual does.
    private static func range(
        for value: RuleJSONValue,
        kind: RuleCondition.ValueKind?
    ) -> (first: RuleJSONValue, second: RuleJSONValue) {
        let raw: (RuleJSONValue?, RuleJSONValue?)
        if case .object(let pair) = value {
            raw = (pair["num1"], pair["num2"])
        } else {
            raw = (value, value)
        }
        func bound(_ candidate: RuleJSONValue?) -> RuleJSONValue? {
            switch candidate {
            case .some(.string(let text)) where kind == .date && !text.isEmpty: candidate
            case .some(.number) where kind != .date: candidate
            default: nil
            }
        }
        let first = bound(raw.0) ?? bound(raw.1) ?? (kind == .date ? defaultValue(for: .date) : .number(0))
        return (first, bound(raw.1) ?? first)
    }

    // MARK: Condition — field change

    /// A condition moved to another editor field. As in Actual, the operator and value survive only
    /// between two text or two amount fields that both allow the operator, never from `isbetween`.
    /// Otherwise, even on choosing the same field again, it starts over empty.
    static func condition(
        afterFieldChange newField: String,
        from condition: RuleCondition
    ) -> RuleCondition {
        var updated = condition
        let previousKind = RuleCondition.valueKind(for: condition.field)
        let newKind = RuleCondition.valueKind(for: newField)
        updated.field = RuleCondition.serializedField(newField)
        updated.options = RuleCondition.options(for: newField)
        updated.type = newKind?.rawValue
        let operations = RuleCondition.operations(for: newField)
        let keepsValue = (newKind == .string || newKind == .number)
            && previousKind == newKind
            && condition.operation != "isbetween"
            && operations.contains(condition.operation)
        if !keepsValue {
            updated.operation = operations.first ?? "is"
            updated.value = emptyConditionValue(for: newKind)
        }
        return updated
    }

    /// An empty condition value. A date stays blank, which keeps the rule unsavable.
    private static func emptyConditionValue(for kind: RuleCondition.ValueKind?) -> RuleJSONValue {
        kind == .date ? .null : defaultValue(for: kind)
    }

    // MARK: Action — opening

    /// An editable rule as the editor holds it, matching Actual's loader: actions
    /// grouped by split, with the field and type Actual saves for each operation.
    static func openedDraft(_ draft: RuleDraft) -> RuleDraft {
        var opened = draft
        opened.actions = draft.actions.enumerated()
            .sorted { ($0.element.splitIndex ?? 0, $0.offset) < ($1.element.splitIndex ?? 0, $1.offset) }
            .map { loadedAction($0.element) }
        return opened
    }

    private static func loadedAction(_ action: RuleAction) -> RuleAction {
        var loaded = action
        switch action.operation {
        case "set":
            guard let field = action.editorField, let kind = RuleCondition.valueKind(for: field) else { break }
            loaded.field = RuleCondition.serializedField(field)
            loaded.type = kind.rawValue
            if kind == .string, action.value == .null { loaded.value = .string("") }
        case "prepend-notes", "append-notes":
            loaded.field = "notes"
            loaded.type = RuleCondition.ValueKind.id.rawValue
        case "delete-transaction":
            loaded.field = nil
            loaded.type = nil
        case "set-split-amount":
            loaded.field = nil
            loaded.type = RuleCondition.ValueKind.number.rawValue
            if action.splitMethod == "fixed-percent", case .string(let text) = action.value,
               let percent = Double(text) {
                loaded.value = .number(percent)
            }
        case "link-schedule":
            loaded.field = nil
            loaded.type = RuleCondition.ValueKind.id.rawValue
        default:
            break
        }
        return loaded
    }

    // MARK: Action — operation, field and allocation changes

    /// As in Actual, a changed operation keeps the field, type and split and
    /// clears the value.
    static func action(
        afterOperationChange operation: String,
        from action: RuleAction
    ) -> RuleAction {
        guard operation != action.operation else { return action }
        var updated = action
        updated.operation = operation
        updated.value = switch action.type.flatMap(RuleCondition.ValueKind.init(rawValue:)) {
        case .string: .string("")
        case .boolean where operation == "set": .bool(false)
        default: .null
        }
        updated.options = options(of: action, removing: ["template"])
        return updated
    }

    /// A changed set field starts over empty, even on choosing the same field again.
    static func action(
        afterFieldChange newField: String,
        from action: RuleAction
    ) -> RuleAction {
        var updated = action
        let kind = RuleCondition.valueKind(for: newField)
        updated.field = RuleCondition.serializedField(newField)
        updated.type = kind?.rawValue
        updated.value = emptyActionValue(for: kind)
        updated.options = options(of: action, removing: ["template", "formula"])
        return updated
    }

    /// A percentage is clamped as Actual's percent input does it. An amount that
    /// is not a whole stored amount is cleared, which keeps the rule unsavable.
    static func action(
        afterMethodChange method: String,
        from action: RuleAction
    ) -> RuleAction {
        guard method != action.splitMethod else { return action }
        var updated = action
        var kept = options(of: action, removing: method == "formula" ? ["template"] : ["template", "formula"])
        kept["method"] = .string(method)
        updated.options = kept
        switch method {
        case "fixed-percent":
            updated.value = .number(clampedPercent(minorUnits(in: action.value) ?? 0))
        case "fixed-amount":
            if action.value.isStorableRuleAmount { break }
            updated.value = .null
        default:
            break
        }
        return updated
    }

    /// The value a control commits to an action. Cleared text stays text.
    static func actionValue(_ value: RuleJSONValue, for action: RuleAction) -> RuleJSONValue {
        let holdsText = ["prepend-notes", "append-notes"].contains(action.operation)
            || action.type == RuleCondition.ValueKind.string.rawValue
            || action.type == RuleCondition.ValueKind.date.rawValue
        return value == .null && holdsText ? .string("") : value
    }

    /// Formula allocation is offered only to an action that already has one.
    static func allocationMethods(for action: RuleAction) -> [String] {
        ["fixed-amount", "fixed-percent", "remainder"]
            + (action.options?["formula"] != nil || action.splitMethod == "formula" ? ["formula"] : [])
    }

    private static func options(of action: RuleAction, removing keys: [String]) -> [String: RuleJSONValue] {
        (action.options ?? [:]).filter { !keys.contains($0.key) }
    }

    private static func emptyActionValue(for kind: RuleCondition.ValueKind?) -> RuleJSONValue {
        switch kind {
        case .string, .date: .string("")
        case .boolean: .bool(false)
        case .id, .number, nil: .null
        }
    }

    private static func clampedPercent(_ percent: Double) -> Double {
        percent.isFinite ? min(max(percent, 0), 100) : 0
    }

    // MARK: Action list and splits

    static func splitIndices(_ actions: [RuleAction]) -> [Int] {
        Set(actions.compactMap(\.splitIndex).filter { $0 > 0 }).sorted()
    }

    /// Adds a set action for the first field its group does not set yet.
    static func addingAction(toSplit splitIndex: Int, in actions: [RuleAction]) -> [RuleAction] {
        let used = Set(actions.filter { ($0.splitIndex ?? 0) == splitIndex }.compactMap(\.editorField))
        let field = RuleAction.setFields(splitIndex: splitIndex).first { !used.contains($0) } ?? "category"
        let kind = RuleCondition.valueKind(for: field)
        let added = RuleAction(
            operation: "set",
            field: RuleCondition.serializedField(field),
            value: emptyActionValue(for: kind),
            type: kind?.rawValue,
            options: splitIndex > 0 ? ["splitIndex": .number(Double(splitIndex))] : nil
        )
        var updated = actions
        let position = actions.lastIndex { ($0.splitIndex ?? 0) <= splitIndex }.map { $0 + 1 } ?? 0
        updated.insert(added, at: position)
        return updated
    }

    /// A new split starts with an equal share of the remainder, as in Actual.
    static func addingSplit(to actions: [RuleAction]) -> [RuleAction] {
        let index = (splitIndices(actions).last ?? 0) + 1
        guard index < 100 else { return actions }
        return actions + [RuleAction(
            operation: "set-split-amount",
            type: RuleCondition.ValueKind.number.rawValue,
            options: ["method": .string("remainder"), "splitIndex": .number(Double(index))]
        )]
    }

    /// Removes a split's actions and renumbers the splits after it.
    static func removingSplit(_ splitIndex: Int, from actions: [RuleAction]) -> [RuleAction] {
        actions.compactMap { action in
            let index = action.splitIndex ?? 0
            guard index != splitIndex else { return nil }
            guard index > splitIndex else { return action }
            var updated = action
            updated.options?["splitIndex"] = .number(Double(index - 1))
            return updated
        }
    }

    /// Actual keeps a split's allocation and a schedule link; only removing the
    /// split removes the allocation.
    static func canRemove(_ action: RuleAction) -> Bool {
        action.operation != "set-split-amount" && action.operation != "link-schedule"
    }

    /// A schedule's Date condition is also the schedule's date rule.
    static func canRemove(_ condition: RuleCondition, isScheduleOwned: Bool) -> Bool {
        !isScheduleOwned || condition.field != "date"
    }

    // MARK: Native amount values <-> minor units

    /// The Actual minor-units `Double` carried by an amount value, whether stored
    /// as `.number` or a numeric `.string`. Returns `nil` for non-numeric shapes.
    static func minorUnits(in raw: RuleJSONValue) -> Double? {
        switch raw {
        case .number(let number): number
        case .string(let text): Double(text)
        default: nil
        }
    }

    /// The text an amount field starts from: Actual's `forEdit` of the stored minor units, or
    /// empty for a missing or non-numeric value.
    static func amountEditText(_ raw: RuleJSONValue, currency: BudgetCurrency = .usd) -> String {
        guard let number = minorUnits(in: raw),
              let minorUnits = Int(exactly: number.rounded()) else {
            return ""
        }
        return BudgetMoneyInputFormat.editText(minorUnits: minorUnits, currency: currency)
    }

    /// The value an amount field commits, read the way Actual's `AmountInput` does (`fromEdit`).
    /// Blank text clears the value (`.null`, which keeps the rule unsavable). Unreadable text
    /// returns `nil` so the caller keeps the current value.
    static func amountValue(fromText text: String, currency: BudgetCurrency = .usd) -> RuleJSONValue? {
        switch BudgetMoneyInputFormat.minorUnits(text, currency: currency) {
        case .success(let minorUnits): .number(Double(minorUnits))
        case .failure(.empty): .null
        case .failure: nil
        }
    }

    /// Editable display text for a non-amount scalar value. Numbers are shown
    /// without currency conversion; `null`/`bool`/`array`/`object` render empty.
    static func editableString(_ raw: RuleJSONValue) -> String {
        switch raw {
        case .string(let text): text
        case .number(let number): editableAmount(number)
        case .null: ""
        case .bool, .array, .object: ""
        }
    }

    // MARK: Range (isbetween) get/set

    /// The starting text for one bound of an `isbetween` range object.
    static func rangeEditText(
        _ raw: RuleJSONValue,
        key: String,
        currency: BudgetCurrency = .usd
    ) -> String {
        guard case .object(let range) = raw, let cell = range[key] else { return "" }
        return amountEditText(cell, currency: currency)
    }

    /// Sets one bound of an `isbetween` range object from committed text, creating the object when
    /// the current value is not already a range. `nil` when the text is unreadable.
    static func rangeValue(
        fromText text: String,
        current: RuleJSONValue,
        key: String,
        currency: BudgetCurrency = .usd
    ) -> RuleJSONValue? {
        guard let amount = amountValue(fromText: text, currency: currency) else { return nil }
        var range: [String: RuleJSONValue]
        if case .object(let existing) = current {
            range = existing
        } else {
            range = [:]
        }
        range[key] = amount
        return .object(range)
    }

    /// The amount field named `key` (`"value"` for a plain amount, else a range bound): its starting text.
    static func amountFieldEditText(key: String, value: RuleJSONValue, currency: BudgetCurrency = .usd) -> String {
        if key == percentFieldKey { return percentEditText(value, currency: currency) }
        return key == amountFieldKey
            ? amountEditText(value, currency: currency)
            : rangeEditText(value, key: key, currency: currency)
    }

    /// The whole value after committing `text` in the amount field named `key`; `nil` when unreadable.
    static func amountFieldValue(
        key: String,
        text: String,
        current: RuleJSONValue,
        currency: BudgetCurrency = .usd
    ) -> RuleJSONValue? {
        if key == percentFieldKey { return percentValue(fromText: text, currency: currency) }
        return key == amountFieldKey
            ? amountValue(fromText: text, currency: currency)
            : rangeValue(fromText: text, current: current, key: key, currency: currency)
    }

    static let amountFieldKey = "value"
    static let percentFieldKey = "percent"

    /// A percentage is typed with the budget's separators and two decimals,
    /// whatever the currency shows.
    private static func percentFormat(_ currency: BudgetCurrency) -> BudgetCurrency {
        BudgetCurrency(code: currency.code, displayDecimalPlaces: 2, hideFraction: false, numberFormat: currency.numberFormat)
    }

    private static func percentEditText(_ raw: RuleJSONValue, currency: BudgetCurrency) -> String {
        guard let percent = minorUnits(in: raw) else { return "" }
        return BudgetMoneyInputFormat.editText(
            minorUnits: Int((clampedPercent(percent) * 100).rounded()),
            currency: percentFormat(currency)
        )
    }

    /// Blank is 0 and the result stays within 0 to 100, as in Actual's percent input.
    private static func percentValue(fromText text: String, currency: BudgetCurrency) -> RuleJSONValue? {
        switch BudgetMoneyInputFormat.minorUnits(text, currency: percentFormat(currency)) {
        case .success(let hundredths): .number(clampedPercent(Double(hundredths) / 100))
        case .failure(.empty): .number(0)
        case .failure: nil
        }
    }

    // MARK: Exact date selection

    /// Returns a native calendar selection only for a complete Actual day id.
    /// Year- and month-only `is` conditions stay in their lossless text form.
    static func dateSelection(_ raw: RuleJSONValue) -> Date? {
        guard case .string(let dayID) = raw,
              let date = ActualDateOnly.date(from: dayID, timeZone: .current),
              dateValue(from: date) == raw else {
            return nil
        }
        return date
    }

    /// Stores the calendar day shown by a native date picker as Actual's
    /// `yyyy-MM-dd` string without converting the selection through UTC.
    static func dateValue(from date: Date) -> RuleJSONValue {
        .string(dayID(from: date))
    }

    static func dayID(from date: Date) -> String {
        ActualDateOnly.dayID(from: date, timeZone: .current)
    }

    // MARK: Date range and recurrence

    /// One bound of a date range, `.null` when it is missing.
    static func dateBound(_ raw: RuleJSONValue, key: String) -> RuleJSONValue {
        guard case .object(let range) = raw else { return .null }
        return range[key] ?? .null
    }

    /// The range with one bound replaced; the other bound and the stored order are kept.
    static func dateRangeValue(setting bound: RuleJSONValue, key: String, in current: RuleJSONValue) -> RuleJSONValue {
        var range: [String: RuleJSONValue] = [:]
        if case .object(let existing) = current { range = existing }
        range[key] = bound
        return .object(range)
    }

    /// The recurrence editor's state for a stored recurrence. Unfinished interval or occurrence
    /// text comes back as typed.
    static func recurrenceDraft(_ raw: RuleJSONValue) -> ScheduleEditorDraft? {
        guard case .object(var config) = raw, raw.isRecurrence else { return nil }
        func unfinishedText(_ key: String) -> String? {
            guard case .string(let text) = config[key],
                  Int(text).map({ $0 > 0 }) != true else { return nil }
            config[key] = .number(1)
            return text
        }
        let interval = unfinishedText("interval")
        let count = unfinishedText("endOccurrences")
        guard let recurrence = try? ScheduleRuleProjection.recurrence(from: .object(config)) else { return nil }
        var draft = ScheduleEditorDraft(todayDayID: recurrence.startDayID)
        draft.load(recurrence)
        if let interval { draft.intervalText = interval }
        if let count { draft.endingCountText = count }
        return draft
    }

    /// The value for an edited recurrence. Unfinished interval or occurrence text is stored as
    /// typed, which keeps the rule unsavable. `nil` when the rest does not form a recurrence.
    static func recurrenceValue(_ draft: ScheduleEditorDraft) -> RuleJSONValue? {
        var candidate = draft
        candidate.dateMode = .recurring
        let hasInterval = Int(draft.intervalText).map { $0 > 0 } == true
        let hasInvalidCount = candidate.hasInvalidEndingCount
        if !hasInterval { candidate.intervalText = "1" }
        if hasInvalidCount { candidate.endingCountText = "1" }
        guard case .recurring(let recurrence, _) = candidate.dateRule() else { return nil }
        var config = ScheduleRuleMutation.recurrenceConfig(recurrence)
        if !hasInterval { config["interval"] = .string(draft.intervalText) }
        if hasInvalidCount { config["endOccurrences"] = .string(draft.endingCountText) }
        return .object(config)
    }

    // MARK: Multi-value (oneOf / notOneOf)

    /// The string identifiers stored in a multi-value array, ignoring non-string
    /// entries defensively.
    static func selectedIDs(_ raw: RuleJSONValue) -> [String] {
        guard case .array(let values) = raw else { return [] }
        return values.compactMap { item in
            if case .string(let id) = item { return id }
            return nil
        }
    }

    /// The free-text strings stored in a multi-value array, ignoring non-string
    /// entries defensively.
    static func stringValues(_ raw: RuleJSONValue) -> [String] {
        guard case .array(let values) = raw else { return [] }
        return values.compactMap { item in
            if case .string(let text) = item { return text }
            return nil
        }
    }

    /// Appends an identifier to a multi-value array, returning the input
    /// unchanged when the identifier is already present.
    static func appendID(_ id: String, to raw: RuleJSONValue) -> RuleJSONValue {
        var ids = selectedIDs(raw)
        guard !ids.contains(id) else { return raw }
        ids.append(id)
        return .array(ids.map(RuleJSONValue.string))
    }

    /// Removes an identifier from a multi-value array.
    static func removeID(_ id: String, from raw: RuleJSONValue) -> RuleJSONValue {
        var ids = selectedIDs(raw)
        ids.removeAll { $0 == id }
        return .array(ids.map(RuleJSONValue.string))
    }

    /// Appends an empty free-text entry to a multi-value string array.
    static func appendStringValue(to raw: RuleJSONValue) -> RuleJSONValue {
        var values = stringValues(raw)
        values.append("")
        return .array(values.map(RuleJSONValue.string))
    }

    /// Removes a free-text entry from a multi-value string array by index, a
    /// no-op when the index is out of bounds.
    static func removeStringValue(at index: Int, from raw: RuleJSONValue) -> RuleJSONValue {
        var values = stringValues(raw)
        guard values.indices.contains(index) else { return raw }
        values.remove(at: index)
        return .array(values.map(RuleJSONValue.string))
    }

    /// Updates a payee-bound value after a payee pick: toggling membership for
    /// multi-value operations, or replacing the value for single-value
    /// operations.
    static func payeeValue(
        afterSelecting id: String,
        current: RuleJSONValue,
        isMultiValue: Bool
    ) -> RuleJSONValue {
        if isMultiValue {
            return selectedIDs(current).contains(id)
                ? removeID(id, from: current)
                : appendID(id, to: current)
        }
        return .string(id)
    }

    /// Renders a `Double` as an editable numeric string: an integer when the value
    /// is integral and in `Int` range, otherwise its full `Double` representation.
    static func editableAmount(_ number: Double) -> String {
        guard number.isFinite else { return "" }
        if let integer = Int(exactly: number) {
            return String(integer)
        }
        return String(number)
    }
}
