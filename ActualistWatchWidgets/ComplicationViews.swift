import SwiftUI
import WidgetKit

/// Picks the view for the slot the complication is in.
struct ComplicationFamilies<Circular: View, Corner: View, Inline: View, Rectangular: View>: View {
    @Environment(\.widgetFamily) private var family
    @ViewBuilder let circular: Circular
    @ViewBuilder let corner: Corner
    @ViewBuilder let inline: Inline
    @ViewBuilder let rectangular: Rectangular

    var body: some View {
        switch family {
        case .accessoryCorner: corner
        case .accessoryInline: inline
        case .accessoryRectangular: rectangular
        default: circular
        }
    }
}

/// An amount inside a ring that fills with `fraction`. Without one, the amount over its title.
struct CircularAmount: View {
    @Environment(\.complicationPalette) private var palette
    let title: String
    let amount: WatchAmount
    let fraction: Double?
    let tint: Color
    var amountColor: Color?

    var body: some View {
        if let fraction {
            Gauge(value: min(max(fraction, 0), 1)) {
                Text(title)
            } currentValueLabel: {
                amountText.widgetAccentable(false)
            }
            .gaugeStyle(.accessoryCircularCapacity)
            .tint(tint)
            .widgetAccentable()
            .privacySensitive()
        } else {
            ZStack {
                AccessoryWidgetBackground()
                TitledAmount(title: title, amount: amount)
            }
        }
    }

    private var amountText: some View {
        Text(amount.compact)
            .font(.complicationAmount(.body))
            .foregroundStyle(amountColor ?? palette.primary)
            .lineLimit(1)
            .minimumScaleFactor(0.3)
            .padding(.horizontal, 2)
    }
}

/// A compact amount with its title below, sized for a circle.
struct TitledAmount: View {
    let title: String
    let amount: WatchAmount

    var body: some View {
        VStack(spacing: -1) {
            Text(amount.compact)
                .font(.complicationAmount(.body))
                .lineLimit(1)
                .minimumScaleFactor(0.3)
                .privacySensitive()
                .widgetAccentable()
            Text(title)
                .font(.system(.footnote, design: .rounded, weight: .semibold))
                .multilineTextAlignment(.center)
                // "To Budget" shrinks to one line. "Projected Savings" would be too small to read.
                .lineLimit(title.count > 10 ? 2 : 1)
                .minimumScaleFactor(0.3)
                .padding(.horizontal, 2)
        }
        .padding(5)
    }
}

/// A compact amount along the corner's edge over a curved gauge, or over its title.
struct CornerAmount: View {
    @Environment(\.complicationPalette) private var palette
    let title: String
    let amount: WatchAmount
    var fraction: Double?
    var tint: Color?
    var amountColor: Color?

    var body: some View {
        Text(amount.compact)
            .font(.complicationAmount(.title3))
            .foregroundStyle(amountColor ?? palette.primary)
            .lineLimit(1)
            .minimumScaleFactor(0.4)
            .privacySensitive()
            .widgetCurvesContent()
            .widgetLabel {
                if let fraction {
                    Gauge(value: min(max(fraction, 0), 1)) { Text(title) }
                        .tint(tint)
                        .widgetAccentable()
                        .privacySensitive()
                } else {
                    Text(title)
                }
            }
    }
}

/// One line of text; the compact amount when the full one does not fit.
struct InlineAmount: View {
    let title: String
    let amount: WatchAmount

    var body: some View {
        ViewThatFits(in: .horizontal) {
            Text("\(title) \(amount.text)")
            Text("\(title) \(amount.compact)")
        }
        .privacySensitive()
    }
}

/// Title, large amount and up to two more lines. The last line goes first when text is too tall.
struct RectangularAmount<Bar: View, Footnote: View>: View {
    @Environment(\.complicationPalette) private var palette
    let title: String
    let amount: WatchAmount
    var amountColor: Color?
    @ViewBuilder let bar: Bar
    @ViewBuilder let footnote: Footnote

    var body: some View {
        ViewThatFits(in: .vertical) {
            lines(showsFootnote: true)
            lines(showsFootnote: false)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func lines(showsFootnote: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            VStack(alignment: .leading, spacing: -2) {
                Text(title)
                    .font(.system(.footnote, design: .rounded, weight: .semibold))
                    .foregroundStyle(palette.secondary)
                    .widgetAccentable()
                Text(amount.text)
                    .font(.complicationAmount(.title3))
                    .foregroundStyle(amountColor ?? palette.primary)
                    .minimumScaleFactor(0.5)
                    .privacySensitive()
            }
            bar
            if showsFootnote {
                footnote
                    .font(.footnote)
                    .foregroundStyle(palette.secondary)
                    .minimumScaleFactor(0.7)
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A share-of-total bar, with an optional mark where today falls in the month.
struct ComplicationBar: View {
    @Environment(\.complicationPalette) private var palette
    let fraction: Double
    let tint: Color
    var mark: Double?

    private let height: CGFloat = 5
    private let markWidth: CGFloat = 2.5
    private let markGap: CGFloat = 1.5

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let filled = width * min(max(fraction, 0), 1)
            let markX = mark.map { min(max(width * $0 - markWidth / 2, 0), max(width - markWidth, 0)) }
            ZStack(alignment: .leading) {
                ZStack(alignment: .leading) {
                    Capsule().fill(palette.track).frame(height: height)
                    if filled > 0 {
                        Capsule().fill(tint)
                            .frame(width: max(filled, height), height: height)
                            .widgetAccentable()
                    }
                }
                // Mark and bar are the same color on a tinted face, so a gap sets them apart.
                .mask(alignment: .leading) {
                    if let markX {
                        HStack(spacing: markWidth + 2 * markGap) {
                            Rectangle().frame(width: max(markX - markGap, 0))
                            Rectangle()
                        }
                    } else {
                        Rectangle()
                    }
                }
                if let markX {
                    Capsule().fill(palette.primary)
                        .frame(width: markWidth)
                        .offset(x: markX)
                }
            }
            .frame(height: proxy.size.height)
        }
        .frame(height: height + 5)
        .privacySensitive()
        .accessibilityHidden(true)
    }
}

/// Before the phone has sent a budget, and while none is open there. The
/// parameters let another notice reuse the same four family layouts.
struct OpenPhoneComplication: View {
    var symbolName = "iphone"
    var message = "Open Actualist on iPhone"
    var rectangularTitle = "Actualist"
    var rectangularMessage: String?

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
            NoticeComplication(title: rectangularTitle, message: rectangularMessage ?? message)
        }
    }

    private var symbol: some View {
        Image(systemName: symbolName)
            .font(.title3)
            .widgetAccentable()
            .accessibilityLabel(message)
    }
}

/// A quiet title and sentence for the rectangular slot.
struct NoticeComplication: View {
    @Environment(\.complicationPalette) private var palette
    let title: String
    let message: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.system(.headline, design: .rounded))
                .lineLimit(1)
                .widgetAccentable()
            Text(message)
                .font(.footnote)
                .foregroundStyle(palette.secondary)
                .lineLimit(2)
        }
        .minimumScaleFactor(0.5)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }
}
