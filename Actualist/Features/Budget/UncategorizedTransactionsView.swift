import SwiftUI

struct UncategorizedTransactionsView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.actualistDensity) private var density
    @State private var viewModel: UncategorizedTransactionsViewModel
    @State private var selectedTransaction: SelectedUncategorizedTransaction?
    @State private var isBulkCategoryPickerPresented = false

    let month: String
    let onChanged: @MainActor () -> Void
    let onResolvedAll: @MainActor () -> Void

    init(
        sessionGeneration: Int,
        month: String,
        cachedSnapshot: LoadedUncategorizedTransactions?,
        onChanged: @escaping @MainActor () -> Void,
        onResolvedAll: @escaping @MainActor () -> Void
    ) {
        self.month = month
        self.onChanged = onChanged
        self.onResolvedAll = onResolvedAll
        _viewModel = State(
            initialValue: UncategorizedTransactionsViewModel(sessionGeneration: sessionGeneration, cachedSnapshot: cachedSnapshot)
        )
    }

    var body: some View {
        OverflowExpandingReviewSheet {
            sheet
        }
    }

    private var sheet: some View {
        ReviewSheetContent(appliesAccentTint: false) {
            ReviewSheetHeader(title: "Uncategorized")
            content
        }
        .scrollIndicators(.hidden)
        .reviewSheetBottomBar {
            if viewModel.isSelecting {
                ReviewSheetSecondaryButton(title: "Done", role: nil) {
                    viewModel.endSelection()
                }
                .disabled(viewModel.isCategorizing)
                .accessibilityIdentifier("uncategorized-select-done")

                ReviewSheetPrimaryButton {
                    isBulkCategoryPickerPresented = true
                } label: {
                    if viewModel.isBulkCategorizing {
                        ProgressView()
                    } else {
                        Text("Categorize")
                    }
                }
                .disabled(!viewModel.canSubmitSelection)
                .accessibilityIdentifier("uncategorized-categorize")

                ReviewSheetMoreMenu(accessibilityLabel: "Selected Transaction Actions") {
                    Button("Make Transfer", systemImage: "arrow.left.arrow.right") {
                        if let submission = viewModel.makeTransfer(month: month, using: appState) {
                            Task { handle(await submission.value) }
                        }
                    }
                    .disabled(!viewModel.canMakeTransfer)
                    .accessibilityIdentifier("uncategorized-make-transfer")
                }
                .disabled(viewModel.isCategorizing)
                .accessibilityIdentifier("uncategorized-selection-actions")
            } else {
                ReviewSheetSecondaryButton(title: "Close") { dismiss() }
                    .accessibilityIdentifier("uncategorized-close")

                if viewModel.canBeginSelection {
                    ReviewSheetPrimaryButton {
                        viewModel.beginSelection()
                    } label: {
                        Text("Select")
                    }
                    .disabled(viewModel.isCategorizing)
                    .accessibilityIdentifier("uncategorized-select-done")
                }
            }
        }
        .appSwitcherPrivacyAwareDragIndicator()
        .presentationBackground(ActualistTheme.background)
        .task {
            await viewModel.loadIfNeeded(month: month, using: appState)
        }
        .onBudgetSessionChange { dismiss() }
        .onChange(of: appState.dataRevision(of: UncategorizedTransactionsViewModel.followedCaches)) { _, revision in
            Task { await viewModel.followChange(revision, month: month, using: appState) }
        }
        .sheet(item: $selectedTransaction) { selection in
            TransactionCategorySelectionView(
                categoryGroups: viewModel.categoryGroups,
                selectedCategoryID: nil,
                isLoading: viewModel.isLoading,
                showsUncategorizedOption: false
            ) { option in
                Task {
                    handle(await viewModel.categorize(
                        selection.transaction,
                        as: option,
                        month: month,
                        using: appState
                    ))
                }
            }
            .appSwitcherPrivacyProtected(using: appState)
        }
        .sheet(isPresented: $isBulkCategoryPickerPresented) {
            TransactionCategorySelectionView(
                categoryGroups: viewModel.categoryGroups,
                selectedCategoryID: nil,
                isLoading: viewModel.isLoading,
                showsUncategorizedOption: false
            ) { option in
                Task {
                    handle(await viewModel.categorizeSelection(
                        as: option,
                        month: month,
                        using: appState
                    ))
                }
            }
            .appSwitcherPrivacyProtected(using: appState)
        }
        .modifier(MakeTransferConfirmationAlert(warning: MakeTransferWarning(
            presentation: viewModel.transfer,
            onConfirm: {
                if let submission = viewModel.confirmTransfer(reviewID: $0, month: month, using: appState) {
                    Task { handle(await submission.value) }
                }
            },
            onCancel: { viewModel.cancelTransferConfirmation(reviewID: $0, month: month, using: appState) }
        )))
        .sensoryFeedback(.success, trigger: viewModel.transfer.commitFeedback)
        .confirmationDialog(
            viewModel.reconciledCategorization?.presentation?.title ?? "Reconciled Transaction",
            isPresented: reconciledCategorizationBinding,
            titleVisibility: .visible,
            presenting: viewModel.reconciledCategorization
        ) { pending in
            Button(pending.presentation?.confirmationTitle ?? "Categorize") {
                if let submission = viewModel.confirmReconciledCategorization(pending, using: appState) {
                    Task { handle(await submission.value) }
                }
            }
            Button("Cancel", role: .cancel) {
                viewModel.dismissReconciledCategorization()
            }
        } message: { pending in
            Text(pending.presentation?.message ?? "")
        }
    }

    private var reconciledCategorizationBinding: Binding<Bool> {
        .presented(
            when: { viewModel.reconciledCategorization != nil },
            onDismiss: { viewModel.dismissReconciledCategorization() }
        )
    }

    private func handle(_ resolved: UncategorizedTransactionsViewModel.CategorizationResult) {
        if resolved.didChange {
            onChanged()
        }
        if resolved.resolvedAll {
            onResolvedAll()
            dismiss()
        }
    }

    @ViewBuilder
    private var content: some View {
        if viewModel.isLoading, viewModel.transactions.isEmpty {
            HStack {
                ProgressView()
                Text("Loading transactions")
                    .foregroundStyle(ActualistTheme.secondaryText)
            }
            .frame(maxWidth: .infinity)
            .actualistReviewCard()
        } else if viewModel.transactions.isEmpty, let errorMessage = viewModel.errorMessage {
            VStack(spacing: 12) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.title)
                    .foregroundStyle(ActualistTheme.danger)
                Text(errorMessage)
                    .font(ActualistTypography.rowTitle(for: density))
                    .foregroundStyle(ActualistTheme.primaryText)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .actualistReviewCard()
        } else if viewModel.transactions.isEmpty {
            VStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title)
                    .foregroundStyle(ActualistTheme.positive)
                Text("No uncategorized transactions")
                    .font(ActualistTypography.rowTitle(for: density))
                    .foregroundStyle(ActualistTheme.primaryText)
            }
            .frame(maxWidth: .infinity)
            .actualistReviewCard()
        } else {
            VStack(alignment: .leading, spacing: 14) {
                if let errorMessage = viewModel.errorMessage {
                    Text(errorMessage)
                        .font(ActualistTypography.rowTitle(for: density))
                        .foregroundStyle(ActualistTheme.danger)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(ActualistTheme.elevatedSurface, in: RoundedRectangle(cornerRadius: ActualistTheme.Radius.card, style: .continuous))
                }

                VStack(alignment: .leading, spacing: 12) {
                    ForEach(viewModel.transactionGroups, id: \.date) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(group.title)
                                .font(ActualistTypography.sectionTitle(for: density))
                                .foregroundStyle(ActualistTheme.primaryText)
                                .padding(.horizontal, density.rowHorizontalPadding)

                            VStack(spacing: 0) {
                                ForEach(Array(group.transactions.enumerated()), id: \.element.rowID) { index, transaction in
                                    uncategorizedButton(
                                        for: transaction,
                                        showsBottomSeparator: index < group.transactions.count - 1
                                    )
                                }
                            }
                            .actualistCardSurface(clipsContent: true)
                        }
                    }
                }
            }
        }
    }

    private func uncategorizedButton(
        for transaction: ActualTransaction,
        showsBottomSeparator: Bool
    ) -> some View {
        Button {
            guard !viewModel.isCategorizing, viewModel.canCategorize(transaction) else {
                return
            }
            if viewModel.isSelecting {
                viewModel.toggleSelection(transaction)
            } else {
                selectedTransaction = SelectedUncategorizedTransaction(transaction: transaction)
            }
        } label: {
            ZStack {
                TransactionRow(
                    transaction: transaction,
                    semantics: displaySemantics(for: transaction),
                    isPrivacyModeEnabled: appState.settings.randomizedDisplayValuesEnabled,
                    highlightsIncomeAmounts: appState.settings.greenIncomeTransactionAmountsEnabled,
                    showsBottomSeparator: showsBottomSeparator
                )
                .padding(.leading, viewModel.isSelecting ? 34 : 0)

                if viewModel.isSelecting {
                    HStack {
                        Image(
                            systemName: viewModel.isSelected(transaction)
                                ? "checkmark.circle.fill"
                                : "circle"
                        )
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(
                            viewModel.isSelected(transaction)
                                ? ActualistTheme.accent
                                : ActualistTheme.secondaryText
                        )
                        .padding(.leading, density.rowHorizontalPadding)
                        Spacer()
                    }
                }

                if viewModel.categorizingTransactionID == transaction.rowID {
                    HStack {
                        Spacer()
                        ProgressView()
                            .controlSize(.small)
                            .padding(8)
                            .background(ActualistTheme.surface, in: Circle())
                    }
                    .padding(.trailing, density.rowHorizontalPadding)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!viewModel.canCategorize(transaction) || viewModel.isCategorizing)
        .animation(.snappy, value: viewModel.isSelecting)
    }

    private func displaySemantics(for transaction: ActualTransaction) -> TransactionRowSemantics {
        viewModel.rowSemantics(
            for: transaction,
            privacyEnabled: appState.settings.randomizedDisplayValuesEnabled
        )
    }
}

private struct SelectedUncategorizedTransaction: Identifiable {
    let transaction: ActualTransaction

    var id: String {
        transaction.rowID
    }
}
