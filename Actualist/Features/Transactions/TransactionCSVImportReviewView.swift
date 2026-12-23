import SwiftUI

/// Review surface for file imports. Displays already-decided
/// outcomes and calls coordinator intents; amounts come pre-decided from
/// the parsed rows through the shared review formatting helper.
struct TransactionCSVImportReviewView: View {
    @Bindable var coordinator: TransactionCSVImportCoordinator
    let repository: any TransactionCSVImportRepositoryProtocol
    let currency: BudgetCurrency
    let isPrivacyModeEnabled: Bool
    let onCancel: () -> Void

    var body: some View {
        switch coordinator.state {
        case .idle:
            EmptyView()
        case .loading:
            TransactionCommandProgressSheet(
                title: "Reading File",
                message: "Checking the file against this account…"
            )
        case .configuring(let editor, _):
            TransactionCSVSettingsView(
                editor: editor,
                isPrivacyModeEnabled: isPrivacyModeEnabled,
                onCancel: coordinator.cancelSettings,
                onReview: { Task { await coordinator.reviewSettings(repository: repository) } },
                onFileChange: coordinator.refreshSample
            )
        case .reviewing(let review):
            reviewSheet(review)
        case .submitting:
            TransactionCommandProgressSheet(
                title: "Importing",
                message: "Importing the transactions…"
            )
        case .failed(let message):
            failureSheet(message)
        }
    }

