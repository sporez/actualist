import SwiftUI

/// Edits the filters on a transaction list, or with `savedFilter` a saved or a new one.
struct TransactionFilterSheet: View {
    struct SavedFilter {
        let title: String
        let subtitle: String
        /// What a new filter is called. Nil for one that keeps its name.
        var newName: Binding<String>?
        let isSaving: Bool
        /// Returns whether the filter was saved; a refusal shows in the sheet.
        let save: @MainActor () async -> Bool
    }

    private static let validationMessageID = "transaction-filter-validation"

    @Environment(\.dismiss) private var dismiss
    @FocusState private var focus: TransactionFilterFocus?
    /// Brings the message back into view when the same save is refused again.
    @State private var refusedSaves = 0
    @Bindable var workflow: TransactionFilterWorkflow
    let budgetID: String
    let repository: any TransactionRepositoryProtocol
    let categoryRepository: any BudgetCategoryLifecycleRepositoryProtocol
    let availableAccounts: [ActualAccount]
    var savedFilter: SavedFilter?

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ReviewSheetContent {
                    ReviewSheetHeader(
                        title: savedFilter?.title ?? "More Filters",
                        subtitle: savedFilter?.subtitle ?? "Refine this transaction list."
                    )
                    if let newName = savedFilter?.newName {
                        TextField("Filter name", text: newName)
                            .focused($focus, equals: .name)
                            .submitLabel(.done)
                            .reviewSheetFieldStyle()
                            .accessibilityIdentifier("transaction-filter-new-name")
                    }
                    Button("Reset Filters", systemImage: "arrow.counterclockwise") {
                        workflow.resetDraft()
                    }
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .tint(ActualistTheme.accent)
                    .accessibilityIdentifier("transaction-filter-reset")
                    uncategorizedCard
                    joinCard
                    ForEach($workflow.drafts) { $draft in
                        TransactionFilterConditionCard(workflow: workflow, draft: $draft, focus: $focus)
                    }
                    addConditionMenu
                    preservedConditionsCard
                    loadStateCard
                    if let message = workflow.validationMessage {
                        Label(message, systemImage: "exclamationmark.circle")
                            .font(.footnote)
                            .foregroundStyle(ActualistTheme.danger)
                            .actualistReviewCard(padding: 12)
                            .id(Self.validationMessageID)
                    }
                }
                .accessibilityIdentifier("transaction-filter-review-scroll")
                .scrollDismissesKeyboard(.interactively)
                .onTapGesture { focus = nil }
                // The message is below the conditions, out of sight when Apply is tapped further up.
                .onChange(of: workflow.validationMessage) { _, message in
                    guard message != nil else { return }
                    withAnimation { proxy.scrollTo(Self.validationMessageID, anchor: .bottom) }
                }
                .onChange(of: refusedSaves) {
                    withAnimation { proxy.scrollTo(Self.validationMessageID, anchor: .bottom) }
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .reviewSheetBottomBar {
                ReviewSheetSecondaryButton { dismiss() }
                .accessibilityIdentifier("transaction-filter-cancel")

                ReviewSheetPrimaryButton {
                    focus = nil
                    submit()
                } label: {
                    Text(primaryTitle)
                }
                .disabled(savedFilter?.isSaving == true)
                .accessibilityIdentifier("transaction-filter-apply")
            }
        }
        .frame(idealWidth: 560)
        .presentationSizing(.page.fitted(horizontal: true, vertical: false))
        .presentationBackground(ActualistTheme.background)
        .accessibilityIdentifier("transaction-filter-sheet")
        .task {
            await workflow.loadOptions(
                budgetID: budgetID,
                repository: repository,
                categoryRepository: categoryRepository,
                availableAccounts: availableAccounts
            ).value
        }
        .onDisappear { workflow.cancelLoading() }
    }

    private var primaryTitle: String {
        guard let savedFilter else { return "Apply" }
        return savedFilter.isSaving ? "Saving…" : "Save"
    }

    private func submit() {
        guard let savedFilter else {
            if workflow.apply() { dismiss() }
            return
        }
        Task { if await savedFilter.save() { dismiss() } else { refusedSaves += 1 } }
    }

    /// The Uncategorized list as the scope of the conditions. A saved filter has none.
    @ViewBuilder
    private var uncategorizedCard: some View {
        if workflow.isUncategorized {
            VStack(alignment: .leading, spacing: 8) {
                TransactionFilterCardHeading(title: "Uncategorized", symbol: "questionmark.folder")
                Text("Added conditions narrow this list. Remove Uncategorized to save a named filter.")
                    .font(.footnote)
                    .foregroundStyle(ActualistTheme.secondaryText)
                Button("Remove Uncategorized", systemImage: "minus.circle", role: .destructive) {
                    focus = nil
                    workflow.removeUncategorized()
                }
                .font(.footnote)
                .buttonStyle(.plain)
                .foregroundStyle(ActualistTheme.danger)
                .padding(.top, 4)
                .accessibilityIdentifier("transaction-filter-remove-uncategorized")
            }
            .actualistReviewCard()
        }
    }

    private var joinCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            TransactionFilterCardHeading(title: "Match conditions", symbol: "line.3.horizontal.decrease")
            Picker("Match conditions", selection: $workflow.conditionsJoin) {
                Text("All (AND)").tag(TransactionQueryJoin.and)
                Text("Any (OR)").tag(TransactionQueryJoin.or)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("transaction-filter-join")
            if savedFilter == nil {
                Text("Your search also applies.")
                    .font(.footnote)
                    .foregroundStyle(ActualistTheme.secondaryText)
            }
        }
        .actualistReviewCard()
    }

    private var addConditionMenu: some View {
        Menu {
            ForEach(TransactionFilterField.allCases, id: \.self) { field in
                Button(field.title, systemImage: field.symbol) { workflow.addCondition(field) }
            }
        } label: {
            Label("Add Condition", systemImage: "plus")
        }
        .buttonStyle(.glass)
        .controlSize(.small)
        .tint(ActualistTheme.accent)
        .accessibilityIdentifier("transaction-filter-add-condition")
    }

    @ViewBuilder
    private var preservedConditionsCard: some View {
        if !workflow.preservedConditionSummaries.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                TransactionFilterCardHeading(title: "Other conditions on this filter", symbol: "info.circle")
                ForEach(Array(workflow.preservedConditionSummaries.enumerated()), id: \.offset) { _, summary in
                    ReviewSheetFootnote(summary)
                }
            }
            .actualistReviewCard(padding: 12)
        }
    }

    @ViewBuilder
    private var loadStateCard: some View {
        if workflow.isLoading {
            ProgressView("Loading filter options")
                .frame(maxWidth: .infinity)
        } else if let errorMessage = workflow.errorMessage {
            VStack(alignment: .leading, spacing: 8) {
                Text("Some filter options could not be loaded. Try again.")
                    .font(.headline)
                Text(errorMessage)
                    .font(.footnote)
                    .foregroundStyle(ActualistTheme.secondaryText)
                Button("Retry") {
                    workflow.loadOptions(
                        budgetID: budgetID,
                        repository: repository,
                        categoryRepository: categoryRepository,
                        availableAccounts: availableAccounts
                    )
                }
                .buttonStyle(.glass)
            }
            .actualistReviewCard(padding: 12)
        }
    }
}
