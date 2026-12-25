import SwiftUI

extension EnvironmentValues {
    @Entry var watchPalette = ActualistThemeOption.actualPurple.palette
}

extension ActualistThemePalette {
    func fill(_ tone: AmountTone) -> Color {
        switch tone {
        case .positive: positive
        case .zero: neutral
        case .negative: danger
        case .caution: warning
        }
    }

    func foreground(on tone: AmountTone) -> Color {
        switch tone {
        case .positive: positiveForeground
        case .zero: neutralForeground
        case .negative: dangerForeground
        case .caution: warningForeground
        }
    }
}

extension Font {
    /// Amounts share the phone's bold rounded numerals. The size follows the text size setting.
    static func watchAmount(_ style: Font.TextStyle, weight: Font.Weight = .bold) -> Font {
        .system(style, design: .rounded, weight: weight).monospacedDigit()
    }
}

/// The envelope from the app icon, in the icon's own colors whatever the theme.
enum WatchBrand {
    static let card = Color(.brandCard)
    static let cream = Color(.brandCream)
    static let envelopeTop = Color(.brandEnvelopeTop)
    static let envelopeBottom = Color(.brandEnvelopeBottom)
}

/// The ground of every screen: the theme's accent falling into black.
struct WatchBackdrop: View {
    @Environment(\.watchPalette) private var palette

    var body: some View {
        LinearGradient(
            stops: [
                .init(color: palette.accent.mix(with: .black, by: 0.42), location: 0),
                .init(color: palette.elevatedSurface, location: 0.38),
                .init(color: .black, location: 0.85)
            ],
            startPoint: .top, endPoint: .bottom
        )
    }
}

struct AmountPill: View {
    @Environment(\.watchPalette) private var palette
    let amount: WatchAmount

    var body: some View {
        Text(amount.text)
            .font(.watchAmount(.footnote))
            .foregroundStyle(palette.foreground(on: amount.tone))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(palette.fill(amount.tone), in: Capsule())
            .privacySensitive()
    }
}

/// A thin share-of-total bar. Over the total it is full and red.
struct ShareBar: View {
    @Environment(\.watchPalette) private var palette
    let fraction: Double

    var body: some View {
        Capsule()
            .fill(palette.primaryText.opacity(0.14))
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule()
                        .fill(fraction > 1 ? palette.danger : palette.positive)
                        .frame(width: proxy.size.width * min(max(fraction, 0), 1))
                }
            }
            .frame(height: 4)
            .privacySensitive()
            .accessibilityHidden(true)
    }
}

struct WatchCard<Content: View>: View {
    @Environment(\.watchPalette) private var palette
    var verticalPadding: CGFloat = 9
    @ViewBuilder let content: Content

    var body: some View {
        content
            .padding(.horizontal, 10)
            .padding(.vertical, verticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.elevatedSurface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

extension View {
    func watchListRow(_ palette: ActualistThemePalette) -> some View {
        listRowBackground(
            RoundedRectangle(cornerRadius: 16, style: .continuous).fill(palette.elevatedSurface)
        )
    }
}

struct WatchSectionTitle: View {
    @Environment(\.watchPalette) private var palette
    let title: String

    var body: some View {
        Text(title)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(palette.secondaryText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 4)
            .accessibilityAddTraits(.isHeader)
    }
}
