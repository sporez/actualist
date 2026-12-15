import SwiftUI

/// Switch Budget at the top of Budget Actions, on the phone and wide
/// layouts, then a divider. Nothing while `BudgetSwitcherModel` hides it.
/// iPhone Duo's side bar only takes items with a symbol, so every item has one.
/// Row identifiers carry the position, never a budget's name or ID.
struct BudgetSwitcherMenu: View {
    @Environment(AppState.self) private var appState
    @Environment(BudgetSwitcherModel.self) private var switcher

    var body: some View {
        let rows = switcher.rows(using: appState)
        if !rows.isEmpty {
            Menu {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    Toggle(row.title, systemImage: "list.bullet.rectangle.portrait", isOn: Binding(
                        get: { row.isCurrent },
                        set: { _ in
                            // The checkmark follows the open file. Picking it again requests a refresh.
                            Task { await switcher.switchBudget(to: row.budget, using: appState) }
                        }
                    ))
                    .disabled(!row.isEnabled)
                    .accessibilityIdentifier("budget-switch-row-\(index)")
                }
            } label: {
                Label("Switch Budget", systemImage: "arrow.triangle.swap")
            }
            .accessibilityIdentifier("budget-switch-menu")

            Divider()
        }
    }
}
