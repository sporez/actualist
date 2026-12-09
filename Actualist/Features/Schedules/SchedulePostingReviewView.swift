import SwiftUI

struct SchedulePostingReviewView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var coordinator: SchedulePostingCoordinator
    let postingRepository: any SchedulePostingRepositoryProtocol

    var body: some View {
        Group {
            switch coordinator.state {
            case .idle:
                ContentUnavailableView("Schedule", systemImage: "calendar")
            case .loading:
                ProgressView("Preparing Post Review")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .review(let review):
                reviewContent(review)
            case .syncing:
                progressContent(
                    title: "Syncing before post",
                    message: "Syncing your budget before posting the transaction.",
                    symbol: "arrow.triangle.2.circlepath"
                )
            case .submitting:
                progressContent(
                    title: "Posting transaction",
                    message: "Saving the transaction. Keep this open until it finishes.",
                    symbol: "square.and.arrow.down"
                )
            case .postedWithNotice(let message):
                postedWithNotice(message)
            case .failed(let message):
                failure(message)
            }
        }
        .background(ActualistTheme.background)
        .frame(idealWidth: 540)
        .reviewSheetDetents([.large])
        .presentationSizing(.page.fitted(horizontal: true, vertical: false))
        .presentationBackground(ActualistTheme.background)
        .interactiveDismissDisabled(coordinator.state.isSubmitting)
    }

    private func reviewContent(_ review: SchedulePostingReviewContent) -> some View {
        ReviewSheetContent {
            ReviewSheetHeader(
                title: "Post Scheduled Transaction",
                subtitle: review.title
            )
            VStack(spacing: 10) {
                ReviewSummaryRow(title: "Amount", value: review.amountText, symbol: "dollarsign.circle")
                ReviewSummaryRow(title: "Account", value: review.accountText, symbol: "building.columns")
                ReviewSummaryRow(title: "Payee", value: review.payeeText, symbol: "person.crop.circle")
                ReviewSummaryRow(title: "Current status", value: review.statusText, symbol: "clock")
                ReviewSummaryRow(title: "Scheduled date", value: review.scheduledDateText, symbol: "calendar")
            }
            .actualistReviewCard(padding: 12)

            VStack(alignment: .leading, spacing: 8) {
                Text("Transaction date")
                    .font(.headline.weight(.bold))
                Picker("Transaction date", selection: selectedDateBinding) {
                    Text("Scheduled date · \(review.scheduledDateText)")
                        .tag(SchedulePostingDate.scheduled)
                    Text("Post today · \(review.todayDateText)")
                        .tag(SchedulePostingDate.today(dayID: review.todayDayID))
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("schedule-post-date-choice")
            }
            .actualistReviewCard(padding: 12)

            if let notice = review.earlyPostNotice {
                ReviewSheetFootnote(notice, symbol: "info.circle")
                    .accessibilityIdentifier("schedule-post-early-notice")
            }
            if let reason = review.unavailableReason {
                ReviewSheetNotice(message: reason, symbol: "exclamationmark.triangle.fill", tone: .warning, padding: 12)
                    .accessibilityIdentifier("schedule-post-unavailable-reason")
            }
            ReviewSheetFootnote("Your budget syncs first so the payment is not added twice.")
        }
        .accessibilityIdentifier("schedule-post-review")
        .reviewSheetBottomBar {
            ReviewSheetSecondaryButton { close() }
                .accessibilityIdentifier("schedule-post-cancel")
            ReviewSheetPrimaryButton {
                coordinator.confirm(postingRepository: postingRepository)
            } label: {
                Label("Post Transaction", systemImage: "arrow.up.circle")
            }
            .disabled(!review.canSubmit || coordinator.state.isBusy)
            .accessibilityIdentifier("schedule-post-confirm")
        }
    }

    private var selectedDateBinding: Binding<SchedulePostingDate> {
        Binding(
            get: {
                guard case .review(let review) = coordinator.state else { return .scheduled }
                return review.selectedDate
            },
            set: coordinator.selectDate
        )
    }

    private func progressContent(title: String, message: String, symbol: String) -> some View {
        ReviewSheetContent {
            ReviewSheetHeader(title: title)
            ReviewSheetNotice(message: message, symbol: symbol)
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(.top, 8)
        }
        .reviewSheetBottomBar {
            ReviewSheetSecondaryButton(
                title: coordinator.state.isSubmitting ? "Saving…" : "Cancel Sync",
                fillsWidth: true
            ) {
                if coordinator.state.isSubmitting { return }
                _ = coordinator.cancel()
                dismiss()
            }
            .disabled(coordinator.state.isSubmitting)
        }
    }

    private func postedWithNotice(_ message: String) -> some View {
        ReviewSheetContent {
            ReviewSheetHeader(title: "Transaction Posted")
            ReviewSheetNotice(message: message, symbol: "exclamationmark.triangle", tone: .warning)
                .accessibilityIdentifier("schedule-post-skipped-rule-notice")
        }
        .reviewSheetBottomBar {
            ReviewSheetPrimaryButton(action: close) {
                Text("Close")
            }
            .accessibilityIdentifier("schedule-post-notice-close")
        }
    }

    private func failure(_ message: String) -> some View {
        ReviewSheetFailure(
            title: "Transaction Not Posted",
            message: message,
            footnote: "No transaction was posted. Review the latest schedule before trying again.",
            onClose: close
        )
    }

    private func close() {
        guard !coordinator.state.isSubmitting else { return }
        _ = coordinator.cancel()
        dismiss()
    }
}
