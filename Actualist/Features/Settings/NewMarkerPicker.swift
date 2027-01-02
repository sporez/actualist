#if DEBUG
import SwiftUI

/// Chooses transactions of the open budget to make new. Debug and Dev builds only.
struct NewMarkerPicker: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dismiss) private var dismiss
    @State private var model = NewMarkerPickerModel()
    let onMarked: (Int) -> Void

    var body: some View {
        NavigationStack {
            ReviewSheetContent {
                ReviewSheetHeader(
                    title: "Mark as New",
                    subtitle: "Choose transactions to test new markers and the app badge. Nothing else in your budget changes."
                )
                if let message = model.errorMessage {
                    ReviewSheetNotice(message: message, symbol: "exclamationmark.circle", tone: .danger, font: .footnote, padding: 12)
                }
                switch model.phase {
                case .loading:
                    ProgressView("Loading transactions")
                        .frame(maxWidth: .infinity, minHeight: 200)
                case .failed(let message):
                    ReviewSheetNotice(message: message, symbol: "exclamationmark.circle", tone: .danger)
                case .ready:
                    LazyVStack(alignment: .leading, spacing: 22) {
                        ForEach(model.sections) { section in accountSection(section) }
                    }
                    .padding(.top, 6)
                }
            }
            .toolbar(.hidden, for: .navigationBar)
            .reviewSheetBottomBar {
                ReviewSheetSecondaryButton { dismiss() }
                    .accessibilityIdentifier("new-marker-cancel")
                ReviewSheetPrimaryButton {
                    Task {
                        guard let count = await model.mark(state: appState) else { return }
                        onMarked(count)
                        dismiss()
                    }
                } label: {
                    Text(primaryTitle)
                }
                .disabled(model.selectedIDs.isEmpty || model.isMarking)
                .accessibilityIdentifier("new-marker-apply")
            }
        }
        .frame(idealWidth: 560)
        .presentationSizing(.page.fitted(horizontal: true, vertical: false))
        .presentationBackground(ActualistTheme.background)
        .task { await model.load(state: appState) }
        .onBudgetSessionChange { dismiss() }
    }

    private var primaryTitle: String {
        if model.isMarking { return "Marking…" }
        return model.selectedIDs.isEmpty ? "Mark as New" : "Mark \(model.selectedIDs.count) as New"
    }

    private func accountSection(_ section: NewMarkerPickerModel.AccountSection) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(section.name)
                    .font(.headline)
                    .foregroundStyle(ActualistTheme.primaryText)
                    .accessibilityAddTraits(.isHeader)
                if let detail = section.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(ActualistTheme.secondaryText)
                }
            }
            .padding(.horizontal, 4)

            VStack(spacing: 0) {
                ForEach(section.rows) { row in
                    rowButton(row)
                    if !section.reachedEnd || row.id != section.rows.last?.id {
                        ActualistTheme.separator.frame(height: 1)
                    }
                }
                if !section.reachedEnd {
                    Button {
                        Task { await model.showMore(in: section, state: appState) }
                    } label: {
                        Group {
                            if model.loadingAccountID == section.id {
                                ProgressView()
                            } else {
                                Text("Show More")
                            }
                        }
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ActualistTheme.primaryText)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(model.loadingAccountID != nil)
                    .accessibilityLabel("Show more in \(section.name)")
                    .accessibilityIdentifier("new-marker-more-\(section.id)")
                }
            }
            .actualistCardSurface(clipsContent: true)
        }
    }

    private func rowButton(_ row: NewMarkerPickerModel.Row) -> some View {
        let isSelected = model.selectedIDs.contains(row.id)
        return Button { model.toggle(row) } label: {
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? ActualistTheme.accent : ActualistTheme.secondaryText)
                    .opacity(row.isNew ? 0 : 1)
                    .accessibilityHidden(true)
                ReviewTransactionLine(
                    title: row.payee, context: row.context, amount: row.amount,
                    status: row.isNew ? "New" : nil, statusColor: ActualistTheme.primaryText
                )
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(row.isNew || model.isMarking)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier("new-marker-row-\(row.id)")
    }
}
#endif
