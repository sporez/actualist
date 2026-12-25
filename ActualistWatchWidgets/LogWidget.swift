import SwiftUI
import WidgetKit

struct LogWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "WatchLogWidget", provider: ComplicationProvider()) { entry in
            LogComplication()
                .complication(theme: entry.theme, opens: .log)
        }
        .configurationDisplayName("Log Transaction")
        .description("Opens the log screen.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner])
    }
}

private struct LogComplication: View {
    var body: some View {
        ZStack {
            LogDisc()
            Image(systemName: "plus")
                .font(.system(.title2, design: .rounded, weight: .bold))
                .minimumScaleFactor(0.6)
                .widgetAccentable()
        }
        .widgetLabel("Log")
        .accessibilityLabel("Log Transaction")
    }
}

private struct LogDisc: View {
    @Environment(\.complicationPalette) private var palette

    var body: some View {
        if palette.isFullColor {
            Circle().fill(palette.theme.accent.gradient)
        } else {
            AccessoryWidgetBackground()
        }
    }
}
