import SwiftUI

enum TransactionEditorField: Hashable {
    case amount
    case notes
    case splitAmount(String)
    case splitNotes(String)
}

struct TransactionEditorView: View {
    @Environment(AppState.self) private var appState
    @Environment(ReviewPromptCoordinator.self) private var reviewPrompt: ReviewPromptCoordinator?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.actualistDensity) private var density
    @Bindable private var viewModel: TransactionEditorViewModel
    @State private var isPayeePickerPresented = false
    @State private var isCategoryPickerPresented = false
    @State private var isDatePickerPresented = false
    @State private var childPayeePickerRowID: String?
    @State private var childCategoryPickerRowID: String?
    @State private var isDiscardConfirmationPresented = false
    @State private var sharing: TransactionShareContent?
    @FocusState private var focusedField: TransactionEditorField?

    let session: TransactionEditorSession

    init(session: TransactionEditorSession) {
        self.session = session
        self.viewModel = session.model
    }

    var body: some View {
        NavigationStack {
            ZStack {
                ActualistTheme.background.ignoresSafeArea()

                ScrollView {
                    VStack(spacing: 20) {
                        amountHeader
                        if let notice = viewModel.skippedRuleNotice {
                            ReviewSheetNotice(message: notice, symbol: "exclamationmark.triangle", tone: .warning)
                        }
                        transactionDetails
                        splitDetails
                        metadataDetails
                        submissionError
                        saveButton
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 18)
                    .padding(.bottom, 32)
                }
                .scrollDismissesKeyboard(.immediately)
                .onScrollPhaseChange { _, phase in
                    if phase == .interacting { focusedField = nil }
                }
                .accessibilityIdentifier("transaction-editor-scroll")
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        focusedField = nil
                        if viewModel.hasUnsavedChanges {
                            isDiscardConfirmationPresented = true
                        } else {
                            dismiss()
                        }
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .actualistToolbarGlassButton()
                    .disabled(!viewModel.isDismissible)
                    .accessibilityIdentifier("transaction-editor-close")
                }
                if viewModel.isEditing {
                    ToolbarItem(placement: .topBarTrailing) {
                        if let content = TransactionShareContent(editor: viewModel) {
                            Button {
                                sharing = content
                            } label: {
                                Label("Share", systemImage: "square.and.arrow.up")
                            }
                            .labelStyle(.iconOnly)
                            .accessibilityIdentifier("transaction-editor-share")
                            .transactionShareSheet($sharing)
                        } else {
                            Label("Share", systemImage: "square.and.arrow.up")
                                .labelStyle(.iconOnly)
                                .foregroundStyle(.secondary)
                                .accessibilityHint("Save your changes to share this transaction.")
                                .accessibilityIdentifier("transaction-editor-share")
                        }
                    }
                }
            }
            .navigationTitle(viewModel.title)
            .navigationBarTitleDisplayMode(.inline)
        }
        // With unsaved input a swipe-down bounces back; the close button asks
        // before discarding, as in Apple's editors.
        .interactiveDismissDisabled(viewModel.hasUnsavedChanges || !viewModel.isDismissible)
        .alert("Discard Changes?", isPresented: $isDiscardConfirmationPresented) {
            Button("Keep Editing", role: .cancel) {}
            Button("Discard Changes", role: .destructive) { dismiss() }
        }
        .onAppear {
            if session.consumePresentationFeedback() {
                ActualistHaptics.editorOpened()
            }
        }
        .frame(idealWidth: 620)
        .presentationSizing(.page.fitted(horizontal: true, vertical: false))
        .reviewSheetDetents([.large])
        .presentationDragIndicator(.hidden)
        .task {
            guard !Task.isCancelled,
                  session.isCurrent(TransactionEditorSession.Context(appState: appState)) else { return }
            if session.consumeInitialAmountAutofocus() { focusedField = .amount }
            await session.prepare(using: appState)
        }
        .sheet(isPresented: $isPayeePickerPresented) {
            PayeeSelectionView(viewModel: viewModel)
                .appSwitcherPrivacyProtected(using: appState)
        }
        .sheet(isPresented: $isCategoryPickerPresented) {
            TransactionCategorySelectionView(viewModel: viewModel)
                .appSwitcherPrivacyProtected(using: appState)
                .task { await viewModel.refreshCategoryBalancesIfNeeded(using: appState) }
        }
        .sheet(item: childPayeePickerItem) { row in
            childPayeePicker(for: row)
                .appSwitcherPrivacyProtected(using: appState)
        }
        .sheet(item: childCategoryPickerItem) { row in
            childCategoryPicker(for: row)
                .appSwitcherPrivacyProtected(using: appState)
                .task { await viewModel.refreshCategoryBalancesIfNeeded(using: appState) }
        }
        .confirmationDialog(
            reconciledMutationPresentation?.title ?? "Reconciled Transaction",
            isPresented: reconciledMutationReviewBinding,
            titleVisibility: .visible
        ) {
            if let presentation = reconciledMutationPresentation {
                if presentation.intent == .ruleDelete {
                    Button(presentation.confirmationTitle, role: .destructive) {
                        confirmReconciledMutation()
                    }
                } else {
                    Button(presentation.confirmationTitle) {
                        confirmReconciledMutation()
                    }
                }
            }
            Button("Cancel", role: .cancel) {
                viewModel.mutationCoordinator.dismissReview()
            }
        } message: {
            if let presentation = reconciledMutationPresentation {
                Text(presentation.message)
            }
        }
        .alert(
            "Transaction Saved",
            isPresented: .presented(when: { session.savedRuleNotice != nil }, onDismiss: { dismiss() })
        ) {
            Button("Close", role: .cancel) { dismiss() }
        } message: {
            if let notice = session.savedRuleNotice { Text(notice) }
        }
    }

    private var amountHeader: some View {
        VStack(spacing: 18) {
            ZStack {
                Text(viewModel.formattedAmount)
                    .font(ActualistTypography.editorAmount(for: density))
                    .foregroundStyle(viewModel.amountColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.55)

                TextField("", text: amountDigitsBinding)
                    .focused($focusedField, equals: .amount)
                    .keyboardType(.numberPad)
                    .textInputAutocapitalization(.never)
                    .frame(width: 1, height: 1)
                    .opacity(0.01)
                    .accessibilityLabel("Transaction Amount")
                    .accessibilityValue(viewModel.formattedAmount)
                    .accessibilityIdentifier("transaction-amount-field")
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .onTapGesture {
                focusedField = .amount
            }
            .padding(.top, 18)

            Picker("Transaction Type", selection: $viewModel.kind) {
                ForEach(TransactionFlowKind.allCases) { kind in
                    Text(kind.rawValue).tag(kind)
                }
            }
            .pickerStyle(.segmented)
            .onChange(of: viewModel.kind) { focusedField = nil }
            .tint(viewModel.kind == .spend ? ActualistTheme.danger : ActualistTheme.positive)
            .frame(maxWidth: 260)
        }
        .padding(.vertical, 22)
        .padding(.horizontal, 20)
        .background(ActualistTheme.elevatedSurface, in: RoundedRectangle(cornerRadius: 32, style: .continuous))
    }

    private var transactionDetails: some View {
        VStack(spacing: 0) {
            editorButtonRow(
                title: "Payee",
                systemImage: "arrow.left.arrow.right.circle.fill",
                value: viewModel.selectedPayeeName
            ) {
                isPayeePickerPresented = true
            }

            if let importedPayee = viewModel.importedPayeeText {
                importedPayeeRow(importedPayee)
            }

            Divider().overlay(ActualistTheme.separator).padding(.leading, density.iconSize + density.rowHorizontalPadding)

            if viewModel.isSplit {
                editorButtonRow(
                    title: "Category",
                    systemImage: "tray.full.fill",
                    value: "Split",
                    isEnabled: false
                ) {}
            } else {
                editorButtonRow(
                    title: "Category",
                    systemImage: "tray.full.fill",
                    value: viewModel.selectedCategoryName,
                    isEnabled: !viewModel.isCategoryReadOnly
                ) {
                    isCategoryPickerPresented = true
                }
            }

            Divider().overlay(ActualistTheme.separator).padding(.leading, density.iconSize + density.rowHorizontalPadding)

            editorPickerRow(
                title: "Account",
                systemImage: "building.columns.fill",
                value: viewModel.selectedAccountName
            ) {
                ForEach(viewModel.openAccounts) { account in
                    Button(account.name) {
                        focusedField = nil
                        viewModel.selectAccount(account)
                    }
                }
            }

            Divider().overlay(ActualistTheme.separator).padding(.leading, density.iconSize + density.rowHorizontalPadding)

            HStack(spacing: 16) {
                Image(systemName: "calendar")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(ActualistTheme.secondaryText)
                    .frame(width: density.iconSize)

                Text("Date")
                    .font(ActualistTypography.rowTitle(for: density))
                    .foregroundStyle(ActualistTheme.primaryText)
                Spacer()
                Button {
                    focusedField = nil
                    isDatePickerPresented = true
                } label: {
                    Text(viewModel.date, format: .dateTime.month(.abbreviated).day().year())
                }
                .buttonStyle(.glass)
                .accessibilityLabel("Date")
                .accessibilityValue(viewModel.date.formatted(date: .abbreviated, time: .omitted))
                .accessibilityIdentifier("transaction-date-picker")
                .popover(isPresented: $isDatePickerPresented, arrowEdge: .bottom) {
                    DatePicker("Date", selection: $viewModel.date, displayedComponents: .date)
                        .datePickerStyle(.graphical)
                        .labelsHidden()
                        .tint(ActualistTheme.accent)
                        .frame(width: 320)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding()
                        .presentationCompactAdaptation(.popover)
                        .onChange(of: viewModel.date) { isDatePickerPresented = false }
                }
            }
            .padding(.horizontal, density.rowHorizontalPadding)
            .padding(.vertical, density.editorRowVerticalPadding)
        }
        .transactionEditorPanel()
    }

    /// Under the payee it belongs to, without a divider, and never a control.
    private func importedPayeeRow(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Imported Payee")
                .foregroundStyle(ActualistTheme.secondaryText)
            Text(text)
                .foregroundStyle(ActualistTheme.primaryText)
                .textSelection(.enabled)
        }
        .font(.footnote)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.leading, density.iconSize + 16)
        .padding(.horizontal, density.rowHorizontalPadding)
        .padding(.bottom, density.editorRowVerticalPadding)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("transaction-imported-payee")
    }

    private var metadataDetails: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 16) {
                Image(systemName: "note.text")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(ActualistTheme.secondaryText)
                    .frame(width: density.iconSize)

                VStack(alignment: .leading, spacing: 8) {
                    Text("Notes")
                        .font(ActualistTypography.body(for: density))
                        .foregroundStyle(ActualistTheme.secondaryText)

                    TextField("Optional", text: $viewModel.notes, axis: .vertical)
                        .focused($focusedField, equals: .notes)
                        .lineLimit(2...4)
                        .font(ActualistTypography.rowTitle(for: density))
                        .foregroundStyle(ActualistTheme.primaryText)
                        .accessibilityIdentifier("transaction-notes-field")
                }
            }
            .padding(.horizontal, density.rowHorizontalPadding)
            .padding(.vertical, density.editorRowVerticalPadding)

            Divider().overlay(ActualistTheme.separator).padding(.leading, density.iconSize + density.rowHorizontalPadding)

            Toggle(isOn: clearedBinding) {
                HStack(spacing: 16) {
                    Image(systemName: "c.circle")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(ActualistTheme.secondaryText)
                        .frame(width: density.iconSize)

                    Text("Cleared")
                        .font(ActualistTypography.rowTitle(for: density))
                        .foregroundStyle(ActualistTheme.primaryText)
                }
            }
            .tint(ActualistTheme.positive)
            .disabled(viewModel.mutationCoordinator.isBusy)
            .padding(.horizontal, density.rowHorizontalPadding)
            .padding(.vertical, density.editorRowVerticalPadding)
        }
        .transactionEditorPanel()
    }

    @ViewBuilder
    private var splitDetails: some View {
        if viewModel.isSplit {
            TransactionSplitEditorView(
                viewModel: viewModel,
                focusedField: $focusedField,
                onPickPayee: {
                    focusedField = nil
                    childPayeePickerRowID = $0
                },
                onPickCategory: { rowID in
                    focusedField = nil
                    childCategoryPickerRowID = rowID
                }
            )
        } else if viewModel.offersSplit {
            Button {
                focusedField = nil
                viewModel.beginSplit()
            } label: {
                Label("Split", systemImage: "square.split.1x2.fill")
                    .font(ActualistTypography.control(for: density))
                    .foregroundStyle(ActualistTheme.accent)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.plain)
            .background(ActualistTheme.control, in: Capsule())
        }
    }

    private var saveButton: some View {
        Button {
            focusedField = nil
            Task { await submitAndDismissIfSaved() }
        } label: {
            Label(viewModel.saveButtonTitle, systemImage: viewModel.isSubmitting ? "arrow.triangle.2.circlepath" : "checkmark.circle.fill")
                .font(ActualistTypography.control(for: density))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
        }
        .buttonStyle(.glassProminent)
        .tint(ActualistTheme.accent)
        .disabled(!viewModel.canSave)
        .neutralPresentationTint {
            $0.confirmationDialog(
                "A Rule Deletes This Transaction",
                isPresented: deleteReviewBinding,
                titleVisibility: .visible
            ) {
                if viewModel.isEditing {
                    Button("Delete Transaction", role: .destructive) {
                        Task {
                            if await session.confirmRuleDelete(using: appState) {
                                dismiss()
                            }
                        }
                    }
                }
                Button("Keep Editing", role: .cancel) {
                    viewModel.deleteReview.dismissReview()
                }
            } message: {
                Text(
                    viewModel.isEditing
                        ? "One of your rules deletes transactions like this. You can delete it now or keep the original."
                        : "One of your rules deletes transactions like this, so it will not be saved."
                )
            }
        }
        .padding(.top, 4)
        .accessibilityIdentifier("transaction-save-button")
    }

    private func submitAndDismissIfSaved() async {
        if await session.submit(using: appState) {
            ActualistHaptics.success()
            reviewPrompt?.recordSuccessfulAction()
            if session.savedRuleNotice == nil { dismiss() }
        }
    }

    @ViewBuilder
    private var submissionError: some View {
        if let errorMessage = viewModel.errorMessage {
            Text(errorMessage)
                .font(ActualistTypography.rowTitle(for: density))
                .foregroundStyle(ActualistTheme.danger)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(ActualistTheme.elevatedSurface, in: RoundedRectangle(cornerRadius: ActualistTheme.Radius.panel, style: .continuous))
        }
    }

    private var amountDigitsBinding: Binding<String> {
        Binding {
            viewModel.amountFieldDigits
        } set: { newValue in
            viewModel.setAmountInput(newValue)
        }
    }

    private var clearedBinding: Binding<Bool> {
        Binding(
            get: { viewModel.isCleared },
            set: { value in
                focusedField = nil
                Task { await viewModel.requestClearedChange(value, using: appState) }
            }
        )
    }

    private var reconciledMutationPresentation: ReconciledTransactionMutationPresentation? {
        viewModel.mutationCoordinator.presentation
    }

    private var reconciledMutationReviewBinding: Binding<Bool> {
        .presented(
            when: { reconciledMutationPresentation != nil },
            onDismiss: { viewModel.mutationCoordinator.dismissReview() }
        )
    }

    private func confirmReconciledMutation() {
        guard viewModel.mutationCoordinator.beginConfirmation() else { return }
        Task {
            if await session.confirmReconciledMutation(using: appState) == .saved {
                if session.savedRuleNotice == nil { dismiss() }
            }
        }
    }

    private var deleteReviewBinding: Binding<Bool> {
        .presented(
            when: { viewModel.deleteReview.isReviewPresented },
            onDismiss: { viewModel.deleteReview.dismissReview() }
        )
    }

    private var childPayeePickerItem: Binding<TransactionSplitEditorRow?> {
        Binding(
            get: { viewModel.splitRows.first { $0.id == childPayeePickerRowID } },
            set: { childPayeePickerRowID = $0?.id }
        )
    }

    private var childCategoryPickerItem: Binding<TransactionSplitEditorRow?> {
        Binding(
            get: { viewModel.splitRows.first { $0.id == childCategoryPickerRowID } },
            set: { childCategoryPickerRowID = $0?.id }
        )
    }

    private func childPayeePicker(for row: TransactionSplitEditorRow) -> some View {
        PayeePickerView(
            title: "Payee",
            items: viewModel.payeePickerItems,
            selectedIDs: Set(row.payeeID.map { [$0] } ?? []),
            allowsMultipleSelection: false,
            isLoading: viewModel.isLoading,
            searchPrompt: "Search or enter custom payee",
            onSelect: { id in
                viewModel.selectSplitPayee(rowID: row.id, payeeID: id)
                childPayeePickerRowID = nil
            },
            onCustomSelect: { name in
                viewModel.setSplitCustomPayee(rowID: row.id, name: name)
                childPayeePickerRowID = nil
            }
        )
    }

    private func childCategoryPicker(for row: TransactionSplitEditorRow) -> some View {
        TransactionCategorySelectionView(
            categoryGroups: viewModel.categoryGroups,
            selectedCategoryID: row.categoryID,
            isLoading: viewModel.isLoadingCategoryBalances,
            showsUncategorizedOption: true,
            onSelectCategory: { option in
                viewModel.setSplitCategory(rowID: row.id, categoryID: option.id, name: option.title)
                childCategoryPickerRowID = nil
            },
            onClearCategory: {
                viewModel.setSplitCategory(rowID: row.id, categoryID: nil, name: nil)
                childCategoryPickerRowID = nil
            }
        )
    }

    private func editorButtonRow(
        title: String,
        systemImage: String,
        value: String,
        isEnabled: Bool = true,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            focusedField = nil
            action()
        } label: {
            editorRowLabel(title: title, systemImage: systemImage, value: value, isEnabled: isEnabled)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .padding(.horizontal, density.rowHorizontalPadding)
        .padding(.vertical, density.editorRowVerticalPadding)
    }

    private func editorRowLabel(
        title: String,
        systemImage: String,
        value: String,
        isEnabled: Bool
    ) -> some View {
        HStack(spacing: 16) {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
                .foregroundStyle(ActualistTheme.secondaryText.opacity(isEnabled ? 1 : 0.68))
                .frame(width: density.iconSize)

            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                    .font(ActualistTypography.body(for: density))
                    .foregroundStyle(ActualistTheme.secondaryText.opacity(isEnabled ? 1 : 0.68))
                Text(value)
                    .font(ActualistTypography.rowTitle(for: density))
                    .foregroundStyle(isEnabled ? ActualistTheme.primaryText : ActualistTheme.secondaryText)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }

            Spacer()

            if isEnabled {
                Image(systemName: "chevron.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ActualistTheme.secondaryText)
            }
        }
        .contentShape(Rectangle())
    }

    private func editorPickerRow<MenuContent: View>(
        title: String,
        systemImage: String,
        value: String,
        @ViewBuilder menuContent: () -> MenuContent
    ) -> some View {
        Menu {
            menuContent()
        } label: {
            editorRowLabel(title: title, systemImage: systemImage, value: value, isEnabled: true)
        }
        .buttonStyle(.plain)
        .padding(.horizontal, density.rowHorizontalPadding)
        .padding(.vertical, density.editorRowVerticalPadding)
        .simultaneousGesture(TapGesture().onEnded { focusedField = nil })
    }
}

private struct PayeeSelectionView: View {
    @Environment(AppState.self) private var appState
    @Bindable var viewModel: TransactionEditorViewModel

    var body: some View {
        PayeePickerView(
            title: "Payee",
            items: viewModel.payeePickerItems,
            selectedIDs: Set(viewModel.selectedPayeeID.map { [$0] } ?? []),
            allowsMultipleSelection: false,
            isLoading: viewModel.isLoading,
            searchPrompt: "Search or enter custom payee",
            onSelect: { id in
                Task { await viewModel.selectPayee(id: id, using: appState) }
            },
            onCustomSelect: { name in
                Task { await viewModel.useCustomPayee(name, using: appState) }
            }
        )
    }
}

private extension View {
    func transactionEditorPanel() -> some View {
        background(ActualistTheme.surface, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
    }
}
