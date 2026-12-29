import SwiftUI

struct AccountTransactionFeedRows: View {
    @Environment(\.actualistDensity) private var density
    @Environment(\.budgetCurrency) private var currency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let groups: AccountTransactionFeedGroups
    let scope: TransactionFeedScope
    let isSelectionMode: Bool
    let selectedIdentities: Set<TransactionSelectionIdentity>
    let selectionFailureMessage: String?
    let isPrivacyModeEnabled: Bool
    let highlightsIncomeAmounts: Bool
    let deletingTransactionID: String?
    @Binding var deletePresentation: TransactionDeletePresentation?
    let clearedSwipe: TransactionClearedSwipeCoordinator
    let onVisibilityChange: (String, Bool) -> Void
    let onCenter: (String) -> Void
    let onOpenTransaction: (ActualTransaction) -> Void
    let onToggleSelection: (ActualTransaction) -> Void
    let onConvertToSchedule: (TransactionScheduleConversionEntryPoint) -> Void
    let onRequestDelete: (ActualTransaction) -> Void
    let onConfirmDelete: (TransactionDeletePresentation) -> Void
    let onToggleCleared: (ActualTransaction) -> Void
    let onConfirmUnlock: (TransactionClearedSwipeCoordinator.UnlockRequest) -> Void

    /// Matches the 16 point inset of the feed's other sections.
    static let cardMargin: CGFloat = 16

    var body: some View {
        if let selectionFailureMessage {
            Text(selectionFailureMessage)
                .font(ActualistTypography.rowTitle(for: density))
                .foregroundStyle(ActualistTheme.danger)
                .padding(.horizontal, 16)
                .plainListRow()
        }

        ForEach(groups.values) { group in
            AccountTransactionGroupHeading(title: group.title)
                .plainListRow()

            ForEach(Array(group.rows.enumerated()), id: \.element.id) { index, row in
                let position = GroupedRowPosition(index: index, count: group.rows.count)
                transactionButton(for: row, showsBottomSeparator: position.showsSeparator)
                    // A new row paints its own highlight, which must not pass the corners.
                    .clipShape(position.shape)
                    .onGeometryChange(for: Bool.self) { geometry in
                        guard scope == .spending, let viewport = geometry.bounds(of: .scrollView) else { return false }
                        return (0..<geometry.size.height).contains(viewport.midY)
                    } action: { centered in
                        if centered { onCenter(row.id) }
                    }
                    .onScrollVisibilityChange(threshold: 0.5) { visible in
                        if scope == .spending, let id = row.transaction.id {
                            onVisibilityChange(id, visible)
                        }
                    }
                    .onDisappear {
                        if scope == .spending, let id = row.transaction.id {
                            onVisibilityChange(id, false)
                        }
                    }
                    .listRowInsets(EdgeInsets(top: 0, leading: Self.cardMargin, bottom: 0, trailing: Self.cardMargin))
                    .listRowSeparator(.hidden)
                    .listRowBackground(
                        position.shape
                            .fill(ActualistTheme.surface)
                            .padding(.horizontal, Self.cardMargin)
                    )
            }
        }
    }

    @ViewBuilder
    private func transactionButton(
        for row: AccountTransactionRowPresentation,
        showsBottomSeparator: Bool
    ) -> some View {
        let identity = row.selectionIdentity
        let isSelected = identity.map(selectedIdentities.contains) ?? false
        let isUnselectable = isSelectionMode && identity == nil
        // Selection mode changes only modifier values, never the view's structure, so a row
        // keeps its identity and its selection circle can slide in instead of the row being replaced.
        let button = baseTransactionButton(
            for: row,
            showsBottomSeparator: showsBottomSeparator,
            identity: identity,
            isSelected: isSelected
        )
        .accessibilityIdentifier(
            "transaction-selection-\(identity?.transactionID ?? "")",
            isEnabled: isSelectionMode && identity != nil
        )
        .accessibilityAddTraits(isSelectionMode && isSelected ? .isSelected : [])
        .accessibilityLabel("Selection unavailable", isEnabled: isUnselectable)
        .accessibilityHint("This transaction cannot be selected.", isEnabled: isUnselectable)
        .animation(reduceMotion ? nil : .smooth(duration: 0.2), value: isSelectionMode)

        if let share = TransactionShareContent(row: row, currency: currency) {
            TransactionShareHost(share: share) { present in
                button
                    .contextMenu {
                        if !isSelectionMode {
                            Button(action: present) {
                                Label("Share", systemImage: "square.and.arrow.up")
                            }
                            .accessibilityIdentifier("transaction-share-\(share.id)")
                            scheduleConversionButton(for: row)
                        }
                    }
            }
        } else {
            button
                .contextMenu {
                    if !isSelectionMode { scheduleConversionButton(for: row) }
                }
        }
    }

    @ViewBuilder
    private func scheduleConversionButton(for row: AccountTransactionRowPresentation) -> some View {
        if let entryPoint = row.scheduleConversionEntryPoint {
            Button {
                onConvertToSchedule(entryPoint)
            } label: {
                Label("Convert to Schedule…", systemImage: "calendar.badge.plus")
            }
            .accessibilityIdentifier("transaction-convert-to-schedule-\(entryPoint.transactionID)")
        }
    }

