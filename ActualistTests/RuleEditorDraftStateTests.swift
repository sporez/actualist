import Foundation
import Testing
@testable import Actualist

/// Focused tests for `RuleEditorDraftState` covering the pure rule-editor draft
/// logic previously embedded (untested) in SwiftUI binding setters: default
/// values per value kind, condition operation-change value normalization,
/// condition/action field-change re-derivation, action operation-change
/// re-derivation, native amount values <-> Actual minor-units, calendar dates,
/// range get/set, and
/// multi-value array mutation including payee toggle behavior.
struct RuleEditorDraftStateTests {

    // MARK: - defaultValue(for:)

    @Test func defaultValue_booleanIsFalse() {
        #expect(RuleEditorDraftState.defaultValue(for: .boolean) == .bool(false))
    }

    @Test func defaultValue_numberIsZero() {
        #expect(RuleEditorDraftState.defaultValue(for: .number) == .number(0))
    }

    @Test func defaultValue_stringIsEmpty() {
        #expect(RuleEditorDraftState.defaultValue(for: .string) == .string(""))
    }

    @Test func defaultValue_idIsNull() {
        #expect(RuleEditorDraftState.defaultValue(for: .id) == .null)
    }

    @Test func defaultValue_nilKindIsNull() {
        #expect(RuleEditorDraftState.defaultValue(for: nil) == .null)
    }

    @Test func defaultValue_dateIsGregorianDateString() {
        let value = RuleEditorDraftState.defaultValue(for: .date)
        guard case .string(let dateText) = value else {
            Issue.record("expected string date, got \(value)")
            return
        }
        #expect(dateText.count == 10)
        #expect(dateText.filter { $0 == "-" }.count == 2)
        guard let selection = RuleEditorDraftState.dateSelection(value) else {
            Issue.record("expected a valid exact-date selection")
            return
        }
        #expect(RuleEditorDraftState.dateValue(from: selection) == value)
    }

    // MARK: - valueForChangedOperation

