import SwiftUI
import WidgetKit

struct CategoryWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: "WatchCategoryWidget", intent: CategoryComplicationIntent.self, provider: CategoryComplicationProvider()
        ) { entry in
            CategoryComplication(entry: entry)
                .complication(theme: entry.theme, opens: entry.category.map { .category(id: $0.id) } ?? .page(.budget))
        }
        .configurationDisplayName("Category")
        .description("What is left in one category.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryInline, .accessoryRectangular])
    }
}

private struct CategoryComplication: View {
    let entry: ComplicationEntry

    var body: some View {
        if entry.budget == nil {
            OpenPhoneComplication()
        } else if let category = entry.category {
            CategoryAmount(
                name: category.name, available: entry.shown(category.available), total: entry.shown(category.total),
                remaining: entry.shown(category.spentFraction).map { 1 - $0 }
            )
        } else {
            CategoryUnavailable()
        }
    }
}

private struct CategoryAmount: View {
    @Environment(\.complicationPalette) private var palette
    let name: String
    let available: WatchAmount
    let total: WatchAmount
    /// Below 0 when overspent.
    let remaining: Double?

    private var color: Color { palette.text(available.tone) }

    var body: some View {
        ComplicationFamilies {
            CircularAmount(title: name, amount: available, fraction: remaining, tint: color, amountColor: color)
                .widgetLabel(name)
        } corner: {
            CornerAmount(title: name, amount: available, fraction: remaining, tint: color, amountColor: color)
        } inline: {
            InlineAmount(title: name, amount: available)
        } rectangular: {
            RectangularAmount(title: name, amount: available, amountColor: color) {
                if let remaining { ComplicationBar(fraction: remaining, tint: color) }
            } footnote: {
                if remaining != nil { Text("\(available.tone == .negative ? "over" : "left of") \(total.text)").privacySensitive() }
            }
        }
    }
}

/// The chosen category was deleted or hidden, or belongs to another budget.
private struct CategoryUnavailable: View {
    private let message = "Category unavailable"

    var body: some View {
        ComplicationFamilies {
            ZStack {
                AccessoryWidgetBackground()
                symbol.widgetLabel(message)
            }
        } corner: {
            symbol.widgetLabel(message)
        } inline: {
            Text(message)
        } rectangular: {
            NoticeComplication(title: message, message: "Edit the watch face to choose another.")
        }
    }

    private var symbol: some View {
        Image(systemName: "questionmark.folder")
            .font(.title3)
            .widgetAccentable()
            .accessibilityLabel(message)
    }
}
