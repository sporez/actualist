import Charts
import SwiftUI

struct AccountsPage: View {
    @Environment(\.watchPalette) private var palette
    let budget: WatchBudget

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                if let netWorth = budget.netWorth { hero(netWorth) }
                section("On Budget", budget.accounts.filter { !$0.isOffBudget })
                section("Off Budget", budget.accounts.filter(\.isOffBudget))
                UpdatedFooter()
            }
            .padding(.horizontal, 2)
        }
    }

    private func hero(_ netWorth: WatchNetWorth) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Net Worth")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(palette.secondaryText)
            Text(netWorth.balance.text)
                .font(.watchAmount(.title2))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .privacySensitive()
            Text("\(netWorth.change.text) in \(netWorth.period)")
                .font(.caption2.weight(.medium))
                .foregroundStyle(netWorth.change.tone == .negative ? palette.danger : palette.positive)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .privacySensitive()
            Sparkline(points: netWorth.points, color: palette.positive)
                .frame(height: 46)
                .padding(.top, 4)
        }
        .padding(.horizontal, 4)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func section(_ title: String, _ accounts: [WatchAccount]) -> some View {
        if !accounts.isEmpty {
            WatchSectionTitle(title: title)
                .padding(.top, 6)
            ForEach(accounts) { account in
                WatchCard {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(account.name)
                            .font(.body.weight(.medium))
                            .lineLimit(2)
                            .minimumScaleFactor(0.8)
                        Spacer(minLength: 2)
                        Text(account.balance?.text ?? "–")
                            .font(.watchAmount(.footnote))
                            .foregroundStyle(account.balance?.tone == .negative ? palette.danger : palette.primaryText)
                            .lineLimit(1)
                            .layoutPriority(1)
                            .privacySensitive()
                    }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

private struct Sparkline: View {
    let points: [Double]
    let color: Color

    var body: some View {
        let low = points.min() ?? 0
        let high = points.max() ?? 0
        let span = max(high - low, 1)
        Chart(Array(points.enumerated()), id: \.offset) { index, value in
            AreaMark(x: .value("Month", index), yStart: .value("Low", low - span * 0.35), yEnd: .value("Balance", value))
                .interpolationMethod(.monotone)
                .foregroundStyle(LinearGradient(colors: [color.opacity(0.4), color.opacity(0)], startPoint: .top, endPoint: .bottom))
            LineMark(x: .value("Month", index), y: .value("Balance", value))
                .interpolationMethod(.monotone)
                .foregroundStyle(color)
                .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round))
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartXScale(domain: 0...max(points.count - 1, 1))
        .chartYScale(domain: (low - span * 0.35)...(high + span * 0.12))
        .privacySensitive()
        .accessibilityHidden(true)
    }
}
