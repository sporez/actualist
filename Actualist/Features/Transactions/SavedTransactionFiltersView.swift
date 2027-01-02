import SwiftUI

struct SavedTransactionFiltersView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @FocusState private var isNameFocused: Bool
    @Bindable var coordinator: SavedTransactionFiltersCoordinator

    var body: some View {
        NavigationStack {
            ReviewSheetContent {
                ReviewSheetHeader(
                    title: "Saved Filters",
                    subtitle: "Reuse filters for this transaction list."
                )
                if coordinator.unavailableMessage == nil {
                    if let reason = coordinator.unsavableText {
                        unsavableFilterCard(reason)
                    } else if coordinator.offersSaving {
                        saveCurrentFilterCard
                    }
                }
                if let message = coordinator.errorMessage {
                    Label(message, systemImage: "exclamationmark.circle")
                        .font(.footnote)
                        .foregroundStyle(ActualistTheme.danger)
                        .actualistReviewCard(padding: 12)
                }
                if let message = coordinator.statusMessage {
                    Label(message, systemImage: "checkmark.circle")
                        .font(.footnote)
                        .foregroundStyle(ActualistTheme.positive)
                        .actualistReviewCard(padding: 12)
                }
                if let unavailableMessage = coordinator.unavailableMessage {
                    ContentUnavailableView(
                        "Saved Filters Unavailable",
                        systemImage: "line.3.horizontal.decrease.circle",
                        description: Text(unavailableMessage)
                    )
                } else if coordinator.isLoading && coordinator.filters.isEmpty {
                    ProgressView("Loading saved filters")
                        .frame(maxWidth: .infinity)
                } else if coordinator.filters.isEmpty {
                    ContentUnavailableView(
                        "No Saved Filters",
                        systemImage: "line.3.horizontal.decrease.circle",
                        description: Text(coordinator.offersSaving
                            ? "Save this filter to use it again." : "Set filters under More Filters to save them here.")
                    )
                } else {
                    if coordinator.showsReplacementNotice {
                        ReviewSheetFootnote("Existing filters will be cleared.")
                    }
                    LazyVStack(spacing: 8) {
                        ForEach(coordinator.filters) { filter in filterRow(filter) }
                    }
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .onTapGesture { isNameFocused = false }
            .toolbar(.hidden, for: .navigationBar)
            .reviewSheetBottomBar {
                if coordinator.unavailableMessage == nil, coordinator.offersSaving {
                    ReviewSheetSecondaryButton(title: "Done") {
                        dismiss()
                    }

                    ReviewSheetPrimaryButton {
                        isNameFocused = false
                        Task { await coordinator.saveCurrentConditions() }
                    } label: {
                        Text(coordinator.isSaving ? "Saving…"
                            : coordinator.modifiedActiveFilter == nil ? "Save Filter" : "Save As New")
                    }
                    .disabled(!coordinator.canSaveCurrentConditions)
                    .accessibilityIdentifier("saved-transaction-filter-save")
                } else {
                    ReviewSheetPrimaryButton {
                        dismiss()
                    } label: {
                        Text("Done")
                    }
                }
            }
        }
        .frame(idealWidth: 560)
        .presentationSizing(.page.fitted(horizontal: true, vertical: false))
        .presentationBackground(ActualistTheme.background)
        .task(id: coordinator.loadRevision) { await coordinator.load() }
        .sensoryFeedback(.success, trigger: coordinator.mutationFeedback)
        .onDisappear { coordinator.cancel() }
        .sheet(item: editBinding) { edit in
            TransactionFilterSheet(
                workflow: edit.workflow,
                budgetID: coordinator.budgetID,
                repository: appState.transactionRepository,
                categoryRepository: appState.localFirstStore.categoryLifecycle,
                availableAccounts: appState.accountRepository
                    .accountDisplays(budgetID: coordinator.budgetID)
                    .map(\.account),
                savedFilter: editorSave(edit)
            )
            .appSwitcherPrivacyProtected(using: appState)
        }
        .alert(
            "Rename Saved Filter",
            isPresented: renameBinding,
            presenting: coordinator.filterBeingRenamed
        ) { filter in
            TextField("Name", text: $coordinator.renameDraft)
            Button("Save") { Task { await coordinator.confirmRename(filter) } }
            Button("Cancel", role: .cancel) { coordinator.cancelRename() }
        } message: { _ in
            Text(coordinator.errorMessage ?? "Choose a name for this filter.")
        }
    }

    /// Writes an edit over the saved filter, or a duplicate as a filter of its own.
    private func editorSave(_ edit: SavedTransactionFilterEdit) -> TransactionFilterSheet.SavedFilter {
        guard edit.isDuplicate else {
            return .init(title: "Edit Filter", subtitle: edit.filter.name, isSaving: coordinator.isSaving) {
                await coordinator.confirmEdit(edit)
            }
        }
        let name = SavedTransactionFilterPresentation.name(of: edit.filter)
        return .init(
            title: "Duplicate Filter",
            subtitle: "Change the conditions of “\(name)” and name the new filter.",
            newName: $coordinator.duplicateName,
            isSaving: coordinator.isSaving
        ) {
            await coordinator.confirmDuplicate(edit)
        }
    }

    private func cardTitle(_ title: String) -> some View {
        Text(title)
            .font(.headline.weight(.bold))
            .foregroundStyle(ActualistTheme.primaryText)
    }

    private func unsavableFilterCard(_ reason: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            cardTitle("Current Filters")
            Text(reason)
                .font(.subheadline)
                .foregroundStyle(ActualistTheme.secondaryText)
        }
        .actualistReviewCard()
    }

    /// Conditions that are saved nowhere. Those of a changed saved filter can go over it, or into a new one.
    private var saveCurrentFilterCard: some View {
        let modifiedName = coordinator.modifiedActiveFilter.map(SavedTransactionFilterPresentation.name(of:))
        return VStack(alignment: .leading, spacing: 10) {
            cardTitle(modifiedName.map { "\($0) (modified)" } ?? "Current Filters")
            conditionList(coordinator.currentConditionTexts, join: coordinator.currentJoinText)
            if let modifiedName {
                Button {
                    isNameFocused = false
                    Task { await coordinator.updateActiveFilter() }
                } label: {
                    Text("Update \(modifiedName)")
                        .reviewSheetActionLabel()
                }
                .buttonStyle(.glass)
                .disabled(coordinator.isSaving)
                .accessibilityIdentifier("saved-transaction-filter-update")
            }
            TextField(modifiedName == nil ? "Filter name" : "New filter name", text: $coordinator.nameDraft)
                .focused($isNameFocused)
                .submitLabel(.done)
                .reviewSheetFieldStyle()
                .accessibilityIdentifier("saved-transaction-filter-name")
            if coordinator.offersDefaultFilter {
                Toggle("Set as default", isOn: $coordinator.setsCreatedFilterAsDefault)
                    .font(.subheadline)
                    .accessibilityHint("Spending opens with this filter")
                    .accessibilityIdentifier("saved-transaction-filter-create-default")
            }
        }
        .actualistReviewCard()
    }

    private func conditionList(_ texts: [String], join: String?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            if let join {
                Text(join)
                    .fontWeight(.semibold)
            }
            ForEach(Array(texts.enumerated()), id: \.offset) { _, text in
                Text(text)
            }
        }
        .font(.footnote)
        .foregroundStyle(ActualistTheme.secondaryText)
        .multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func filterRow(_ filter: SavedTransactionFilter) -> some View {
        let activeText = coordinator.activeText(of: filter)
        return HStack(spacing: 10) {
            Button { coordinator.apply(filter) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(SavedTransactionFilterPresentation.name(of: filter))
                            .font(.headline)
                            .foregroundStyle(ActualistTheme.primaryText)
                        if coordinator.isDefault(filter) {
                            Image(systemName: "star.fill")
                                .font(.footnote)
                                .foregroundStyle(ActualistTheme.accent)
                                .accessibilityLabel("Default filter")
                        }
                    }
                    if let activeText {
                        Label(activeText, systemImage: "line.3.horizontal.decrease")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(ActualistTheme.primaryText)
                    }
                    conditionList(coordinator.conditionTexts(of: filter), join: coordinator.joinText(of: filter))
                    if let reason = SavedTransactionFilterPresentation.unusableText(filter) {
                        Text(reason)
                            .font(.footnote)
                            .foregroundStyle(ActualistTheme.warning)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!filter.isSupported)
            .accessibilityAddTraits(activeText == nil ? [] : .isSelected)
            .accessibilityIdentifier("saved-transaction-filter-apply-\(filter.id)")

            Menu {
                if coordinator.isDefault(filter) {
                    Button("Remove as Default", systemImage: "star.slash") { coordinator.removeDefault() }
                } else if coordinator.offersDefaultFilter, filter.isSupported {
                    Button("Set as Default", systemImage: "star") { coordinator.setDefault(filter) }
                }
                if filter.isSupported {
                    Button("Edit", systemImage: "slider.horizontal.3") {
                        isNameFocused = false
                        coordinator.beginEdit(filter)
                    }
                    Button("Rename", systemImage: "pencil") { coordinator.beginRename(filter) }
                    Button("Duplicate", systemImage: "plus.square.on.square") {
                        isNameFocused = false
                        coordinator.beginDuplicate(filter)
                    }
                }
                Button("Delete", systemImage: "trash", role: .destructive) {
                    coordinator.requestDelete(filter)
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.body.weight(.semibold))
                    .frame(width: 36, height: 36)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Actions for \(filter.name)")
            .neutralPresentationTint {
                $0.confirmationDialog(
                    "Delete Saved Filter?",
                    isPresented: deleteBinding.isPresented(matching: filter.id),
                    titleVisibility: .visible
                ) {
                    Button("Delete \(filter.name)", role: .destructive) {
                        Task { await coordinator.confirmDelete(filter) }
                    }
                    Button("Cancel", role: .cancel) { coordinator.cancelDelete() }
                } message: {
                    Text("This removes \(filter.name) from your saved filters.")
                }
            }
        }
        .actualistReviewCard(padding: 12)
    }

    private var deleteBinding: Binding<SavedTransactionFilter?> {
        .presentedItem({ coordinator.filterBeingDeleted }, onDismiss: { coordinator.cancelDelete() })
    }

    private var editBinding: Binding<SavedTransactionFilterEdit?> {
        .presentedItem({ coordinator.filterBeingEdited }, onDismiss: { coordinator.endEdit() })
    }

    private var renameBinding: Binding<Bool> {
        .presented(
            when: { coordinator.filterBeingRenamed != nil },
            onDismiss: { coordinator.cancelRename() }
        )
    }
}