    @Test func operationChange_onBudgetKeepsTheAccount() {
        #expect(
            RuleEditorDraftState.valueForChangedOperation(
                currentValue: .string("acct-x"), operation: "onBudget", field: "account"
            ) == .string("acct-x")
        )
    }

    @Test func operationChange_offBudgetKeepsTheFirstListedAccount() {
        #expect(
            RuleEditorDraftState.valueForChangedOperation(
                currentValue: .array([.string("a"), .string("b")]), operation: "offBudget", field: "account"
            ) == .string("a")
        )
    }

    @Test func operationChange_oneOfPreservesExistingArray() {
        let current: RuleJSONValue = .array([.string("a"), .string("b")])
        #expect(
            RuleEditorDraftState.valueForChangedOperation(
                currentValue: current, operation: "oneOf", field: "category"
            ) == current
        )
    }

    @Test func operationChange_oneOfWrapsNullAsEmptyArray() {
        #expect(
            RuleEditorDraftState.valueForChangedOperation(
                currentValue: .null, operation: "oneOf", field: "category"
            ) == .array([])
        )
    }

    @Test func operationChange_oneOfWrapsScalarAsSingleElementArray() {
        #expect(
            RuleEditorDraftState.valueForChangedOperation(
                currentValue: .string("a"), operation: "notOneOf", field: "category"
            ) == .array([.string("a")])
        )
    }

    @Test func operationChange_scalarOpCollapsesArrayToFirstElement() {
        let result = RuleEditorDraftState.valueForChangedOperation(
            currentValue: .array([.string("a"), .string("b")]), operation: "is", field: "category"
        )
        #expect(result == .string("a"))
    }

    @Test func operationChange_scalarOpCollapsesEmptyArrayToDefaultForField() {
        // An empty array under a scalar operation has no first element; fall back
        // to the default for the field's value kind (category -> id -> .null).
        let result = RuleEditorDraftState.valueForChangedOperation(
            currentValue: .array([]), operation: "is", field: "category"
        )
        #expect(result == .null)
    }

    @Test func recurrenceEdit_keepsUnfinishedTextAndStaysUnsavable() throws {
        let stored: RuleJSONValue = .object(["frequency": .string("weekly"), "start": .string("2026-10-01")])
        var draft = try #require(RuleEditorDraftState.recurrenceDraft(stored))
        draft.setIntervalText("")
        let unfinished = try #require(RuleEditorDraftState.recurrenceValue(draft))
        #expect(RuleEditorDraftState.recurrenceDraft(unfinished)?.intervalText == "")
        var condition = RuleCondition(field: "date", operation: "is", value: unfinished, type: "date")
        #expect(!condition.canRoundTripAndEvaluate)

        draft.setIntervalText("2")
        condition.value = try #require(RuleEditorDraftState.recurrenceValue(draft))
        #expect(condition.canRoundTripAndEvaluate)
        #expect(!RuleEditorDraftState.canRemove(condition, isScheduleOwned: true))
        #expect(RuleEditorDraftState.canRemove(condition, isScheduleOwned: false))
        #expect(RuleEditorDraftState.valueForChangedOperation(
            currentValue: condition.value, operation: "isapprox", field: "date"
        ) == condition.value)
    }

    @Test func operationChange_isbetweenWithNonNumberBuildsZeroRangeObject() {
        let result = RuleEditorDraftState.valueForChangedOperation(
            currentValue: .null, operation: "isbetween", field: "amount"
        )
        #expect(result == .object(["num1": .number(0), "num2": .number(0)]))
    }

    @Test func operationChange_scalarOpUnwrapsRangeObjectToFirstBound() {
        let result = RuleEditorDraftState.valueForChangedOperation(
            currentValue: .object(["num1": .number(1000), "num2": .number(2000)]),
            operation: "is",
            field: "amount"
        )
        #expect(result == .number(1000))
    }

    @Test func operationChange_scalarOpWithRangeMissingFirstBoundTakesTheOther() {
        let result = RuleEditorDraftState.valueForChangedOperation(
            currentValue: .object(["num2": .number(2000)]), operation: "gt", field: "amount"
        )
        #expect(result == .number(2000))
    }

    @Test func operationChange_isWithPlainScalarValuePassesThrough() {
        #expect(
            RuleEditorDraftState.valueForChangedOperation(
                currentValue: .string("groceries"), operation: "is", field: "notes"
            ) == .string("groceries")
        )
    }

    // MARK: - condition(afterFieldChange:from:)

    @Test func conditionFieldChange_differentFieldResetsOperationAndValue() {
        let original = RuleCondition(
            field: "category", operation: "oneOf",
            value: .array([.string("a")]), type: "id"
        )
        let updated = RuleEditorDraftState.condition(afterFieldChange: "amount", from: original)
        #expect(updated.field == "amount")
        #expect(updated.type == RuleCondition.ValueKind.number.rawValue)
        #expect(updated.options == nil)
        #expect(updated.operation == "is")
        #expect(updated.value == .number(0))
    }

    @Test func conditionFieldChange_toPayeeMapsToDescriptionSerializedField() {
        let original = RuleCondition(field: "category", operation: "is", value: .null, type: "id")
        let updated = RuleEditorDraftState.condition(afterFieldChange: "payee", from: original)
        #expect(updated.field == "description")
        #expect(updated.type == RuleCondition.ValueKind.id.rawValue)
        #expect(updated.value == .null)
    }

    @Test func conditionFieldChange_toAmountInflowSetsInflowOption() {
        let original = RuleCondition(field: "category", operation: "is", value: .null, type: "id")
        let updated = RuleEditorDraftState.condition(afterFieldChange: "amount-inflow", from: original)
        #expect(updated.field == "amount")
        #expect(updated.options == ["inflow": .bool(true)])
        #expect(updated.type == RuleCondition.ValueKind.number.rawValue)
        #expect(updated.value == .number(0))
    }

    @Test func conditionFieldChange_betweenAmountFieldsKeepsOperationAndValue() {
        let original = RuleCondition(field: "amount", operation: "gt", value: .number(500), type: "number")
        let updated = RuleEditorDraftState.condition(afterFieldChange: "amount-outflow", from: original)
        #expect(updated.operation == "gt")
        #expect(updated.value == .number(500))
        #expect(updated.options == ["outflow": .bool(true)])
    }

    @Test func dateRangeBound_keepsStoredOrderAndABlankBoundDisablesSave() {
        let reversed: RuleJSONValue = .object(["num1": .string("2026-06-01"), "num2": .string("2026-01-01")])
        var condition = RuleCondition(field: "date", operation: "isbetween", value: reversed, type: "date")
        condition.value = RuleEditorDraftState.dateRangeValue(
            setting: .string("2026-07-01"), key: "num1", in: condition.value
        )
        #expect(condition.value == .object(["num1": .string("2026-07-01"), "num2": .string("2026-01-01")]))
        #expect(condition.canRoundTripAndEvaluate)

        condition.value = RuleEditorDraftState.dateRangeValue(setting: .null, key: "num2", in: condition.value)
        #expect(!condition.canRoundTripAndEvaluate)
    }

    @Test func conditionFieldChange_toBooleanFieldSetsBoolDefault() {
        let original = RuleCondition(field: "category", operation: "is", value: .null, type: "id")
        let updated = RuleEditorDraftState.condition(afterFieldChange: "cleared", from: original)
        #expect(updated.type == RuleCondition.ValueKind.boolean.rawValue)
        #expect(updated.operation == "is")
        #expect(updated.value == .bool(false))
    }

    // MARK: - actions

    // Oracle gap: a set boolean that becomes a notes action must not store a flag as its text.
    @Test func actionOpChange_fromSetBooleanClearsToNoValue() {
        let original = RuleAction(operation: "set", field: "cleared", value: .bool(true), type: "boolean")
        let updated = RuleEditorDraftState.action(afterOperationChange: "append-notes", from: original)
        #expect(updated.value == .null)
        #expect(updated.canRoundTripAndEvaluate)
    }

    // Oracle gap: the rule that results must still run.
    @Test func actionOpChange_keptFieldStillRunsAsANotesAction() {
        let original = RuleAction(operation: "set", field: "category", value: .string("groceries"), type: "id")
        let updated = RuleEditorDraftState.action(afterOperationChange: "prepend-notes", from: original)
        #expect(updated.field == "category")
        #expect(updated.canExecuteAtRuntime)
    }

    // Oracle gap: apply-to-all delete runs, a single split's delete does not.
    @Test func actionOpChange_deleteRunsOnlyOutsideANumberedSplit() {
        for (index, runs) in [(0.0, true), (1.0, false)] {
            let original = RuleAction(operation: "set", field: "notes", value: .string("x"), type: "string",
                                      options: ["splitIndex": .number(index)])
            let updated = RuleEditorDraftState.action(afterOperationChange: "delete-transaction", from: original)
            #expect(updated.canExecuteAtRuntime == runs)
            #expect(updated.canRoundTripAndEvaluate == runs)
        }
    }

    // Oracle gap: the oracle drives no split allocation controls.
    @Test func actionMethodChange_clampsPercentAndClearsAFractionalAmount() {
        let fixed = RuleAction(operation: "set-split-amount", value: .number(2_500), type: "number",
                               options: ["method": .string("fixed-amount"), "splitIndex": .number(1)])
        var percent = RuleEditorDraftState.action(afterMethodChange: "fixed-percent", from: fixed)
        #expect(percent.value == .number(100))
        percent.value = .number(25.5)
        let amount = RuleEditorDraftState.action(afterMethodChange: "fixed-amount", from: percent)
        #expect(amount.value == .null)
        #expect(!amount.canRoundTripAndEvaluate)
        #expect(amount.splitIndex == 1)
    }

    // Oracle gap: the oracle drives no split allocation controls.
    @Test func actionMethodChange_awayFromFormulaDropsTheFormula() {
        let formula = RuleAction(operation: "set-split-amount", type: "number",
                                 options: ["method": .string("formula"), "formula": .string("=amount / 2"), "splitIndex": .number(1)])
        #expect(formula.canRoundTripAndEvaluate)
        var incomplete = formula
        incomplete.options?["formula"] = .string("=")
        #expect(!incomplete.canRoundTripAndEvaluate)
        let remainder = RuleEditorDraftState.action(afterMethodChange: "remainder", from: formula)
        #expect(remainder.options?["formula"] == nil)
        #expect(remainder.canExecuteAtRuntime)
    }

    // Oracle gap: the oracle does not type into a percent field.
    @Test func percentField_isClampedAndUsesTheBudgetsSeparators() {
        let key = RuleEditorDraftState.percentFieldKey
        for (text, percent) in [("25,5", 25.5), ("150", 100.0), ("", 0.0)] {
            #expect(RuleEditorDraftState.amountFieldValue(key: key, text: text, current: .null, currency: dotComma)
                == .number(percent))
        }
        #expect(RuleEditorDraftState.amountFieldEditText(key: key, value: .number(25.5), currency: dotComma) == "25,50")
    }

    // Oracle gap: the oracle does not add or remove splits.
    @Test func splits_areAddedInOrderAndRenumberedWhenRemoved() {
        var actions = [RuleAction(operation: "set", field: "category", value: .string("groceries"), type: "id")]
        actions = RuleEditorDraftState.addingSplit(to: RuleEditorDraftState.addingSplit(to: actions))
        actions = RuleEditorDraftState.addingAction(toSplit: 1, in: actions)
        actions = RuleEditorDraftState.addingAction(toSplit: 0, in: actions)
        #expect(actions.map { $0.splitIndex ?? 0 } == [0, 0, 1, 1, 2])
        #expect(actions[1].field == "description")

        let removed = RuleEditorDraftState.removingSplit(1, from: actions)
        #expect(removed.map { $0.splitIndex ?? 0 } == [0, 0, 1])
        #expect(removed.last?.operation == "set-split-amount")
    }

    // Oracle gap: split execution, which the editor oracle never runs, fails on a skipped number.
    @Test func splits_withASkippedNumberCannotBeSaved() {
        var draft = RuleDraft.categoryRule(payeeID: "coffee")
        draft.actions = RuleEditorDraftState.addingSplit(to: draft.actions)
        #expect(draft.canRoundTripAndEvaluate)
        draft.actions[1].options?["splitIndex"] = .number(2)
        #expect(!draft.canRoundTripAndEvaluate)
    }

    // Oracle gap: a stored row the editor will not save keeps running.
    @Test func unsavableStoredActionsStillRun() {
        for action in [
            RuleAction(operation: "set", field: "acct", value: .null, type: "id"),
            RuleAction(operation: "set", field: "amount", value: .number(12.5), type: "number")
        ] {
            #expect(!action.canRoundTripAndEvaluate)
            #expect(action.canExecuteAtRuntime)
        }
    }

    // Oracle gap: only an assigned value adds a key to a delete action stored without one.
    @Test func openedDraft_keepsADeleteActionWithoutAValueKey() throws {
        var draft = RuleDraft.categoryRule(payeeID: "coffee")
        draft.actions = try JSONDecoder().decode([RuleAction].self, from: Data(#"[{"op":"delete-transaction"}]"#.utf8))
        let opened = RuleEditorDraftState.openedDraft(draft)
        #expect(try RuleStoredJSON.text(opened.actions) == #"[{"op":"delete-transaction"}]"#)
    }

    // MARK: - native amount values <-> minor units

    @Test func minorUnits_extractsFromNumber() {
        #expect(RuleEditorDraftState.minorUnits(in: .number(1250)) == 1250)
    }

    @Test func minorUnits_extractsFromNumericString() {
        #expect(RuleEditorDraftState.minorUnits(in: .string("1250")) == 1250)
    }

    @Test func minorUnits_returnsNilForNonNumeric() {
        #expect(RuleEditorDraftState.minorUnits(in: .null) == nil)
        #expect(RuleEditorDraftState.minorUnits(in: .string("abc")) == nil)
        #expect(RuleEditorDraftState.minorUnits(in: .bool(true)) == nil)
    }

    @Test func amountEditText_writesStoredMinorUnitsLikeActualForEdit() {
        #expect(RuleEditorDraftState.amountEditText(.number(1200)) == "12.00")
        #expect(RuleEditorDraftState.amountEditText(.number(0)) == "0.00")
        #expect(RuleEditorDraftState.amountEditText(.number(1255)) == "12.55")
        #expect(RuleEditorDraftState.amountEditText(.number(123_456)) == "1,234.56")
        #expect(RuleEditorDraftState.amountEditText(.string("1250")) == "12.50")
        #expect(RuleEditorDraftState.amountEditText(.number(123_456), currency: dotComma) == "1.234,56")
    }

    @Test func amountEditText_nonNumericIsEmpty() {
        #expect(RuleEditorDraftState.amountEditText(.null) == "")
        #expect(RuleEditorDraftState.amountEditText(.string("abc")) == "")
        #expect(RuleEditorDraftState.amountEditText(.bool(true)) == "")
    }

    private var dotComma: BudgetCurrency {
        BudgetCurrency(code: "EUR", displayDecimalPlaces: 2, hideFraction: false, numberFormat: .dotComma)
    }

    @Test(arguments: [
        ("12.50", 1250.0), ("12.5", 1250.0), ("0", 0.0), ("10+5", 1500.0), (".5", 50.0),
        ("1.005", 100.0), ("1,234.56", 123_456.0), ("-12.34", -1234.0)
    ])
    func amountValue_readsTextLikeActual(text: String, minorUnits: Double) {
        #expect(RuleEditorDraftState.amountValue(fromText: text) == .number(minorUnits))
    }

    @Test func amountValue_readsTheBudgetsNumberFormat() {
        #expect(RuleEditorDraftState.amountValue(fromText: "1.234,56", currency: dotComma) == .number(123_456))
        #expect(RuleEditorDraftState.amountValue(fromText: "1,5", currency: dotComma) == .number(150))
    }

    @Test func amountValue_blankClearsAndJunkIsUnreadable() {
        #expect(RuleEditorDraftState.amountValue(fromText: "") == .null)
        #expect(RuleEditorDraftState.amountValue(fromText: "  ") == .null)
        #expect(RuleEditorDraftState.amountValue(fromText: "abc") == nil)
        #expect(RuleEditorDraftState.amountValue(fromText: "(1+") == .number(100)) // Actual: fromEdit("(1+") is 1
    }

    @Test func editableString_passesThroughString() {
        #expect(RuleEditorDraftState.editableString(.string("hello")) == "hello")
    }

    @Test func editableString_rendersNumberWithoutCurrencyConversion() {
        #expect(RuleEditorDraftState.editableString(.number(1250)) == "1250")
        #expect(RuleEditorDraftState.editableString(.number(12.5)) == "12.5")
    }

    @Test func editableString_rendersNullAndUnsupportedAsEmpty() {
        #expect(RuleEditorDraftState.editableString(.null) == "")
        #expect(RuleEditorDraftState.editableString(.bool(true)) == "")
        #expect(RuleEditorDraftState.editableString(.array([])) == "")
        #expect(RuleEditorDraftState.editableString(.object([:])) == "")
    }

    // MARK: - range (isbetween) get/set

    @Test func rangeEditText_readsBoundFromObject() {
        let range: RuleJSONValue = .object(["num1": .number(1250), "num2": .number(2500)])
        #expect(RuleEditorDraftState.rangeEditText(range, key: "num1") == "12.50")
        #expect(RuleEditorDraftState.rangeEditText(range, key: "num2") == "25.00")
    }

    @Test func rangeEditText_isEmptyForNonObjectOrMissingKey() {
        #expect(RuleEditorDraftState.rangeEditText(.null, key: "num1") == "")
        #expect(RuleEditorDraftState.rangeEditText(.object(["num2": .number(0)]), key: "num1") == "")
    }

    @Test func rangeValue_setsBoundOnExistingRange() {
        let current: RuleJSONValue = .object(["num1": .number(0), "num2": .number(0)])
        let result = RuleEditorDraftState.rangeValue(fromText: "10", current: current, key: "num1")
        #expect(result == .object(["num1": .number(1000), "num2": .number(0)]))
    }

    @Test func rangeValue_createsRangeWhenCurrentIsNotAnObject() {
        let result = RuleEditorDraftState.rangeValue(fromText: "25", current: .null, key: "num2")
        #expect(result == .object(["num2": .number(2500)]))
    }

    @Test func rangeValue_emptyInputStaysInvalidAndJunkIsUnreadable() {
        #expect(RuleEditorDraftState.rangeValue(fromText: "", current: .null, key: "num1") == .object(["num1": .null]))
        #expect(RuleEditorDraftState.rangeValue(fromText: "abc", current: .null, key: "num1") == nil)
    }

    @Test func amountField_routesPlainValueAndRangeBounds() {
        let range: RuleJSONValue = .object(["num1": .number(1250)])
        #expect(RuleEditorDraftState.amountFieldEditText(key: "value", value: .number(500)) == "5.00")
        #expect(RuleEditorDraftState.amountFieldEditText(key: "num1", value: range) == "12.50")
        #expect(RuleEditorDraftState.amountFieldValue(key: "value", text: "5", current: .null) == .number(500))
        #expect(RuleEditorDraftState.amountFieldValue(key: "num2", text: "7", current: range)
            == .object(["num1": .number(1250), "num2": .number(700)]))
    }

    @Test func rangeValue_emptyBoundDisablesRuleSave() {
        let condition = RuleCondition(
            field: "amount",
            operation: "isbetween",
            value: .object(["num1": .null, "num2": .number(2_500)]),
            type: "number"
        )
        #expect(!condition.canRoundTripAndEvaluate)
    }

    // MARK: - exact date selection

    @Test func dateSelection_roundTripsCalendarDaysWithoutUTCConversion() throws {
        for dayID in ["2026-03-08", "2026-11-01", "2028-02-29"] {
            let selection = try #require(RuleEditorDraftState.dateSelection(.string(dayID)))
            #expect(RuleEditorDraftState.dateValue(from: selection) == .string(dayID))
            #expect(RuleEditorDraftState.dayID(from: selection) == dayID)
        }
    }

    @Test func dateSelection_preservesPartialAndInvalidValuesForTextRepair() {
        #expect(RuleEditorDraftState.dateSelection(.string("2026")) == nil)
        #expect(RuleEditorDraftState.dateSelection(.string("2026-09")) == nil)
        #expect(RuleEditorDraftState.dateSelection(.string("2026-02-30")) == nil)
        #expect(RuleEditorDraftState.dateSelection(.null) == nil)
    }

    // MARK: - multi-value arrays

    @Test func selectedIDs_extractsStringIdentifiers() {
        #expect(RuleEditorDraftState.selectedIDs(.array([.string("a"), .string("b")])) == ["a", "b"])
    }

    @Test func selectedIDs_filtersNonStringsAndNonArrays() {
        #expect(RuleEditorDraftState.selectedIDs(.array([.string("a"), .number(5)])) == ["a"])
        #expect(RuleEditorDraftState.selectedIDs(.null) == [])
        #expect(RuleEditorDraftState.selectedIDs(.string("a")) == [])
    }

    @Test func stringValues_extractsStrings() {
        #expect(RuleEditorDraftState.stringValues(.array([.string("x"), .string("y")])) == ["x", "y"])
        #expect(RuleEditorDraftState.stringValues(.array([.string("x"), .bool(true)])) == ["x"])
        #expect(RuleEditorDraftState.stringValues(.null) == [])
    }

    @Test func appendID_addsNewIdentifier() {
        #expect(
            RuleEditorDraftState.appendID("b", to: .array([.string("a")]))
            == .array([.string("a"), .string("b")])
        )
    }

    @Test func appendID_isNoOpWhenAlreadyPresent() {
        #expect(
            RuleEditorDraftState.appendID("a", to: .array([.string("a")]))
            == .array([.string("a")])
        )
    }

    @Test func appendID_seedsArrayFromNonArrayValue() {
        #expect(RuleEditorDraftState.appendID("b", to: .null) == .array([.string("b")]))
    }

    @Test func removeID_removesMatchingIdentifier() {
        #expect(
            RuleEditorDraftState.removeID("a", from: .array([.string("a"), .string("b")]))
            == .array([.string("b")])
        )
    }

    @Test func removeID_isNoOpWhenAbsent() {
        #expect(
            RuleEditorDraftState.removeID("x", from: .array([.string("a")]))
            == .array([.string("a")])
        )
    }

    @Test func appendStringValue_addsEmptyEntry() {
        #expect(
            RuleEditorDraftState.appendStringValue(to: .array([.string("x")]))
            == .array([.string("x"), .string("")])
        )
    }

    @Test func removeStringValue_removesByIndex() {
        #expect(
            RuleEditorDraftState.removeStringValue(at: 0, from: .array([.string("x"), .string("y")]))
            == .array([.string("y")])
        )
    }

    @Test func removeStringValue_noOpForOutOfBoundsIndex() {
        #expect(
            RuleEditorDraftState.removeStringValue(at: 5, from: .array([.string("x")]))
            == .array([.string("x")])
        )
    }

    // MARK: - payee selection (single vs multi)

    @Test func payeeValue_singleValueReplacesValue() {
        #expect(
            RuleEditorDraftState.payeeValue(afterSelecting: "p1", current: .null, isMultiValue: false)
            == .string("p1")
        )
        #expect(
            RuleEditorDraftState.payeeValue(afterSelecting: "p1", current: .string("p0"), isMultiValue: false)
            == .string("p1")
        )
    }

    @Test func payeeValue_multiValueAddsWhenAbsent() {
        #expect(
            RuleEditorDraftState.payeeValue(afterSelecting: "b", current: .array([.string("a")]), isMultiValue: true)
            == .array([.string("a"), .string("b")])
        )
    }

    @Test func payeeValue_multiValueTogglesOffWhenPresent() {
        #expect(
            RuleEditorDraftState.payeeValue(afterSelecting: "a", current: .array([.string("a"), .string("b")]), isMultiValue: true)
            == .array([.string("b")])
        )
    }
}
