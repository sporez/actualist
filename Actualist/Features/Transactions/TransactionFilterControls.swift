import SwiftUI

struct TransactionStatusFilterMenu: View {
    let selection: TransactionStatusFilter
    let onMoreFilters: () -> Void
    let onSavedFilters: () -> Void
    let onSelect: (TransactionStatusFilter) -> Void

    var body: some View {
        Menu {
            TransactionStatusFilterOptions(
                filters: TransactionStatusFilter.allCases,
                selection: selection,
                onSelect: onSelect
            )
            Divider()
            Button("More Filters…", systemImage: "slider.horizontal.3", action: onMoreFilters)
                .accessibilityIdentifier("transaction-more-filters")
            Button("Saved Filters…", systemImage: "bookmark", action: onSavedFilters)
                .accessibilityIdentifier("transaction-saved-filters")
        } label: {
            Label("Filter Transactions", systemImage: "line.3.horizontal.decrease")
        }
        .accessibilityLabel("Filter Transactions")
    }
}

private struct TransactionStatusFilterOptions: View {
    let filters: [TransactionStatusFilter]
    let selection: TransactionStatusFilter
    let onSelect: (TransactionStatusFilter) -> Void

    var body: some View {
        ForEach(filters, id: \.self) { filter in
            Button {
                onSelect(filter)
            } label: {
                if selection == filter {
                    Label(filter.title, systemImage: "checkmark")
                } else {
                    Text(filter.title)
                }
            }
            .accessibilityAddTraits(selection == filter ? .isSelected : [])
        }
    }
}

struct TransactionStatusFilterIndicator: View {
    let selection: TransactionStatusFilter
    let onSelect: (TransactionStatusFilter) -> Void

    var body: some View {
        TransactionFilterIndicatorRow(
            clearAccessibilityLabel: "Clear \(selection.title) Filter",
            clearAccessibilityIdentifier: "transaction-filter-clear-status",
            onClear: { onSelect(.all) }
        ) {
            Menu {
                TransactionStatusFilterOptions(
                    filters: TransactionStatusFilter.allCases.filter { $0 != .all },
                    selection: selection,
                    onSelect: onSelect
                )
            } label: {
                TransactionFilterIndicatorLabel(
                    systemImage: "line.3.horizontal.decrease",
                    title: "Filtered: \(selection.title)"
                )
            }
            .menuStyle(.button)
            .accessibilityLabel("Filtered: \(selection.title)")
            .accessibilityHint("Shows other filters")
            .accessibilityIdentifier("transaction-filter-status")
        }
    }
}

struct TransactionStructuredFilterIndicator: View {
    let conditionCount: Int
    /// The saved filter's name; nil for conditions that came from none.
    let savedFilterTitle: String?
    /// Whether the saved filter is the one Spending opens with.
    let isDefaultFilter: Bool
    let onEdit: () -> Void
    let onClear: () -> Void

    private var conditionSummary: String {
        CountedNoun.text(conditionCount, "condition")
    }

    private var systemImage: String {
        guard savedFilterTitle != nil else { return "slider.horizontal.3" }
        return isDefaultFilter ? "star.fill" : "bookmark"
    }

    private var accessibilityTitle: String {
        guard let savedFilterTitle else { return "More Filters" }
        return isDefaultFilter ? "\(savedFilterTitle), default filter" : savedFilterTitle
    }

    var body: some View {
        TransactionFilterIndicatorRow(
            clearAccessibilityLabel: "Clear \(savedFilterTitle ?? "More Filters"), \(conditionSummary)",
            clearAccessibilityIdentifier: "transaction-filter-clear-structured",
            onClear: onClear
        ) {
            Button(action: onEdit) {
                TransactionFilterIndicatorLabel(
                    systemImage: systemImage,
                    title: savedFilterTitle ?? "More Filters: \(conditionCount)"
                )
            }
            .accessibilityLabel("\(accessibilityTitle), \(conditionSummary)")
            .accessibilityHint("Edits the filter conditions")
            .accessibilityIdentifier("transaction-filter-edit-structured")
        }
    }
}

/// An active-filter pill beside its own round clear button. The two stay
/// separate glass buttons, never one nested inside the other.
private struct TransactionFilterIndicatorRow<Pill: View>: View {
    let clearAccessibilityLabel: String
    let clearAccessibilityIdentifier: String
    let onClear: () -> Void
    @ViewBuilder let pill: Pill

    @ScaledMetric(relativeTo: .subheadline) private var clearGlyphSize: CGFloat = 20

    var body: some View {
        HStack(spacing: 8) {
            Spacer(minLength: 0)
            pill
                .buttonStyle(.glass)
            Button(action: onClear) {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(ActualistTheme.primaryText)
                    .frame(width: clearGlyphSize, height: clearGlyphSize)
                    .padding(7)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .accessibilityLabel(clearAccessibilityLabel)
            .accessibilityIdentifier(clearAccessibilityIdentifier)
            Spacer(minLength: 0)
        }
    }
}

private struct TransactionFilterIndicatorLabel: View {
    let systemImage: String
    let title: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: systemImage)
            Text(title)
                .lineLimit(2)
            Image(systemName: "chevron.down")
                .font(.caption.weight(.bold))
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(ActualistTheme.primaryText)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }
}

struct TransactionActiveFilterSections: View {
    let status: TransactionStatusFilter
    let structuredConditionCount: Int
    let savedFilterTitle: String?
    let isDefaultFilter: Bool
    let onSelectStatus: (TransactionStatusFilter) -> Void
    let onEditStructured: () -> Void
    let onClearStructured: () -> Void

    var body: some View {
        Group {
            if status != .all {
                Section {
                    TransactionStatusFilterIndicator(selection: status, onSelect: onSelectStatus)
                        .plainListRow()
                }
            }
            if structuredConditionCount > 0 {
                Section {
                    TransactionStructuredFilterIndicator(
                        conditionCount: structuredConditionCount,
                        savedFilterTitle: savedFilterTitle,
                        isDefaultFilter: isDefaultFilter,
                        onEdit: onEditStructured,
                        onClear: onClearStructured
                    )
                    .plainListRow()
                }
            }
        }
    }
}

extension TransactionStatusFilter {
    var title: String {
        switch self {
        case .all: "All"
        case .uncategorized: "Uncategorized"
        case .uncleared: "Uncleared"
        case .cleared: "Cleared"
        case .reconciled: "Reconciled"
        }
    }

    var emptyMessage: String {
        switch self {
        case .all: "No transactions yet"
        case .uncategorized: "No uncategorized transactions"
        case .uncleared: "No uncleared transactions"
        case .cleared: "No cleared transactions"
        case .reconciled: "No reconciled transactions"
        }
    }

    var loadingMessage: String {
        switch self {
        case .all: "Loading transactions"
        case .uncategorized: "Loading uncategorized transactions"
        case .uncleared: "Loading uncleared transactions"
        case .cleared: "Loading cleared transactions"
        case .reconciled: "Loading reconciled transactions"
        }
    }

    var searchingMessage: String {
        self == .all ? "Searching transactions" : "Searching \(title.lowercased()) transactions"
    }
}
