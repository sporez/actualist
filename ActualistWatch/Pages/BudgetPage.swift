import SwiftUI

struct BudgetPage: View {
    @Environment(\.watchPalette) private var palette
    let budget: WatchBudget

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 6) {
                if budget.categoryGroups.isEmpty {
                    ContentUnavailableView("No Categories", systemImage: "tray")
                }
                AttentionLine(overview: budget.overview)
                ForEach(budget.categoryGroups) { group in
                    WatchSectionTitle(title: group.name)
                        .padding(.top, group.id == budget.categoryGroups.first?.id ? 0 : 6)
                    ForEach(group.categories) { category in
                        NavigationLink(value: WatchRoute.category(id: category.id)) {
                            CategoryRow(category: category)
                        }
                        .buttonStyle(.plain)
                    }
                }
                UpdatedFooter()
            }
            .padding(.horizontal, 2)
        }
    }
}

/// The phone's overspent and uncategorized counts. Shows nothing when both are zero.
private struct AttentionLine: View {
    @Environment(\.watchPalette) private var palette
    let overview: WatchOverview

    var body: some View {
        if overview.overspentCount > 0 || overview.uncategorizedCount > 0 {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { counts }
                VStack(alignment: .leading, spacing: 0) { counts }
            }
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
            .padding(.bottom, 2)
        }
    }

    @ViewBuilder private var counts: some View {
        if overview.overspentCount > 0 { count(overview.overspentCount, "overspent", palette.danger) }
        if overview.uncategorizedCount > 0 { count(overview.uncategorizedCount, "uncategorized", palette.warning) }
    }

    private func count(_ value: Int, _ title: String, _ color: Color) -> some View {
        Text("\(Text("\(value)").font(.system(.footnote, design: .rounded, weight: .heavy)).foregroundStyle(color)) \(title)")
    }
}

private struct CategoryRow: View {
    let category: WatchCategory

    var body: some View {
        WatchCard {
            VStack(spacing: 7) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        name.lineLimit(1)
                        Spacer(minLength: 2)
                        AmountPill(amount: category.available)
                    }
                    // A long name keeps its words whole on lines of its own.
                    VStack(alignment: .leading, spacing: 4) {
                        name.lineLimit(2)
                        AmountPill(amount: category.available)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let fraction = category.spentFraction {
                    ShareBar(fraction: fraction)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var name: some View {
        Text(category.name).font(.body.weight(.medium))
    }
}

struct CategoryDetailView: View {
    @Environment(WatchClient.self) private var client
    @Environment(WatchNavigation.self) private var navigation
    @Environment(\.watchPalette) private var palette
    let categoryID: String

    var body: some View {
        let category = client.state?.budget?.categoryGroups.lazy.flatMap(\.categories).first { $0.id == categoryID }
        ScrollView {
            if let category {
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(category.available.tone == .negative ? "Overspent" : "Available")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(palette.secondaryText)
                        Text(category.available.text)
                            .font(.watchAmount(.title2))
                            .foregroundStyle(category.available.tone == .zero ? palette.primaryText : palette.fill(category.available.tone))
                            .lineLimit(1)
                            .minimumScaleFactor(0.5)
                            .privacySensitive()
                    }
                    if let fraction = category.spentFraction {
                        ShareBar(fraction: fraction)
                    }
                    Text("Spent \(category.spent.text) of \(category.total.text)")
                        .font(.footnote)
                        .foregroundStyle(palette.secondaryText)
                        .privacySensitive()
                    if client.state?.budget?.entry != nil {
                        Button {
                            navigation.log = .init(categoryID: category.id)
                        } label: {
                            Label("Log Expense", systemImage: "plus").frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glassProminent)
                        .tint(palette.positive)
                        .foregroundStyle(palette.positiveForeground)
                    }
                }
                .padding(.horizontal, 6)
            } else {
                ContentUnavailableView("Category Not Found", systemImage: "questionmark.folder")
            }
        }
        .navigationTitle(category?.name ?? "Category")
        .containerBackground(for: .navigation) { WatchBackdrop() }
    }
}
