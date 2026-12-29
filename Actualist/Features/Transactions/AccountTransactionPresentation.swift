import SwiftUI

struct TransactionEditorPresentation: Identifiable, Hashable {
    let id: String
    let transaction: ActualTransaction?
    let payeeName: String?
    let categoryName: String?
    /// What `categoryName` stands for, so the editor never infers a built-in
    /// category from text a user category can share.
    let categoryKind: TransactionCategoryKind?

    static var create: TransactionEditorPresentation {
        TransactionEditorPresentation(
            id: "create",
            transaction: nil,
            payeeName: nil,
            categoryName: nil,
            categoryKind: nil
        )
    }

    /// The editor resolves payee and category names from their IDs when it loads.
    static func edit(_ transaction: ActualTransaction) -> TransactionEditorPresentation {
        TransactionEditorPresentation(
            id: "edit-\(transaction.rowID)",
            transaction: transaction,
            payeeName: nil,
            categoryName: nil,
            categoryKind: nil
        )
    }

    static func edit(
        _ transaction: ActualTransaction,
        payeeName: String,
        categoryName: String,
        categoryKind: TransactionCategoryKind? = nil
    ) -> TransactionEditorPresentation {
        TransactionEditorPresentation(
            id: "edit-\(transaction.rowID)",
            transaction: transaction,
            payeeName: payeeName,
            categoryName: categoryName,
            categoryKind: categoryKind
        )
    }
}

struct TransactionDeletePresentation: Identifiable, Hashable, Sendable {
    let transaction: ActualTransaction
    let payeeName: String
    let confirmationTitle: String
    let actionTitle: String
    let message: String
    let reconciliationAuthorization: ReconciledTransactionMutationAuthorization?
    var context: TransactionSelectionContext?

    var id: String {
        transaction.rowID
    }
}

struct TransactionDateGroup: Hashable {
    let date: String
    let title: String
    let transactions: [ActualTransaction]
}

extension ActualTransaction {
    var rowID: String {
        id ?? "\(date)-\(account)-\(amount ?? 0)-\(importedPayee ?? "")"
    }
}

enum TransactionAmountPresentation {
    static func shouldHighlightAsIncome(amount: Int?, preferenceEnabled: Bool) -> Bool {
        preferenceEnabled && (amount ?? 0) > 0
    }
}

struct TransactionRow: View {
    @Environment(\.actualistDensity) private var density
    @Environment(\.budgetCurrency) private var currency

    let transaction: ActualTransaction
    let semantics: TransactionRowSemantics
    let accountName: String?
    let isPrivacyModeEnabled: Bool
    let highlightsIncomeAmounts: Bool
    let isNew: Bool
    let showsBottomSeparator: Bool
    let runningBalanceText: String?
    let runningBalanceTone: AmountTone?

    init(
        transaction: ActualTransaction,
        semantics: TransactionRowSemantics,
        accountName: String? = nil,
        isPrivacyModeEnabled: Bool = false,
        highlightsIncomeAmounts: Bool = false,
        isNew: Bool = false,
        showsBottomSeparator: Bool = true,
        runningBalanceText: String? = nil,
        runningBalanceTone: AmountTone? = nil
    ) {
        self.transaction = transaction
        self.semantics = semantics
        self.accountName = accountName
        self.isPrivacyModeEnabled = isPrivacyModeEnabled
        self.highlightsIncomeAmounts = highlightsIncomeAmounts
        self.isNew = isNew
        self.showsBottomSeparator = showsBottomSeparator
        self.runningBalanceText = runningBalanceText
        self.runningBalanceTone = runningBalanceTone
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if let transferDirection = semantics.transferDirection {
                        Image(systemName: transferDirection == .inflow ? "arrow.left" : "arrow.right")
                            .actualistScaledSymbol(size: 11, weight: .bold, relativeTo: .body)
                            .foregroundStyle(ActualistTheme.secondaryText)
                            .accessibilityLabel(transferDirection == .inflow ? "Transfer in" : "Transfer out")
                    }

                    Text(semantics.payeeText)
                        .font(ActualistTypography.rowTitle(for: density))
                        .foregroundStyle(
                            semantics.isPlaceholderPayee
                                ? ActualistTheme.secondaryText
                                : ActualistTheme.primaryText
                        )
                        .italic(semantics.isPlaceholderPayee)
                        .lineLimit(2)
                        .minimumScaleFactor(0.9)
                }

                categoryBadges

                if let notes = semantics.notes {
                    Text(notes)
                        .font(ActualistTypography.rowBadge(for: density))
                        .foregroundStyle(ActualistTheme.secondaryText)
                        .lineLimit(1)
                        .minimumScaleFactor(0.86)
                }

