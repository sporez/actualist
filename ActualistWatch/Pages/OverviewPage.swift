import SwiftUI

/// The month at a glance: spending as a ring, and what is left to budget.
struct OverviewPage: View {
    @Environment(\.watchPalette) private var palette
    let budget: WatchBudget

    private var overview: WatchOverview { budget.overview }

    var body: some View {
        VStack(spacing: 7) {
            SpendingRing(fraction: overview.spentFraction, month: budget.month) {
                VStack(spacing: 0) {
                    Text("Spent")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(palette.secondaryText)
                    Text(overview.spent.text)
                        .font(.watchAmount(.title3))
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .privacySensitive()
                    if overview.spentFraction != nil {
                        Text("of \(overview.base.text)")
                            .font(.caption2)
                            .foregroundStyle(palette.secondaryText)
                            .lineLimit(1)
                            .minimumScaleFactor(0.6)
                            .privacySensitive()
                    }
                }
                .padding(.horizontal, 16)
            }
            .frame(maxHeight: .infinity)
            headline
        }
        .padding(.horizontal, 6)
        .padding(.bottom, 10)
        .ignoresSafeArea(edges: .bottom)
    }

    private var headline: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(overview.headlineTitle)
                .font(.footnote.weight(.semibold))
                .opacity(0.8)
            Spacer(minLength: 4)
            Text(overview.headline.text)
                .font(.watchAmount(.body))
                .privacySensitive()
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .foregroundStyle(palette.foreground(on: overview.headline.tone))
        .padding(.horizontal, 14)
        .frame(minHeight: 36)
        .background(palette.fill(overview.headline.tone), in: Capsule())
        .accessibilityElement(children: .combine)
    }
}

/// Spending as a share of the month's money, with a mark where today falls in the month.
private struct SpendingRing<Center: View>: View {
    @Environment(\.watchPalette) private var palette
    let fraction: Double?
    let month: String
    @ViewBuilder let center: Center

    private let lineWidth: CGFloat = 12

    var body: some View {
        ZStack {
            Circle()
                .stroke(palette.primaryText.opacity(0.12), lineWidth: lineWidth)
            if let fraction {
                Circle()
                    .trim(from: 0, to: min(max(fraction, 0), 1))
                    .stroke(
                        fraction > 1 ? palette.danger : palette.positive,
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round)
                    )
                    .rotationEffect(.degrees(-90))
                    .privacySensitive()
                if let elapsed = WatchMonthPace.elapsedFraction(of: month) {
                    PaceMark(lineWidth: lineWidth)
                        .rotationEffect(.degrees(360 * elapsed))
                }
            }
            center
        }
        .padding(lineWidth / 2)
        .aspectRatio(1, contentMode: .fit)
        .animation(.smooth(duration: 0.8), value: fraction)
        .accessibilityElement(children: .combine)
        .accessibilityValue(fraction.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "")
    }

    private struct PaceMark: View {
        @Environment(\.watchPalette) private var palette
        let lineWidth: CGFloat

        var body: some View {
            Capsule()
                .fill(palette.primaryText)
                .frame(width: 3, height: lineWidth + 5)
                .frame(maxHeight: .infinity, alignment: .top)
                .offset(y: -(lineWidth + 5) / 2)
        }
    }
}

enum WatchMonthPace {
    /// Nil when the numbers belong to another month, whose days are not running.
    static func elapsedFraction(of month: String, now: Date = Date()) -> Double? {
        let calendar = WidgetMonthID.gregorianCalendar()
        guard month == WidgetMonthID.current(now: now, calendar: calendar),
              let days = calendar.range(of: .day, in: .month, for: now)?.count else { return nil }
        return Double(calendar.component(.day, from: now)) / Double(days)
    }
}
