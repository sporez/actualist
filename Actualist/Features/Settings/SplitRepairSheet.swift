import SwiftUI

/// Settings → Budget & Data → Split Transactions and Transfers: Actual's repair
/// tool for inconsistent splits and transfers. Actual runs it from a button;
/// the sheet adds the explicit Repair action and shows the result below it.
struct SplitRepairSheet: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss

    let viewModel: SplitRepairViewModel

    /// Actual's "What this repairs" list, in its order.
    private static let repairs = [
        "Ensures that deleted split transactions are fully deleted. In previous versions of the app, certain split transactions may appear deleted but not all of them are actually deleted. This causes the transactions list to look correct, but certain balances may be incorrect when filtering.",
        "Sync the payee and cleared flag of a split transaction to the main or \"parent\" transaction, if appropriate. The payee will only be set if it currently doesn't have one.",
        "Checks that the sum of all child transactions adds up to the total amount. If not, these will be flagged below to allow you to easily locate and fix the amounts.",
        "Checks for any non-split transactions with erroneous split errors and removes the errors if found.",
        "Check if you have any budget transfers that erroneously contain a category, and remove the category.",
        "Checks for any parent transactions with a category and removes the category if found.",
    ]

    var body: some View {
        OverflowExpandingReviewSheet {
            sheet
        }
        .appSwitcherPrivacyAwareDragIndicator()
        .presentationBackground(ActualistTheme.background)
        .appSwitcherPrivacyProtected(using: appState)
    }

    private var sheet: some View {
        ReviewSheetContent {
            ReviewSheetHeader(title: "Split Transactions and Transfers")
            Text("If you are experiencing bugs relating to split transactions or transfers, this tool may fix them. Some examples of bugs include seeing blank payees on splits or incorrect account balances. This tool does six things:")
                .font(.subheadline)
                .foregroundStyle(ActualistTheme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            DisclosureGroup("What this repairs") {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Self.repairs, id: \.self) { repair in
                        Text(repair)
                            .font(.footnote)
                            .foregroundStyle(ActualistTheme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.top, 8)
            }
            .actualistReviewCard()
            result
        }
        .scrollIndicators(.hidden)
        .reviewSheetBottomBar {
            ReviewSheetSecondaryButton(title: "Close") { dismiss() }
            ReviewSheetPrimaryButton {
                guard let budgetID = appState.settings.selectedBudgetID else { return }
                Task {
                    await viewModel.repair(
                        budgetID: budgetID,
                        repository: appState.localFirstStore.transactionCommands
                    )
                }
            } label: {
                if viewModel.isRunning {
                    ProgressView().controlSize(.small)
                } else {
                    Text("Repair Transactions")
                }
            }
            .disabled(viewModel.isRunning || appState.settings.selectedBudgetID == nil)
            .accessibilityIdentifier("split-repair-run")
        }
        .onAppear { viewModel.prepare() }
    }

    @ViewBuilder
    private var result: some View {
        switch viewModel.state {
        case .idle, .running:
            EmptyView()
        case let .finished(summary):
            ReviewSheetNotice(
                message: summary.message,
                symbol: summary.hasMismatchedSplits ? "exclamationmark.triangle.fill" : "checkmark.circle.fill",
                tone: summary.hasMismatchedSplits ? .danger : .secondary
            )
            .accessibilityIdentifier("split-repair-result")
        case let .failed(message):
            ReviewSheetNotice(message: message, symbol: "xmark.circle.fill", tone: .danger)
                .accessibilityIdentifier("split-repair-result")
        }
    }
}
