import SwiftUI

struct TransactionCSVSettingsView: View {
    @Bindable var editor: TransactionCSVSettingsEditor
    let isPrivacyModeEnabled: Bool
    let onCancel: () -> Void
    let onReview: () -> Void
    let onFileChange: @MainActor () async -> Void

    private enum Input { case multiplier, outValue }
    @FocusState private var focus: Input?

    var body: some View {
        Form {
            ReviewSheetListHeader(title: "Import Settings")
            if let message = editor.message(isPrivacyModeEnabled: isPrivacyModeEnabled) {
                Label(message, systemImage: "exclamationmark.triangle")
                    .font(.subheadline)
                    .foregroundStyle(ActualistTheme.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .settingsRowChrome()
                    .accessibilityIdentifier("csv-settings-problem")
            }
            if editor.format.hasStatementDates {
                Section(editor.format.title) {
                    if editor.format.isOFX {
                        ReviewFormToggleRow(title: "Use Memo for Missing Payees", isOn: $editor.fallbackMissingPayeeToMemo)
                            .accessibilityIdentifier("ofx-settings-fallback")
                    }
                    swapPayeeAndMemo
                        .accessibilityIdentifier(editor.format.isOFX ? "ofx-settings-swap" : "camt-settings-swap")
                }
                .settingsSectionChrome()
            } else {
                if editor.hasSample {
                    dateSection
                    amountsSection
                    if editor.format == .csv {
                        Section("Details") {
                            columnPicker("Payee", field: .payee)
                            columnPicker("Notes", field: .notes)
                            columnPicker("Category", field: .category)
                        }
                        .disabled(editor.isUpdatingSample)
                        .settingsSectionChrome()
                    }
                }
                if editor.format == .csv { fileSection }
            }
            Section("Import Options") {
                if editor.format == .qif {
                    swapPayeeAndMemo
                        .accessibilityIdentifier("qif-settings-swap")
                } else {
                    ReviewFormToggleRow(title: "Merge with Existing Transactions", isOn: $editor.mergeExisting)
                        .accessibilityIdentifier("csv-settings-merge")
                    if editor.mergeExisting {
                        ReviewFormToggleRow(title: "Reimport Deleted Transactions", isOn: $editor.reimportDeleted)
                            .accessibilityIdentifier("csv-settings-reimport")
                    }
                }
                ReviewFormToggleRow(title: "Only Import Since", isOn: $editor.startDateEnabled)
                    .accessibilityIdentifier("csv-settings-since")
                if editor.startDateEnabled {
                    DatePicker("Start Date", selection: $editor.startDate, displayedComponents: .date)
                        .font(.subheadline)
                        .foregroundStyle(ActualistTheme.primaryText)
                        .accessibilityIdentifier("csv-settings-start-date")
                }
                ReviewFormToggleRow(title: "Import Notes", isOn: $editor.importNotes)
                    .accessibilityIdentifier("csv-settings-notes")
                if editor.format == .csv {
                    ReviewFormToggleRow(title: "Clear Transactions on Import", isOn: $editor.clearTransactions)
                        .accessibilityIdentifier("csv-settings-clear")
                }
            }
            .settingsSectionChrome()
        }
        .scrollDismissesKeyboard(.interactively)
        .onTapGesture { focus = nil }
        .themedList()
        .reviewSheetBottomBar {
            ReviewSheetSecondaryButton(action: onCancel)
                .accessibilityIdentifier("csv-settings-cancel")
            ReviewSheetPrimaryButton(action: onReview) {
                if editor.isUpdatingSample {
                    ProgressView("Reading File")
                } else {
                    Text("Review")
                }
            }
            .disabled(!editor.canReview)
            .accessibilityIdentifier("csv-settings-review")
        }
        .reviewSheetDetents([.large])
        .appSwitcherPrivacyAwareDragIndicator()
        .presentationBackground(ActualistTheme.background)
        .task(id: editor.fileOptions) {
            if editor.isUpdatingSample { await onFileChange() }
        }
    }

    private var swapPayeeAndMemo: some View {
        ReviewFormToggleRow(title: "Swap Payee and Memo", isOn: $editor.swapPayeeAndMemo)
    }

    private var dateSection: some View {
        Section {
            if editor.format == .csv { columnPicker("Date", field: .date) }
            Picker("Date Format", selection: Binding(get: { editor.dateFormat }, set: editor.setDateFormat)) {
                ForEach(ImportDateFormat.allCases, id: \.self) { format in
                    Text(format.label).tag(format)
                }
            }
            .pickerStyle(.menu)
            .accessibilityIdentifier("csv-settings-date-format")
        } footer: {
            Text(editor.datePreview(isPrivacyModeEnabled: isPrivacyModeEnabled))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("csv-settings-date-preview")
        }
        .disabled(editor.isUpdatingSample)
        .settingsSectionChrome()
    }

    private var amountsSection: some View {
        Section("Amounts") {
            if editor.format == .csv { amountColumns }
            ReviewFormToggleRow(
                title: "Flip Amounts",
                isOn: Binding(get: { editor.settings.flipAmount }, set: editor.setFlipAmount)
            )
            .accessibilityIdentifier("csv-settings-flip")
            ReviewFormToggleRow(
                title: "Multiply Amounts",
                isOn: Binding(get: { editor.multiplierEnabled }, set: editor.setMultiplierEnabled)
            )
            .accessibilityIdentifier("csv-settings-multiply")
            if editor.multiplierEnabled {
                LabeledContent("Multiplier") {
                    TextField("1", text: Binding(get: { editor.settings.multiplier }, set: editor.setMultiplier))
                        .keyboardType(.decimalPad)
                        .monospacedDigit()
                        .multilineTextAlignment(.trailing)
                        .focused($focus, equals: .multiplier)
                        .accessibilityLabel("Multiplier")
                        .accessibilityIdentifier("csv-settings-multiplier")
                }
            }
        }
        .disabled(editor.isUpdatingSample)
        .settingsSectionChrome()
    }

    @ViewBuilder
    private var amountColumns: some View {
        Picker("Layout", selection: Binding(get: { editor.amountMode }, set: editor.setAmountMode)) {
            ForEach(TransactionCSVSettingsEditor.AmountMode.allCases, id: \.self) { mode in
                Text(mode.rawValue).tag(mode)
            }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("csv-settings-amount-mode")
        if editor.amountMode == .split {
            columnPicker("Outflow", field: .outflow)
            columnPicker("Inflow", field: .inflow)
            if editor.needsSplitColumn {
                Text("Choose an outflow or inflow column.")
                    .font(.footnote)
                    .foregroundStyle(ActualistTheme.warning)
            }
        } else {
            columnPicker("Amount", field: .amount)
            if editor.amountMode == .inOut {
                columnPicker("In/Out", field: .inOut)
                ReviewFormFieldRow(title: "Outflow Value") {
                    if isPrivacyModeEnabled {
                        Text("Hidden in Sample Values")
                    } else {
                        TextField("For example, DEBIT", text: $editor.outValue)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                            .focused($focus, equals: .outValue)
                            .accessibilityLabel("Outflow Value")
                            .accessibilityIdentifier("csv-settings-out-value")
                    }
                }
            }
        }
    }

    private func columnPicker(_ title: String, field: ImportField) -> some View {
        let labels = editor.columnLabels(isPrivacyModeEnabled: isPrivacyModeEnabled)
        return Picker(title, selection: Binding(
            get: { editor.selectedColumn(for: field) },
            set: { editor.selectColumn($0, for: field) }
        )) {
            Text("Choose Column").tag(nil as Int?)
            ForEach(labels.indices, id: \.self) { index in
                Text(labels[index]).tag(Optional(index))
            }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("csv-settings-field-\(field.rawValue)")
    }

    private var fileSection: some View {
        Section("File Format") {
            ReviewFormToggleRow(
                title: "File Has a Header Row",
                isOn: Binding(get: { editor.settings.hasHeaderRow }, set: editor.setHeaderRow)
            )
            .accessibilityIdentifier("csv-settings-header")
            filePicker("Delimiter", selection: $editor.delimiter, choices: [
                (",", "Comma"), (";", "Semicolon"), ("|", "Pipe"), ("\t", "Tab"), ("~", "Tilde"),
            ])
            .accessibilityIdentifier("csv-settings-delimiter")
            filePicker("Encoding", selection: $editor.encoding, choices: [
                ("auto", "Automatic"), ("utf-8", "UTF-8"), ("utf-16le", "UTF-16 LE"), ("utf-16be", "UTF-16 BE"),
                ("windows-1252", "Windows-1252"), ("windows-1250", "Windows-1250"), ("iso-8859-2", "ISO-8859-2"),
            ])
            .accessibilityIdentifier("csv-settings-encoding")
            skipLines("Skip First Lines", value: $editor.skipStartLines)
                .accessibilityIdentifier("csv-settings-skip-start")
            skipLines("Skip Last Lines", value: $editor.skipEndLines)
                .accessibilityIdentifier("csv-settings-skip-end")
        }
        .settingsSectionChrome()
    }

    private func filePicker(
        _ title: String,
        selection: Binding<String>,
        choices: [(value: String, label: String)]
    ) -> some View {
        Picker(title, selection: selection) {
            if !choices.contains(where: { $0.value == selection.wrappedValue }) {
                Text("Saved Value").tag(selection.wrappedValue)
            }
            ForEach(choices, id: \.value) { choice in
                Text(choice.label).tag(choice.value)
            }
        }
        .pickerStyle(.menu)
    }

    private func skipLines(_ title: String, value: Binding<Int>) -> some View {
        Stepper(value: value, in: 0...Int.max) {
            LabeledContent(title) {
                Text(value.wrappedValue, format: .number).monospacedDigit()
            }
        }
    }
}
