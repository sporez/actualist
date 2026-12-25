import SwiftUI
import WidgetKit

@main
struct ActualistWatchWidgetsBundle: WidgetBundle {
    var body: some Widget {
        SpendingWidget()
        ToBudgetWidget()
        CategoryWidget()
        LogWidget()
        LogControl()
    }
}
