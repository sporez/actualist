import SwiftUI
import WidgetKit

struct SpendingWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "WatchSpendingWidget", provider: ComplicationProvider()) { entry in
            SpendingComplication(entry: entry)
                .complication(theme: entry.theme, opens: .page(.overview))
        }
        .configurationDisplayName("Spending")
        .description("This month's spending against your budget.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryInline, .accessoryRectangular])
    }
}

private struct SpendingComplication: View {
    let entry: ComplicationEntry

    var body: some View {
        if let overview = entry.budget?.overview {
            SpendingAmount(
                spent: entry.shown(overview.spent), base: entry.shown(overview.base),
                fraction: entry.shown(overview.spentFraction), pace: entry.elapsedFraction
            )
        } else {
            OpenPhoneComplication()
        }
    }
}

private struct SpendingAmount: View {
    @Environment(\.complicationPalette) private var palette
    let spent: WatchAmount
    let base: WatchAmount
    let fraction: Double?
    let pace: Double?

    private var tint: Color { (fraction ?? 0) > 1 ? palette.danger : palette.share }

    var body: some View {
        ComplicationFamilies {
            CircularAmount(title: "Spent", amount: spent, fraction: fraction, tint: tint)
                .widgetLabel("Spent")
        } corner: {
            CornerAmount(title: "Spent", amount: spent, fraction: fraction, tint: tint)
        } inline: {
            InlineAmount(title: "Spent", amount: spent)
        } rectangular: {
            RectangularAmount(title: "Spent", amount: spent) {
                if let fraction { ComplicationBar(fraction: fraction, tint: tint, mark: pace) }
            } footnote: {
                if fraction != nil { Text("of \(base.text)").privacySensitive() }
            }
        }
    }
}
