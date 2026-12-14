import SwiftUI

struct TransactionFilterOptionsView: View {
    @Bindable var workflow: TransactionFilterWorkflow
    let draftID: TransactionFilterConditionDraft.ID

    var body: some View {
        // A pushed destination keeps the value it was made with, so the draft is read live.
        if let draft = workflow.draft(draftID) {
            TransactionFilterDraftOptions(workflow: workflow, draft: draft)
        }
    }
}

private struct TransactionFilterDraftOptions: View {
    @Environment(\.actualistDensity) private var density
    @Bindable var workflow: TransactionFilterWorkflow
    let draft: TransactionFilterConditionDraft

    private var field: TransactionFilterField { draft.field }

    var body: some View {
        let options = workflow.visibleOptions(in: draft)
        ReviewSheetContent {
            TextField("Search \(field.title)", text: $workflow.optionSearchText)
                .font(ActualistTypography.body(for: density))
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(ActualistTheme.control, in: RoundedRectangle(cornerRadius: ActualistTheme.Radius.control, style: .continuous))
                .accessibilityIdentifier("transaction-filter-options-search")

            if field == .payee || field == .category {
                nullOption
            }

            if options.isEmpty {
                Text(workflow.optionSearchText.isEmpty ? "No options available" : "No matching options")
                    .font(.footnote)
                    .foregroundStyle(ActualistTheme.secondaryText)
                    .actualistReviewCard(padding: 12)
            } else {
                LazyVStack(spacing: 8) {
                    ForEach(options) { option in
                        optionButton(option)
                            .actualistReviewCard(padding: 12)
                    }
                }
            }
        }
        .navigationTitle(field.title)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { workflow.beginOptionSelection() }
    }

    private var nullOption: some View {
        let title = field == .category ? "No category" : "No payee"
        return Button {
            workflow.setNullSelection(in: draft.id, isSelected: !draft.identifier.includesNull)
        } label: {
            HStack(spacing: 12) {
                Text(title)
                    .font(.body)
                    .foregroundStyle(ActualistTheme.primaryText)
                Spacer()
                if draft.identifier.includesNull {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(ActualistTheme.accent)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("transaction-filter-null-option-\(field.rawValue)")
        .accessibilityAddTraits(draft.identifier.includesNull ? .isSelected : [])
        .actualistReviewCard(padding: 12)
    }

    private func optionButton(_ option: TransactionFilterOption) -> some View {
        Button {
            workflow.toggleSelection(option.id, in: draft.id)
        } label: {
            HStack(spacing: 12) {
                Text(option.title)
                    .font(.body)
                    .foregroundStyle(option.isUnavailable
                        ? ActualistTheme.secondaryText : ActualistTheme.primaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if draft.identifier.selectedIDs.contains(option.id) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(ActualistTheme.accent)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("transaction-filter-option-\(field.rawValue)-\(option.id)")
        .accessibilityAddTraits(draft.identifier.selectedIDs.contains(option.id) ? .isSelected : [])
    }
}
