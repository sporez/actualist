import SwiftUI

/// Field and operation rows for a single rule condition. Renders layout only;
/// field-change and operation-change payload re-derivation is delegated to
/// ``RuleEditorDraftState`` so the view never normalizes payload values in a
/// binding setter.
struct RuleConditionEditor: View {
    @Binding var condition: RuleCondition
    let options: RuleEditorOptions?
    let focus: FocusState<RuleEditorFocus?>.Binding

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // A stored field or operator the picker does not offer shows as a blank selection.
            RuleMenuPickerRow("Field", selection: editorFieldBinding) {
                if condition.selectedFieldChoice == nil { Text("").tag("") }
                ForEach(RuleCondition.editableFields, id: \.value) { Text($0.name).tag($0.value) }
            }
            RuleMenuPickerRow("Comparison", selection: operationBinding) {
                if condition.selectedOperationChoice == nil { Text("").tag("") }
                ForEach(condition.offeredOperations, id: \.self) { Text(RulePresentation.operationName($0)).tag($0) }
            }
            if condition.operation != "onBudget" && condition.operation != "offBudget" {
                RuleValueEditor(
                    value: $condition.value,
                    field: condition.editorField,
                    operation: condition.operation,
                    options: options,
                    inputID: condition.id,
                    focus: focus
                )
            }
        }
        .onChange(of: condition.operation) {
            condition.value = RuleEditorDraftState.valueForChangedOperation(
                currentValue: condition.value,
                operation: condition.operation,
                field: condition.field
            )
        }
    }

    private var editorFieldBinding: Binding<String> {
        Binding(
            get: { condition.selectedFieldChoice ?? "" },
            set: { newField in
                guard !newField.isEmpty else { return }
                condition = RuleEditorDraftState.condition(afterFieldChange: newField, from: condition)
            }
        )
    }

    private var operationBinding: Binding<String> {
        Binding(
            get: { condition.selectedOperationChoice ?? "" },
            set: { newOperation in
                guard !newOperation.isEmpty else { return }
                condition.operation = newOperation
            }
        )
    }
}

/// Operation, field and value rows for a single rule action. Renders layout only;
/// payload changes are delegated to ``RuleEditorDraftState``. As in Actual, a
/// split allocation keeps its operation and a schedule link cannot be changed.
struct RuleActionEditor: View {
    @Binding var action: RuleAction
    let options: RuleEditorOptions?
    let focus: FocusState<RuleEditorFocus?>.Binding

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            switch action.operation {
            case "set-split-amount": allocationRows
            case "link-schedule": Text(RulePresentation.actionName(action.operation))
            default: operationRows
            }
        }
    }

    @ViewBuilder
    private var operationRows: some View {
        RuleMenuPickerRow("Action", selection: operationBinding) {
            Text("Set field").tag("set")
            Text("Prepend notes").tag("prepend-notes")
            Text("Append notes").tag("append-notes")
            // A single split cannot be deleted.
            if (action.splitIndex ?? 0) == 0 {
                Text("Delete transaction").tag("delete-transaction")
            }
        }
        if action.operation == "set" {
            RuleMenuPickerRow("Field", selection: actionFieldBinding) {
                if action.editorField == nil { Text("").tag("") }
                ForEach(RuleAction.setFields(splitIndex: action.splitIndex ?? 0), id: \.self) {
                    Text(RulePresentation.fieldName($0)).tag($0)
                }
            }
            if let field = action.editorField {
                valueEditor(field: field)
            }
        } else if action.operation != "delete-transaction" {
            valueEditor(field: "notes")
        }
    }

    @ViewBuilder
    private var allocationRows: some View {
        RuleMenuPickerRow("Allocate", selection: methodBinding) {
            ForEach(RuleEditorDraftState.allocationMethods(for: action), id: \.self) {
                Text(Self.methodName($0)).tag($0)
            }
        }
        switch action.splitMethod {
        case "fixed-amount": valueEditor(field: "amount")
        case "fixed-percent": valueEditor(field: "percent")
        case "formula":
            Text(RulePresentation.formulaText(action) ?? "")
        default: EmptyView()
        }
    }

    private func valueEditor(field: String) -> some View {
        RuleValueEditor(
            value: valueBinding,
            field: field,
            operation: action.operation,
            options: options,
            inputID: action.id,
            focus: focus
        )
    }

    private static func methodName(_ method: String) -> String {
        switch method {
        case "fixed-amount": "Fixed amount"
        case "fixed-percent": "Percent of remainder"
        case "remainder": "Equal share of remainder"
        default: "Formula"
        }
    }

    private var operationBinding: Binding<String> {
        Binding(
            get: { action.operation },
            set: { action = RuleEditorDraftState.action(afterOperationChange: $0, from: action) }
        )
    }

    private var actionFieldBinding: Binding<String> {
        Binding(
            get: { action.editorField ?? "" },
            set: { newField in
                guard !newField.isEmpty else { return }
                action = RuleEditorDraftState.action(afterFieldChange: newField, from: action)
            }
        )
    }

    private var methodBinding: Binding<String> {
        Binding(
            get: { action.splitMethod ?? "" },
            set: { action = RuleEditorDraftState.action(afterMethodChange: $0, from: action) }
        )
    }

    private var valueBinding: Binding<RuleJSONValue> {
        Binding(
            get: { action.value },
            set: { action.value = RuleEditorDraftState.actionValue($0, for: action) }
        )
    }
}
