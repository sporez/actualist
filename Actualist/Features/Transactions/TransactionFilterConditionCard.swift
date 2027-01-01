import SwiftUI

enum TransactionFilterFocus: Hashable {
    case name
    case amount(TransactionFilterConditionDraft.ID)
    case endAmount(TransactionFilterConditionDraft.ID)
    case text(TransactionFilterConditionDraft.ID)
}

/// One condition of the filter editor. Date and amount have a switch; an
/// account, payee, category, group or notes condition is off while nothing is chosen, and
/// cleared, reconciled and transfer are off at Any.
struct TransactionFilterConditionCard: View {
    @Environment(\.locale) private var locale
    @Bindable var workflow: TransactionFilterWorkflow
    @Binding var draft: TransactionFilterConditionDraft
    let focus: FocusState<TransactionFilterFocus?>.Binding

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch draft.field {
            case .date: dateContent
            case .amount: amountContent
            case .account, .payee, .category, .categoryGroup: identifierContent
            case .notes: notesContent
            case .cleared, .reconciled, .transfer: flagContent
            }
            if workflow.canRemove(draft) {
                Button("Remove Condition", systemImage: "minus.circle", role: .destructive) {
                    focus.wrappedValue = nil
                    workflow.removeCondition(draft.id)
                }
                .font(.footnote)
                .buttonStyle(.plain)
                .foregroundStyle(ActualistTheme.danger)
                .padding(.top, 4)
                .accessibilityIdentifier("transaction-filter-remove-\(draft.field.rawValue)")
            }
        }
        .actualistReviewCard()
    }

    private var heading: some View {
        TransactionFilterCardHeading(title: draft.field.title, symbol: draft.field.symbol)
    }

    // MARK: - Date

    @ViewBuilder
    private var dateContent: some View {
        Toggle(isOn: $draft.date.isIncluded) { heading }
            .accessibilityIdentifier("transaction-filter-date-enabled")
        if draft.date.isIncluded {
            Picker("Date condition", selection: $draft.date.operation) {
                ForEach(TransactionFilterDateDraft.Operation.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .accessibilityIdentifier("transaction-filter-operation-date")
            switch draft.date.operation {
            case .isInMonth:
                HStack {
                    monthPicker
                    yearPicker
                }
            case .isInYear:
                yearPicker
            case .isBetween:
                datePicker("From", selection: $draft.date.date)
                    .accessibilityIdentifier("transaction-filter-date-value")
                datePicker("To", selection: $draft.date.endDate)
                    .accessibilityIdentifier("transaction-filter-date-end-value")
            default:
                datePicker("Date", selection: $draft.date.date)
                    .accessibilityIdentifier("transaction-filter-date-value")
            }
        }
    }

    private func datePicker(_ title: String, selection: Binding<Date>) -> some View {
        DatePicker(title, selection: selection, displayedComponents: .date)
            .datePickerStyle(.compact)
    }

    private var monthPicker: some View {
        Picker("Month", selection: $draft.date.month) {
            ForEach(Array(BudgetTemplateEditorMonth.monthNames(locale: locale).enumerated()), id: \.offset) { index, name in
                Text(name).tag(index + 1)
            }
        }
        .accessibilityIdentifier("transaction-filter-date-month")
    }

    private var yearPicker: some View {
        Picker("Year", selection: $draft.date.year) {
            ForEach(draft.date.years(), id: \.self) { year in
                Text(year, format: .number.grouping(.never)).tag(year)
            }
        }
        .accessibilityIdentifier("transaction-filter-date-year")
    }

    // MARK: - Amount

    @ViewBuilder
    private var amountContent: some View {
        Toggle(isOn: $draft.amount.isIncluded) { heading }
            .accessibilityIdentifier("transaction-filter-amount-enabled")
        if draft.amount.isIncluded {
            Picker("Amount type", selection: Binding(
                get: { draft.amount.direction },
                set: { draft.amount.choose($0) }
            )) {
                Text("Any").tag(RuleConditionRange.AmountDirection.signed)
                Text("Inflow").tag(RuleConditionRange.AmountDirection.inflow)
                Text("Outflow").tag(RuleConditionRange.AmountDirection.outflow)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("transaction-filter-amount-direction")
            Picker("Amount condition", selection: $draft.amount.operation) {
                ForEach(draft.amount.offeredOperations, id: \.self) { Text($0.title).tag($0) }
            }
            .accessibilityIdentifier("transaction-filter-operation-amount")
            if draft.amount.operation == .isBetween {
                amountField("From", text: $draft.amount.text, focusValue: .amount(draft.id))
                    .accessibilityIdentifier("transaction-filter-amount-value")
                amountField("To", text: $draft.amount.endText, focusValue: .endAmount(draft.id))
                    .accessibilityIdentifier("transaction-filter-amount-end-value")
            } else {
                amountField("Amount", text: $draft.amount.text, focusValue: .amount(draft.id))
                    .accessibilityIdentifier("transaction-filter-amount-value")
            }
            if draft.amount.direction == .signed {
                ReviewSheetFootnote("Money out is negative, such as -50.")
            }
        }
    }

    private func amountField(_ title: String, text: Binding<String>, focusValue: TransactionFilterFocus) -> some View {
        TextField(title, text: text)
            // The decimal pad has no minus sign, which only a plain amount needs.
            .keyboardType(draft.amount.direction == .signed ? .numbersAndPunctuation : .decimalPad)
            .autocorrectionDisabled()
            .submitLabel(.done)
            .onSubmit { focus.wrappedValue = nil }
            .focused(focus, equals: focusValue)
            .reviewSheetFieldStyle()
    }

    // MARK: - Notes

    @ViewBuilder
    private var notesContent: some View {
        heading
        Picker("Notes condition", selection: $draft.notes.operation) {
            ForEach(TransactionQueryNotesOperation.allCases, id: \.self) {
                Text(RulePresentation.operationName($0.rawValue)).tag($0)
            }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("transaction-filter-operation-notes")
        TextField("Notes", text: $draft.notes.text)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .submitLabel(.done)
            .onSubmit { focus.wrappedValue = nil }
            .focused(focus, equals: .text(draft.id))
            .reviewSheetFieldStyle()
            .accessibilityIdentifier("transaction-filter-text-notes")
        if let explanation = draft.notes.explanation {
            ReviewSheetFootnote(explanation)
        }
    }

    // MARK: - Cleared, reconciled and transfer

    /// A further condition on the same field is removed rather than set to any.
    @ViewBuilder
    private var flagContent: some View {
        heading
        Picker("\(draft.field.title) condition", selection: $draft.flag) {
            if draft.flag == nil || !workflow.canRemove(draft) {
                Text("Any").tag(Bool?.none)
            }
            Text("Yes").tag(Bool?.some(true))
            Text("No").tag(Bool?.some(false))
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("transaction-filter-flag-\(draft.field.rawValue)")
    }

    // MARK: - Account, payee, category and group

    @ViewBuilder
    private var identifierContent: some View {
        if draft.identifier.operation.isAccountBudget {
            heading
            identifierOperationPicker
        } else if draft.identifier.operation.nameOperation != nil {
            heading
            identifierOperationPicker
            TextField("\(draft.field.title) name", text: $draft.identifier.text)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.done)
                .onSubmit { focus.wrappedValue = nil }
                .focused(focus, equals: .text(draft.id))
                .reviewSheetFieldStyle()
                .accessibilityIdentifier("transaction-filter-text-\(draft.field.rawValue)")
            if let explanation = draft.identifier.explanation {
                ReviewSheetFootnote(explanation)
            }
        } else {
            selectionLink
            identifierOperationPicker
        }
    }

    private var identifierOperationPicker: some View {
        Picker("\(draft.field.title) condition", selection: $draft.identifier.operation) {
            ForEach(TransactionFilterIdentifierDraft.Operation.offered(for: draft.field), id: \.self) {
                Text($0.title).tag($0)
            }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("transaction-filter-operation-\(draft.field.rawValue)")
    }

    private var selectionLink: some View {
        let summary = workflow.selectionSummary(for: draft)
        return NavigationLink {
            TransactionFilterOptionsView(workflow: workflow, draftID: draft.id)
        } label: {
            HStack(spacing: 8) {
                ReviewSummaryRow(title: draft.field.title, value: summary, symbol: draft.field.symbol)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ActualistTheme.secondaryText)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("transaction-filter-select-\(draft.field.rawValue)")
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(draft.field.title), \(summary)")
    }
}

struct TransactionFilterCardHeading: View {
    let title: String
    let symbol: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                // Fixed: the glyph sits in a fixed 24 pt tile.
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ActualistTheme.secondaryText)
                .frame(width: 24, height: 24)
                .background(ActualistTheme.control, in: RoundedRectangle(cornerRadius: 8))
                .accessibilityHidden(true)
            Text(title)
                .font(.headline.weight(.semibold))
                .foregroundStyle(ActualistTheme.primaryText)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 2)
        }
        .accessibilityElement(children: .combine)
    }
}
