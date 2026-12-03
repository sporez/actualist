import SwiftUI

struct TransactionScheduleConversionReviewView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var coordinator: TransactionScheduleConversionCoordinator
    let repository: any TransactionScheduleConversionRepositoryProtocol
    let onCommitted: @MainActor (TransactionScheduleConversionOutcome) -> Void

    var body: some View {
        Group {
            switch coordinator.state {
            case .idle:
                ContentUnavailableView("Transaction", systemImage: "calendar.badge.plus")
            case .loading:
                ProgressView("Preparing Conversion Review")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .review(let review): reviewContent(review)
            case .submitting:
                progressContent
            case .failed(let message): failure(message)
            }
        }
        .background(ActualistTheme.background)
        .frame(idealWidth: 540)
        .reviewSheetDetents([.large])
        .presentationSizing(.page.fitted(horizontal: true, vertical: false))
        .presentationBackground(ActualistTheme.background)
        .interactiveDismissDisabled(coordinator.state.isSubmitting)
    }

    private func reviewContent(_ review: TransactionScheduleConversionReviewContent) -> some View {
        ReviewSheetContent {
            ReviewSheetHeader(
                title: "Convert Future Transaction",
                subtitle: "Review the schedule that will replace this transaction."
            )
            .accessibilityIdentifier("transaction-schedule-conversion-review")
            VStack(spacing: 10) {
                ReviewSummaryRow(title: "Date", value: review.dateText, symbol: "calendar")
                ReviewSummaryRow(title: "Amount", value: review.amountText, symbol: "dollarsign.circle")
                ReviewSummaryRow(title: "Account", value: review.accountText, symbol: "building.columns")
                ReviewSummaryRow(title: "Payee", value: review.payeeText, symbol: "person.crop.circle")
                ReviewSummaryRow(title: "Category", value: review.categoryText, symbol: "tag")
                ReviewSummaryRow(title: "Transaction", value: review.transactionTypeText, symbol: "arrow.left.arrow.right")
            }
            .actualistReviewCard(padding: 12)
            ReviewSheetNotice(
                message: "Saving replaces this transaction with a one-time schedule that posts automatically.",
                symbol: "exclamationmark.triangle.fill",
                tone: .warning,
                padding: 12
            )
            ReviewSheetFootnote("Once your changes sync, this device adds the transaction when it is due. Until they sync, the schedule will not post.")
        }
        .reviewSheetBottomBar {
            ReviewSheetSecondaryButton { close() }
            .accessibilityIdentifier("transaction-schedule-conversion-cancel")
            ReviewSheetPrimaryButton {
                coordinator.confirm(repository: repository, onCommitted: onCommitted)
            } label: {
                Label("Convert Transaction", systemImage: "calendar.badge.plus")
            }
            .disabled(coordinator.state.isBusy)
            .accessibilityIdentifier("transaction-schedule-conversion-confirm")
        }
    }

    private var progressContent: some View {
        ReviewSheetContent {
            ReviewSheetHeader(title: "Creating Schedule")
            ReviewSheetNotice(
                message: "Replacing this transaction with a schedule…",
                symbol: "arrow.triangle.2.circlepath"
            )
            ProgressView().frame(maxWidth: .infinity)
        }
    }

    private func failure(_ message: String) -> some View {
        ReviewSheetFailure(
            title: "Transaction Not Converted",
            message: message,
            footnote: "No schedule was created. Check the transaction, then try again.",
            onClose: close
        )
    }

    private func close() {
        guard !coordinator.state.isSubmitting else { return }
        _ = coordinator.cancel()
        dismiss()
    }
}
