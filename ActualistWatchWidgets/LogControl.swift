import SwiftUI
import WidgetKit

/// For Control Center, the Smart Stack and the Action button.
struct LogControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "WatchLogControl") {
            ControlWidgetButton(action: OpenWatchLogIntent()) {
                Label("Log Transaction", systemImage: "plus")
            }
        }
        .displayName("Log Transaction")
        .description("Opens the log screen.")
    }
}
