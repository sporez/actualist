import SwiftUI

/// Review surface for the CSV import workflow. Displays already-decided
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
        ReviewSheetContent {
            ReviewSheetHeader(
                title: "Import CSV",
                subtitle: "Review the transactions before anything is added to this account."
            )
            .accessibilityIdentifier("transaction-csv-import-review")

            Button(action: coordinator.editSettings) {
                Label("Import Settings", systemImage: "slider.horizontal.3")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.glass)
            .accessibilityIdentifier("transaction-csv-import-settings")

            if !coordinator.summaryLines.isEmpty {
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
                importRow(row)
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
    private func importRow(_ row: TransactionCSVImportReviewRow) -> some View {
        let amount = TransactionCommandReviewFormatting.amountText(
            row.row.amountMinorUnits,
            seed: row.id,
            currency: currency,
            isPrivacyModeEnabled: isPrivacyModeEnabled
        )
        let context = "\(TransactionCommandReviewFormatting.dateText(row.row.dateText, locale: .current)) · \(amount)"
        if coordinator.isIncluded(row) || coordinator.isToggleable(row) {
            Button {
                coordinator.toggleIncluded(row)
            } label: {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: coordinator.isIncluded(row) ? "checkmark.circle.fill" : "circle")
                        .actualistScaledSymbol(size: 14, weight: .semibold, relativeTo: .subheadline)
                        .foregroundStyle(coordinator.isIncluded(row) ? ActualistTheme.accent : ActualistTheme.secondaryText)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(Self.outcomeTitle(row.outcome))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(ActualistTheme.primaryText)
                        Text(context)
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(ActualistTheme.secondaryText)
                        if let payee = TransactionCommandReviewFormatting.note(
                            row.row.payeeName.isEmpty ? nil : row.row.payeeName,
                            isPrivacyModeEnabled: isPrivacyModeEnabled
                        ) {
                            Text(payee)
                                .font(.caption)
                                .foregroundStyle(ActualistTheme.secondaryText)
                        }
                        if let warning = row.row.amountWarning {
                            Label(Self.amountWarningText(warning), systemImage: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(ActualistTheme.warning)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .font(.subheadline)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("transaction-csv-import-row-\(row.id)")
        } else {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "minus.circle")
                    .actualistScaledSymbol(size: 14, weight: .semibold, relativeTo: .subheadline)
                    .foregroundStyle(ActualistTheme.secondaryText)
                VStack(alignment: .leading, spacing: 3) {
                    Text(Self.outcomeTitle(row.outcome))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ActualistTheme.secondaryText)
                    Text(context)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(ActualistTheme.secondaryText)
                }
                Spacer(minLength: 0)
            }
            .font(.subheadline)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("transaction-csv-import-row-\(row.id)")
        }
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
        case .skippedByRule:
            return "Skipped by a rule"
        }
    }
}
