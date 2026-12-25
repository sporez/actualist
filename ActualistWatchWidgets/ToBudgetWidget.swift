import SwiftUI
import WidgetKit

struct ToBudgetWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "WatchToBudgetWidget", provider: ComplicationProvider()) { entry in
            ToBudgetComplication(entry: entry)
                .complication(theme: entry.theme, opens: .page(.overview))
        }
        .configurationDisplayName("To Budget")
        .description("What is left to budget, or a tracking budget's savings.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryInline, .accessoryRectangular])
    }
}

private struct ToBudgetComplication: View {
    let entry: ComplicationEntry

    var body: some View {
        if let overview = entry.budget?.overview {
            HeadlineAmount(
                title: overview.headlineTitle, amount: entry.shown(overview.headline),
                overspentCount: entry.isCurrentMonth ? overview.overspentCount : 0
            )
        } else {
            OpenPhoneComplication()
        }
    }
}

private struct HeadlineAmount: View {
    @Environment(\.complicationPalette) private var palette
    let title: String
    let amount: WatchAmount
    let overspentCount: Int

    var body: some View {
        ComplicationFamilies {
            circular.widgetLabel(title)
        } corner: {
            CornerAmount(title: title, amount: amount, amountColor: palette.text(amount.tone))
        } inline: {
            InlineAmount(title: title, amount: amount)
        } rectangular: {
            RectangularAmount(title: title, amount: amount, amountColor: palette.text(amount.tone)) {
            } footnote: {
                if overspentCount > 0 {
                    Text("\(overspentCount) overspent").foregroundStyle(palette.danger)
                }
            }
        }
    }

    private var circular: some View {
        let pill = palette.pill(amount.tone)
        return ZStack {
            if let pill {
                Circle().fill(pill.fill)
            } else {
                AccessoryWidgetBackground()
            }
            TitledAmount(title: title, amount: amount)
                .foregroundStyle(pill?.text ?? palette.primary)
        }
    }
}
