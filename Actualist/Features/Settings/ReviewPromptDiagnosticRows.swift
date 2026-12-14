import SwiftUI

#if DEBUG
/// Settings → Developer: the rating prompt's counters and recent attempts.
struct ReviewPromptDiagnosticRows: View {
    let coordinator: ReviewPromptCoordinator

    var body: some View {
        LabeledContent("Mode") {
            Text(modeText).foregroundStyle(ActualistTheme.secondaryText)
        }
        LabeledContent("Days Used") {
            Text("\(coordinator.state.activeDayCount) of \(ReviewPromptPolicy.minimumActiveDays)")
                .foregroundStyle(ActualistTheme.secondaryText)
        }
        LabeledContent("First Day") {
            Text(coordinator.state.firstActiveDayID ?? "None").foregroundStyle(ActualistTheme.secondaryText)
        }
        LabeledContent("Last Request") {
            Text(coordinator.state.lastRequestDayID ?? "Never").foregroundStyle(ActualistTheme.secondaryText)
        }

        if coordinator.events.isEmpty {
            Text("No budgeting actions since launch")
                .font(.footnote)
                .foregroundStyle(ActualistTheme.secondaryText)
        } else {
            ForEach(coordinator.events) { event in
                VStack(alignment: .leading, spacing: 4) {
                    Text(DiagnosticTimestamp.text(event.date, placeholder: ""))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ActualistTheme.primaryText)
                    Text(event.message)
                        .font(.footnote)
                        .foregroundStyle(ActualistTheme.secondaryText)
                }
            }
        }
    }

    private var modeText: String {
        if coordinator.ignoresUsageRules { return "Every success" }
        return coordinator.isEnabled ? "Usage rules" : "Off in this build"
    }
}
#endif
