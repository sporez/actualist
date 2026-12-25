import SwiftUI
import WidgetKit

/// For Control Center, the Smart Stack and the Action button.
struct LogControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "WatchLogControl") {
            ControlWidgetButton(action: OpenWatchLogIntent()) {
                // "Log Transaction" breaks inside a word under the button.
                Label("Log Expense", systemImage: "plus")
            }
        }
        .displayName("Log Expense")
        .description("Opens the log screen.")
    }
}