                if let displayedCents = semantics.errorDisplayedCents {
                    Text(SplitRemainingPresentation.statusText(displayedCents: shownRemainder(displayedCents), currency: currency))
                        .font(ActualistTypography.rowBadge(for: density))
                        .foregroundStyle(ActualistTheme.warning)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(alignment: .center, spacing: 7) {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(amountText)
                        .font(ActualistTypography.transactionAmount(for: density))
                        .foregroundStyle(amountColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)

                    runningBalanceLine
                }

                statusIcon
            }
            // The amount takes its own width first; the payee and badges get
            // the rest of the row.
            .layoutPriority(1)
        }
        .padding(.horizontal, density.rowHorizontalPadding)
        .padding(.vertical, density.transactionRowVerticalPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(isNew ? ActualistTheme.elevatedSurface : Color.clear)
        .contentShape(Rectangle())
        .overlay(alignment: .leading) {
            if isNew {
                Rectangle()
                    .fill(ActualistTheme.accent.opacity(0.7))
                    .frame(width: 3)
            }
        }
        .overlay(alignment: .bottom) {
            if showsBottomSeparator {
                Rectangle()
                    .fill(ActualistTheme.separator)
                    .frame(height: 1)
            }
        }
    }

    @ViewBuilder
    private var runningBalanceLine: some View {
        if let runningBalanceText {
            Text(runningBalanceText)
                .font(ActualistTypography.transactionRunningBalance(for: density))
                .monospacedDigit()
                .foregroundStyle(runningBalanceColor)
                .lineLimit(1)
                .minimumScaleFactor(0.78)
                .accessibilityLabel("Balance \(runningBalanceText)")
                .accessibilityIdentifier("transaction-running-balance-\(transaction.id ?? transaction.rowID)")
        }
    }

    /// The same tokens as the amount above it, so the two always match.
    private var runningBalanceColor: Color {
        switch runningBalanceTone {
        case .positive: ActualistTheme.incomeTransactionAmount
        case .negative: ActualistTheme.danger
        case .zero, .caution, nil: ActualistTheme.secondaryText
        }
    }

    /// One line when both badges fit; otherwise the account badge moves under
    /// the category so neither long name is cut short by the other.
    private var categoryBadges: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 6) {
                splitCategoryBadge
                accountName.map(accountBadge)
            }

            VStack(alignment: .leading, spacing: 4) {
                splitCategoryBadge
                accountName.map(accountBadge)
            }
        }
    }

    private var splitCategoryBadge: some View {
        HStack(spacing: 6) {
            if semantics.isSplitFamily {
                Image(systemName: "square.split.1x2.fill")
                    .actualistScaledSymbol(size: 11, weight: .semibold, relativeTo: .caption)
                    .foregroundStyle(ActualistTheme.secondaryText)
                    .accessibilityLabel("Split")
            }

            categoryBadge(semantics.categoryText)
        }
    }

    private func categoryBadge(_ name: String) -> some View {
        let parts = name.actualistCategoryNameParts
        return HStack(spacing: 6) {
            if let emoji = parts.emoji {
                Text(verbatim: emoji)
                    .font(.actualistEmoji(size: 14))
                    .frame(width: 16, height: 16)
                    .accessibilityHidden(true)
            }

            Text(parts.name)
                .font(ActualistTypography.rowBadge(for: density))
                .foregroundStyle(ActualistTheme.primaryText)
                .italic(semantics.categoryKind != .named)
                .lineLimit(1)
                .minimumScaleFactor(0.86)
        }
            .padding(.horizontal, parts.emoji == nil ? 10 : 9)
            .padding(.vertical, 5)
            .background(ActualistTheme.control, in: Capsule())
    }

    private func accountBadge(_ name: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "building.columns.fill")
                .actualistScaledSymbol(size: 11, weight: .semibold, relativeTo: .caption)
                .foregroundStyle(ActualistTheme.secondaryText)
                .accessibilityHidden(true)

            Text(name)
                .font(ActualistTypography.rowBadge(for: density))
                .foregroundStyle(ActualistTheme.primaryText)
                .lineLimit(1)
                .minimumScaleFactor(0.82)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            isNew ? ActualistTheme.control : ActualistTheme.elevatedSurface,
            in: Capsule()
        )
    }

    // Fixed: the icon sits beside the fixed-size amount (see `transactionAmount`).
    @ViewBuilder
    private var statusIcon: some View {
        switch semantics.status {
        case .reconciled:
            Image(systemName: "lock.fill")
                .font(.system(size: density.transactionClearedIconSize, weight: .bold))
                .foregroundStyle(ActualistTheme.incomeTransactionAmount)
                .accessibilityLabel("Reconciled")
        case .cleared:
            Image(systemName: "c.circle.fill")
                .font(.system(size: density.transactionClearedIconSize, weight: .bold))
                .foregroundStyle(ActualistTheme.incomeTransactionAmount)
                .accessibilityLabel("Cleared")
        case .uncleared:
            Image(systemName: "c.circle.fill")
                .font(.system(size: density.transactionClearedIconSize, weight: .bold))
                .foregroundStyle(ActualistTheme.incomeTransactionAmount)
                .opacity(0)
                .accessibilityHidden(true)
        }
    }

    private var amountText: String {
        PrivacyDisplay.text(
            transaction.amount,
            enabled: isPrivacyModeEnabled,
            seed: "transaction-amount-\(transaction.rowID)",
            currency: currency,
            maximumDollars: 275
        )
    }

    /// Sample Values keeps the direction, left or over, and hides the amount.
    private func shownRemainder(_ displayedCents: Int) -> Int {
        guard isPrivacyModeEnabled else { return displayedCents }
        return PrivacyDisplay.amount(
            displayedCents,
            seed: "split-remainder-\(transaction.rowID)",
            currency: currency,
            maximumDollars: 275
        )
    }

    private var amountColor: Color {
        TransactionAmountPresentation.shouldHighlightAsIncome(
            amount: transaction.amount,
            preferenceEnabled: highlightsIncomeAmounts
        ) ? ActualistTheme.incomeTransactionAmount : ActualistTheme.primaryText
    }

}