    private func baseTransactionButton(
        for row: AccountTransactionRowPresentation,
        showsBottomSeparator: Bool,
        identity: TransactionSelectionIdentity?,
        isSelected: Bool
    ) -> some View {
        Button {
            if isSelectionMode {
                onToggleSelection(row.transaction)
            } else {
                onOpenTransaction(row.transaction)
            }
        } label: {
            HStack(spacing: 10) {
                if isSelectionMode {
                    Image(systemName: selectionSymbol(identity: identity, isSelected: isSelected))
                        .font(.title3.weight(.medium))
                        .foregroundStyle(selectionColor(identity: identity, isSelected: isSelected))
                        .frame(width: 26)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                        .accessibilityHidden(true)
                }

                TransactionRow(
                    row: row,
                    isPrivacyModeEnabled: isPrivacyModeEnabled,
                    highlightsIncomeAmounts: highlightsIncomeAmounts,
                    showsBottomSeparator: showsBottomSeparator
                )
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("transaction-row-\(row.transaction.id ?? row.id)")
        #if DEBUG && targetEnvironment(simulator)
        .accessibilityValue("New", isEnabled: row.isNew && NotificationReviewFixture.requested)
        #endif
        .disabled(isSelectionMode && identity == nil || deletingTransactionID == row.transaction.rowID)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if !isSelectionMode {
                Button {
                    onRequestDelete(row.transaction)
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .tint(ActualistTheme.danger)
                .disabled(row.transaction.id == nil || deletingTransactionID != nil)
            }
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if !isSelectionMode, TransactionClearedSwipeAction.isAvailable(for: row.transaction) {
                let action = TransactionClearedSwipeAction(status: row.semantics.status)
                Button {
                    onToggleCleared(row.transaction)
                } label: {
                    Label(action.title, systemImage: action.systemImage)
                }
                .tint(clearedSwipeTint(action))
                .disabled(clearedSwipe.pendingTransactionID != nil)
            }
        }
        .confirmationDialog(
            clearedSwipe.unlockRequest?.presentation.title ?? "Unlock Reconciled Transaction?",
            isPresented: Bindable(clearedSwipe).unlockRequest.isPresented(matching: row.id),
            titleVisibility: .visible,
            presenting: clearedSwipe.unlockRequest
        ) { request in
            Button(request.presentation.confirmationTitle) {
                onConfirmUnlock(request)
            }

            Button("Cancel", role: .cancel) {}
        } message: { request in
            Text(request.presentation.message)
        }
        .confirmationDialog(
            deletePresentation?.confirmationTitle ?? "Delete Transaction?",
            isPresented: $deletePresentation.isPresented(matching: row.id),
            titleVisibility: .visible,
            presenting: deletePresentation
        ) { review in
            Button(review.actionTitle, role: .destructive) {
                onConfirmDelete(review)
            }

            Button("Cancel", role: .cancel) {}
        } message: { review in
            Text(review.message)
        }
    }

    private func clearedSwipeTint(_ action: TransactionClearedSwipeAction) -> Color {
        switch action {
        case .clear: ActualistTheme.incomeTransactionAmount
        case .unclear: ActualistTheme.neutral
        case .unlock: ActualistTheme.warning
        }
    }

    private func selectionSymbol(identity: TransactionSelectionIdentity?, isSelected: Bool) -> String {
        guard identity != nil else { return "exclamationmark.circle" }
        return isSelected ? "checkmark.circle.fill" : "circle"
    }

    private func selectionColor(identity: TransactionSelectionIdentity?, isSelected: Bool) -> Color {
        guard identity != nil else { return ActualistTheme.warning }
        return isSelected ? ActualistTheme.positive : ActualistTheme.secondaryText
    }
}

/// The date above a day's card, in the feed and in its Full Page screenshot.
struct AccountTransactionGroupHeading: View {
    @Environment(\.actualistDensity) private var density
    let title: String

    var body: some View {
        Text(title)
            .font(ActualistTypography.sectionTitle(for: density))
            .foregroundStyle(ActualistTheme.primaryText)
            .textCase(nil)
            .padding(.top, 16)
            .padding(.bottom, 8)
            .padding(.horizontal, AccountTransactionFeedRows.cardMargin + density.rowHorizontalPadding)
    }
}

extension TransactionRow {
    /// A feed row as projected, in the feed and in its Full Page screenshot.
    init(
        row: AccountTransactionRowPresentation,
        isPrivacyModeEnabled: Bool,
        highlightsIncomeAmounts: Bool,
        showsBottomSeparator: Bool
    ) {
        self.init(
            transaction: row.transaction,
            semantics: row.semantics,
            accountName: row.accountName,
            isPrivacyModeEnabled: isPrivacyModeEnabled,
            highlightsIncomeAmounts: highlightsIncomeAmounts,
            isNew: row.isNew,
            showsBottomSeparator: showsBottomSeparator,
            runningBalanceText: row.runningBalanceText,
            runningBalanceTone: row.runningBalanceTone
        )
    }
}

/// SwiftUI compares a view's stored properties on every parent update. Passed
/// as a plain array, the feed was deep-compared row by row before the always
/// unequal closures forced a re-render anyway, which stalled tab switches and
/// pull-to-refresh. A reference compares by identity instead.
final class AccountTransactionFeedGroups {
    let values: [AccountTransactionDateGroupPresentation]

    init(_ values: [AccountTransactionDateGroupPresentation]) {
        self.values = values
    }
}
