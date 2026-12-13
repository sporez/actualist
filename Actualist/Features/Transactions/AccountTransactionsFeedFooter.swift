import SwiftUI

/// The row under a transaction feed. During a search it shows the search's
/// progress, error, empty result or end; otherwise it loads older
/// transactions, starting as soon as it appears.
struct AccountTransactionsFeedFooter: View {
    enum Mode: Equatable {
        case search(isLoading: Bool, errorMessage: String?)
        case browse
    }

    @Environment(\.actualistDensity) private var density
    let mode: Mode
    let statusFilter: TransactionStatusFilter
    let hasStructuredConditions: Bool
    let transactionCount: Int
    let reachedEnd: Bool
    let hasLoadedSnapshot: Bool
    let isLoadingOlder: Bool
    let onRetrySearch: () -> Void
    let onLoadOlder: () -> Void

    var body: some View {
        switch mode {
        case .search(let isLoading, let errorMessage):
            searchFooter(isLoading: isLoading, errorMessage: errorMessage)
        case .browse:
            olderTransactionsFooter
        }
    }

    private func searchFooter(isLoading: Bool, errorMessage: String?) -> some View {
        Group {
            if isLoading {
                ProgressView(statusFilter.searchingMessage)
                    .font(ActualistTypography.rowBadge(for: density))
            } else if let errorMessage {
                VStack(spacing: 8) {
                    Text(errorMessage)
                        .font(ActualistTypography.rowTitle(for: density))
                        .foregroundStyle(ActualistTheme.danger)
                    Button("Retry Search", action: onRetrySearch)
                        .font(ActualistTypography.control(for: density))
                    if transactionCount > 0, !reachedEnd {
                        loadOlderButton
                    }
                }
            } else if transactionCount == 0 {
                Text(statusFilter == .all
                     ? "No matching transactions"
                     : "No matching \(statusFilter.title.lowercased()) transactions")
                    .font(ActualistTypography.rowBadge(for: density))
                    .foregroundStyle(ActualistTheme.secondaryText)
            } else if !reachedEnd {
                loadOlderButton
            } else {
                Text("Beginning of history")
                    .font(ActualistTypography.rowBadge(for: density))
                    .foregroundStyle(ActualistTheme.secondaryText)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .padding(.horizontal, 16)
        .plainListRow()
    }

    private var loadOlderButton: some View {
        Button(action: onLoadOlder) {
            if isLoadingOlder {
                ProgressView("Loading older transactions")
            } else {
                Label("Load older transactions", systemImage: "clock.arrow.circlepath")
            }
        }
        .font(ActualistTypography.control(for: density))
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var olderTransactionsFooter: some View {
        if hasLoadedSnapshot {
            Group {
                if transactionCount == 0 {
                    Text(hasStructuredConditions ? "No matching transactions" : statusFilter.emptyMessage)
                        .font(ActualistTypography.rowBadge(for: density))
                        .foregroundStyle(ActualistTheme.secondaryText)
                } else if reachedEnd {
                    Text(statusFilter == .all
                         ? "Beginning of history"
                         : "End of \(statusFilter.title.lowercased()) transactions")
                        .font(ActualistTypography.rowBadge(for: density))
                        .foregroundStyle(ActualistTheme.secondaryText)
                } else if isLoadingOlder {
                    ProgressView("Loading older transactions")
                        .font(ActualistTypography.rowBadge(for: density))
                } else {
                    Button(action: onLoadOlder) {
                        Label("Load older transactions", systemImage: "clock.arrow.circlepath")
                            .font(ActualistTypography.control(for: density))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(ActualistTheme.secondaryText)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .padding(.horizontal, 16)
            .plainListRow()
            .onAppear(perform: onLoadOlder)
        }
    }
}
