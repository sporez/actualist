import SwiftUI

/// Under Spending's active filters: how many new transactions they hide. One tap marks those as seen.
/// A quiet surface in the filter pills' shape, so it belongs to them and not to the rows below.
struct SpendingHiddenNewIndicator: View {
    let count: Int
    let isMarking: Bool
    let markFailed: Bool
    let onMarkSeen: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var title: String {
        "\(CountedNoun.text(count, "new transaction")) hidden by filters"
    }

    var body: some View {
        // A capsule's ends would cut into text that wraps to many lines.
        let shape = dynamicTypeSize.isAccessibilitySize
            ? AnyShape(RoundedRectangle(cornerRadius: ActualistTheme.Radius.sheetCard, style: .continuous))
            : AnyShape(Capsule())
        Button(action: onMarkSeen) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(ActualistTheme.primaryText)
                    Text(markFailed ? "Couldn’t mark as seen. Tap to try again" : "Tap to mark as seen")
                        .font(.caption)
                        .foregroundStyle(markFailed ? ActualistTheme.danger : ActualistTheme.secondaryText)
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
                Image(systemName: "checkmark.circle")
                    .font(.body.weight(.medium))
                    .foregroundStyle(ActualistTheme.secondaryText)
                    .accessibilityHidden(true)
            }
            .padding(.leading, 20)
            .padding(.trailing, 14)
            .padding(.vertical, 8)
            .frame(minHeight: 44)
            .background(ActualistTheme.surface, in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(isMarking)
        .padding(.horizontal, AccountTransactionFeedRows.cardMargin)
        .padding(.top, 10)
        .frame(maxWidth: .infinity)
        .accessibilityLabel(markFailed ? "\(title). Couldn’t mark as seen" : title)
        .accessibilityHint("Marks them as seen")
        .accessibilityIdentifier("spending-hidden-new")
    }
}

/// Keeps a Spending list's hidden new transactions current, and tells its visit what is in view.
struct SpendingHiddenNewHost: ViewModifier {
    @Environment(AppState.self) private var appState
    let visit: SpendingVisit?
    let hostID: UUID
    let request: SpendingHiddenNewTransactions.Request?
    let pendingIDs: Set<String>
    let isPresented: Bool

    func body(content: Content) -> some View {
        content
            .task(id: request) { await visit?.hiddenNew.update(request, state: appState) }
            .onChange(of: isPresented) { _, isPresented in noteRows(isPresented) }
            .onChange(of: pendingIDs) { noteRows(isPresented) }
            .sensoryFeedback(.success, trigger: visit?.hiddenNew.markedFeedback)
            .onChange(of: visit?.hiddenNew.markedFeedback) { _, marked in
                guard let marked, marked > 0 else { return }
                AccessibilityNotification.Announcement("Marked as seen").post()
            }
    }

    private func noteRows(_ isPresented: Bool) {
        visit?.presentationChanged(presented: isPresented, in: hostID, state: appState)
    }
}
