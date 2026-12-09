import SwiftUI

/// The rule editor's action sections: one list, or "Apply to all" and a section
/// per split. Grouping and list changes belong to ``RuleEditorDraftState``.
struct RuleActionSections: View {
    @Binding var actions: [RuleAction]
    let options: RuleEditorOptions?
    let focus: FocusState<RuleEditorFocus?>.Binding

    var body: some View {
        let splits = RuleEditorDraftState.splitIndices(actions)
        Section(splits.isEmpty ? "Actions" : RulePresentation.splitIndexTitle(0)) {
            rows(inSplit: 0)
            addActionButton(toSplit: 0)
            if splits.isEmpty {
                addSplitButton("Split into Multiple Transactions")
            }
        }
        .settingsSectionChrome()

        if !splits.isEmpty {
            ForEach(splits, id: \.self) { index in
                Section(RulePresentation.splitIndexTitle(index)) {
                    rows(inSplit: index)
                    addActionButton(toSplit: index)
                    Button("Remove \(RulePresentation.splitIndexTitle(index))", systemImage: "minus.circle", role: .destructive) {
                        focus.wrappedValue = nil
                        actions = RuleEditorDraftState.removingSplit(index, from: actions)
                    }
                    .buttonStyle(.reviewSheetFormRow)
                }
                .settingsSectionChrome()
            }
            Section {
                addSplitButton("Add Another Split")
            }
            .settingsSectionChrome()
        }
    }

    private func rows(inSplit index: Int) -> some View {
        ForEach($actions) { $action in
            if (action.splitIndex ?? 0) == index {
                RuleActionEditor(action: $action, options: options, focus: focus)
                    .swipeActions(edge: .trailing) {
                        if RuleEditorDraftState.canRemove(action) {
                            Button("Delete", role: .destructive) {
                                actions.removeAll { $0.id == action.id }
                            }
                        }
                    }
            }
        }
    }

    private func addActionButton(toSplit index: Int) -> some View {
        Button("Add Action", systemImage: "plus") {
            actions = RuleEditorDraftState.addingAction(toSplit: index, in: actions)
        }
        .buttonStyle(.reviewSheetFormRow)
    }

    private func addSplitButton(_ title: String) -> some View {
        Button(title, systemImage: "arrow.triangle.branch") {
            actions = RuleEditorDraftState.addingSplit(to: actions)
        }
        .buttonStyle(.reviewSheetFormRow)
    }
}
