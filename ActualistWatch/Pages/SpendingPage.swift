import Charts
import SwiftUI

struct SpendingPage: View {
    @Environment(\.watchPalette) private var palette
    let budget: WatchBudget

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 6) {
                VStack(alignment: .leading, spacing: 0) {
                    // Through today, like the chart. Overview has the whole month, which can
                    // include transactions dated later.
                    Text("\(WidgetMonthID.displayName(budget.month) ?? budget.month) So Far")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(palette.secondaryText)
                    Text((budget.spending?.total ?? budget.overview.spent).text)
                        .font(.watchAmount(.title2))
                        .lineLimit(1)
                        .minimumScaleFactor(0.5)
                        .privacySensitive()
                    if let spending = budget.spending { comparison(spending) }
                }
                .padding(.horizontal, 4)
                if let spending = budget.spending {
                    SpendingTrendChart(trend: spending)
                        .frame(height: 74)
                }
                PendingEntriesLink()
                ForEach(TransactionDay.days(of: budget.transactions)) { day in
                    WatchSectionTitle(title: day.title)
                        .padding(.top, 6)
                    ForEach(day.transactions) { TransactionRow(transaction: $0) }
                }
                UpdatedFooter()
            }
            .padding(.horizontal, 2)
        }
    }

    @ViewBuilder private func comparison(_ spending: WatchSpendingTrend) -> some View {
        if let difference = spending.difference {
            Text("\(difference.text) \(spending.isBelowLastMonth ? "less" : "more") than this time last month")
                .font(.caption2.weight(.medium))
                .foregroundStyle(spending.isBelowLastMonth ? palette.positive : palette.warning)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .privacySensitive()
        }
    }
}

/// This month's running total over last month's, as in the phone's month comparison.
private struct SpendingTrendChart: View {
    @Environment(\.watchPalette) private var palette
    let trend: WatchSpendingTrend

    var body: some View {
        Chart {
            ForEach(Array(trend.lastMonth.enumerated()), id: \.offset) { index, value in
                LineMark(x: .value("Day", index + 1), y: .value("Spent", value), series: .value("Month", "Last"))
                    .foregroundStyle(palette.secondaryText.opacity(0.7))
                    .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, dash: [3, 4]))
            }
            ForEach(Array(trend.thisMonth.enumerated()), id: \.offset) { index, value in
                AreaMark(x: .value("Day", index + 1), y: .value("Spent", value), series: .value("Month", "This"))
                    .foregroundStyle(LinearGradient(
                        colors: [palette.positive.opacity(0.45), palette.positive.opacity(0)],
                        startPoint: .top, endPoint: .bottom
                    ))
                LineMark(x: .value("Day", index + 1), y: .value("Spent", value), series: .value("Month", "This"))
                    .foregroundStyle(palette.positive)
                    .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            }
            if let last = trend.thisMonth.last {
                PointMark(x: .value("Day", trend.thisMonth.count), y: .value("Spent", last))
                    .foregroundStyle(palette.primaryText)
                    .symbolSize(28)
            }
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartXScale(domain: 1...max(trend.lastMonth.count, trend.thisMonth.count, 2))
        .chartLegend(.hidden)
        .privacySensitive()
        .accessibilityHidden(true)
    }
}

private struct TransactionDay: Identifiable {
    let id: String
    let title: String
    let transactions: [WatchTransaction]

    static func days(of transactions: [WatchTransaction], now: Date = Date()) -> [TransactionDay] {
        let calendar = WidgetMonthID.gregorianCalendar()
        var order: [String] = []
        let byDay = Dictionary(grouping: transactions) { $0.day }
        for transaction in transactions where !order.contains(transaction.day) { order.append(transaction.day) }
        return order.map { day in
            TransactionDay(
                id: day, title: RelativeDayText.text(dayID: day, now: now, calendar: calendar), transactions: byDay[day] ?? []
            )
        }
    }
}

private struct TransactionRow: View {
    @Environment(\.watchPalette) private var palette
    let transaction: WatchTransaction

    var body: some View {
        WatchCard {
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(transaction.payee)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                    Spacer(minLength: 2)
                    Text(transaction.amount?.text ?? "–")
                        .font(.watchAmount(.footnote))
                        .foregroundStyle(transaction.amount?.tone == .positive ? palette.incomeTransactionAmount : palette.primaryText)
                        .lineLimit(1)
                        .layoutPriority(1)
                        .privacySensitive()
                }
                Text(transaction.categoryName ?? transaction.accountName)
                    .font(.caption2)
                    .foregroundStyle(palette.secondaryText)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