    private func reviewSheet(_ review: TransactionCSVImportReview) -> some View {
        ReviewSheetScroll {
            LazyVStack(alignment: .leading, spacing: 14) {
                ReviewSheetHeader(
                    title: "Import \((review.settings?.format ?? .csv).title)",
                    subtitle: "Review the transactions before anything is added to this account."
                )
                .accessibilityIdentifier("transaction-csv-import-review")

                Button(action: coordinator.editSettings) {
                    Label("Import Settings", systemImage: "slider.horizontal.3")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .accessibilityIdentifier("transaction-csv-import-settings")

                if review.rows.isEmpty {
                    Text(review.settings?.startDate == nil
                         ? "No transactions found in this file."
                         : "No transactions on or after the selected date.")
                        .foregroundStyle(ActualistTheme.secondaryText)
                } else {
                    VStack(spacing: 8) {
                        ForEach(coordinator.summaryLines) { line in
                            ReviewSummaryRow(
                                title: line.title,
                                value: "\(line.count)",
                                symbol: line.symbol
                            )
                        }
                    }
                    .actualistReviewCard()
                }

                if let notice = coordinator.skippedRuleNotice {
                    ReviewSheetNotice(message: notice, symbol: "exclamationmark.triangle", tone: .warning)
                }

                if let notice = coordinator.reviewNotice {
                    Label(notice, systemImage: "arrow.uturn.backward.circle")
                        .font(.caption)
                        .foregroundStyle(ActualistTheme.secondaryText)
                        .accessibilityIdentifier("transaction-csv-import-undo-notice")
                }

                ForEach(review.rows) { row in
                    importRow(row, review: review)
                }
            }
        }
        .reviewSheetBottomBar {
            ReviewSheetSecondaryButton(action: onCancel)
                .accessibilityIdentifier("transaction-csv-import-cancel")
            ReviewSheetPrimaryButton {
                Task { await coordinator.submit(repository: repository) }
            } label: {
                Text(coordinator.submitTitle)
            }
            .disabled(!coordinator.canSubmit)
            .accessibilityIdentifier("transaction-csv-import-confirm")
        }
        .background(ActualistTheme.background)
        .reviewSheetDetents([.large])
        .appSwitcherPrivacyAwareDragIndicator()
    }

    @ViewBuilder
    private func importRow(_ row: TransactionCSVImportReviewRow, review: TransactionCSVImportReview) -> some View {
        let identifier = "transaction-csv-import-row-\(row.id)"
        if row.separateInsert != nil {
            Menu {
                Picker("Import Action", selection: Binding(
                    get: { coordinator.choice(for: row) },
                    set: { coordinator.choose($0, for: row) }
                )) {
                    Text(row.outcome.writes ? "Merge" : "Leave Unchanged")
                        .tag(TransactionCSVImportReviewRow.Choice.automatic)
                    Text("Add as New").tag(TransactionCSVImportReviewRow.Choice.addAsNew)
                    if row.outcome.writes {
                        Text("Skip").tag(TransactionCSVImportReviewRow.Choice.skip)
                    }
                }
            } label: {
                rowLabel(row, review: review)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(identifier)
        } else if row.outcome.writes {
            Button { coordinator.toggleIncluded(row) } label: {
                rowLabel(row, review: review)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier(identifier)
        } else {
            rowLabel(row, review: review)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier(identifier)
        }
    }

    private func rowLabel(_ row: TransactionCSVImportReviewRow, review: TransactionCSVImportReview) -> some View {
        let values = review.values(for: row, choice: coordinator.choice(for: row))
        let amount = TransactionCommandReviewFormatting.amountText(
            values.amountMinorUnits,
            seed: row.id,
            currency: currency,
            isPrivacyModeEnabled: isPrivacyModeEnabled
        )
        let context = "\(TransactionCommandReviewFormatting.dateText(values.dateText, locale: .current)) · \(amount)"
        let included = coordinator.isIncluded(row)
        let title = switch coordinator.choice(for: row) {
        case .automatic: Self.outcomeTitle(row.outcome)
        case .addAsNew: "Add as new"
        case .skip: "Skipped"
        }
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: included ? "checkmark.circle.fill" : (row.outcome.writes ? "circle" : "minus.circle"))
                .actualistScaledSymbol(size: 14, weight: .semibold, relativeTo: .subheadline)
                .foregroundStyle(included ? ActualistTheme.accent : ActualistTheme.secondaryText)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(included ? ActualistTheme.primaryText : ActualistTheme.secondaryText)
                Text(context)
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(ActualistTheme.secondaryText)
                if let file = TransactionCommandReviewFormatting.fileDifference(
                    row.row, from: values, currency: currency, isPrivacyModeEnabled: isPrivacyModeEnabled
                ) {
                    Text(file)
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(ActualistTheme.secondaryText)
                }
                if let payee = TransactionCommandReviewFormatting.note(values.payeeName, isPrivacyModeEnabled: isPrivacyModeEnabled) {
                    Text(payee).font(.caption)
                }
                if let category = TransactionCommandReviewFormatting.note(values.categoryName, isPrivacyModeEnabled: isPrivacyModeEnabled) {
                    Text(category).font(.caption).foregroundStyle(ActualistTheme.secondaryText)
                }
                if let notes = TransactionCommandReviewFormatting.note(values.notes, isPrivacyModeEnabled: isPrivacyModeEnabled) {
                    Text(notes).font(.caption).foregroundStyle(ActualistTheme.secondaryText)
                }
                if let warning = row.row.amountWarning {
                    Label(Self.amountWarningText(warning), systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(ActualistTheme.warning)
                }
            }
            Spacer(minLength: 0)
            if row.separateInsert != nil {
                Image(systemName: "chevron.up.chevron.down")
                    .foregroundStyle(ActualistTheme.secondaryText)
                    .accessibilityHidden(true)
            }
        }
        .font(.subheadline)
        .contentShape(Rectangle())
    }

    private func failureSheet(_ message: String) -> some View {
        ReviewSheetContent {
            ReviewSheetHeader(
                title: "Could Not Import",
                subtitle: message
            )
            .accessibilityIdentifier("transaction-csv-import-failed")
        }
        .reviewSheetBottomBar {
            ReviewSheetPrimaryButton(action: onCancel) {
                Text("Close")
            }
        }
        .background(ActualistTheme.background)
        .toolbarlessSheetDetents([.medium])
        .presentationDragIndicator(.visible)
    }

    static func amountWarningText(_ warning: TransactionCSVImportAmountWarning) -> String {
        switch warning {
        case .unreadable:
            return "Amount could not be read, so it imports as 0"
        case .emptyWhileAnotherColumnHasAmount:
            return "Amount column is empty, so it imports as 0. Another column on this row has an amount."
        }
    }

    static func outcomeTitle(_ outcome: TransactionCSVImportReviewRow.Outcome) -> String {
        switch outcome {
        case .insert(_, let isTransfer):
            return isTransfer ? "New transfer" : "New transaction"
        case .update:
            return "Update existing transaction"
        case .unchanged:
            return "Duplicate, unchanged"
        case .reconciled:
            return "Matches a reconciled transaction"
        case .skippedDeleted:
            return "Previously deleted, skipped"
        case .skippedByRule:
            return "Skipped by a rule"
        }
    }
}
