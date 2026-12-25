import SwiftUI
import WidgetKit

/// Theme colors on a full-color face. An accented or vibrant face draws from opacity alone.
struct ComplicationPalette {
    let theme: ActualistThemePalette
    let isFullColor: Bool

    init(theme: ActualistThemeOption, renderingMode: WidgetRenderingMode) {
        self.theme = theme.palette
        isFullColor = renderingMode == .fullColor
    }

    var primary: Color { isFullColor ? theme.primaryText : .white }
    var secondary: Color { isFullColor ? theme.secondaryText : .white.opacity(0.7) }
    var track: Color { primary.opacity(0.2) }
    var danger: Color { isFullColor ? theme.danger : .white }
    var share: Color { isFullColor ? theme.positive : .white }

    func text(_ tone: AmountTone) -> Color {
        guard isFullColor else { return .white }
        return switch tone {
        case .positive: theme.positive
        case .zero: theme.primaryText
        case .negative: theme.danger
        case .caution: theme.warning
        }
    }

    /// The app's pill for a tone, or nil where the face supplies the background.
    func pill(_ tone: AmountTone) -> (fill: Color, text: Color)? {
        isFullColor ? (theme.fill(tone), theme.foreground(on: tone)) : nil
    }
}

extension EnvironmentValues {
    @Entry var complicationPalette = ComplicationPalette(theme: .actualPurple, renderingMode: .fullColor)
}

extension Font {
    static func complicationAmount(_ style: Font.TextStyle) -> Font {
        .system(style, design: .rounded, weight: .bold).monospacedDigit()
    }
}

private struct ComplicationModifier: ViewModifier {
    @Environment(\.widgetRenderingMode) private var renderingMode
    let theme: ActualistThemeOption
    let link: WatchDeepLink

    func body(content: Content) -> some View {
        let palette = ComplicationPalette(theme: theme, renderingMode: renderingMode)
        content
            .foregroundStyle(palette.primary)
            .environment(\.complicationPalette, palette)
            .widgetURL(link.url)
            // Seen only in the Smart Stack; a watch face removes it.
            .containerBackground(for: .widget) {
                LinearGradient(
                    colors: [theme.palette.accent.mix(with: .black, by: 0.5), theme.palette.elevatedSurface],
                    startPoint: .top, endPoint: .bottom
                )
            }
    }
}

extension View {
    func complication(theme: ActualistThemeOption, opens link: WatchDeepLink) -> some View {
        modifier(ComplicationModifier(theme: theme, link: link))
    }
}
