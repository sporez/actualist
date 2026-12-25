import SwiftUI
import WidgetKit

@main
struct ActualistWatchWidgetsBundle: WidgetBundle {
    var body: some Widget {
        LogWidget()
    }
}

struct LogWidget: Widget {
    struct Entry: TimelineEntry { let date: Date }
    struct Provider: TimelineProvider {
        func placeholder(in context: Context) -> Entry { Entry(date: .now) }
        func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) { completion(Entry(date: .now)) }
        func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
            completion(Timeline(entries: [Entry(date: .now)], policy: .never))
        }
    }
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "WatchLogWidget", provider: Provider()) { _ in
            Image(systemName: "plus").containerBackground(.clear, for: .widget).widgetURL(WatchDeepLink.log.url)
        }
        .configurationDisplayName("Log Transaction")
        .supportedFamilies([.accessoryCircular])
    }
}
