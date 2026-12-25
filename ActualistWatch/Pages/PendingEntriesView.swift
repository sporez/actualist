import SwiftUI

/// Leads to entries the phone has not confirmed. Shows nothing without any.
struct PendingEntriesLink: View {
    @Environment(WatchClient.self) private var client
    @Environment(\.watchPalette) private var palette

    var body: some View {
        let entries = client.outbox.entries
        let refused = entries.count - client.outbox.waiting.count
        let needsAttention = refused > 0
        if !entries.isEmpty {
            NavigationLink(value: WatchRoute.pending) {
                WatchCard {
                    Label {
                        Text(needsAttention ? "\(refused) not saved" : "\(entries.count) waiting for iPhone")
                            .font(.footnote.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    } icon: {
                        Image(systemName: needsAttention ? "exclamationmark.circle.fill" : "clock.fill")
                            .foregroundStyle(needsAttention ? palette.danger : palette.warning)
                    }
                }
            }
            .buttonStyle(.plain)
        }
    }
}

struct PendingEntriesView: View {
    @Environment(WatchClient.self) private var client
    @Environment(\.watchPalette) private var palette

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 8) {
                if client.outbox.entries.isEmpty {
                    ContentUnavailableView("All Saved", systemImage: "checkmark.circle")
                } else if !client.outbox.waiting.isEmpty {
                    Text("Your iPhone will save waiting entries when it can.")
                        .font(.footnote)
                        .foregroundStyle(palette.secondaryText)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(client.outbox.entries) { entry in
                    PendingEntryCard(entry: entry)
                }
            }
            .padding(.horizontal, 4)
        }
        .navigationTitle("Not Saved Yet")
        .containerBackground(for: .navigation) { WatchBackdrop() }
    }
}

private struct PendingEntryCard: View {
    @Environment(WatchClient.self) private var client
    @Environment(\.watchPalette) private var palette
    @State private var isConfirmingDelete = false
    let entry: WatchOutbox.Entry

    /// These are real entries, so they show only beside a budget that shows real values. The
    /// phone clears the watch for a moment before it sends sample ones.
    private var isMasked: Bool { client.state?.budget?.usesSampleValues != false }

    var body: some View {
        WatchCard {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(isMasked ? "Logged Entry" : entry.title).font(.body.weight(.medium)).lineLimit(1)
                    Spacer(minLength: 2)
                    Text(isMasked ? "•••" : entry.amountText).font(.watchAmount(.footnote)).layoutPriority(1).privacySensitive()
                }
                if case .refused(let reason) = entry.status {
                    Label {
                        Text(reason).fixedSize(horizontal: false, vertical: true)
                    } icon: {
                        // Danger text this small is hard to read on some themes.
                        Image(systemName: "exclamationmark.circle.fill").foregroundStyle(palette.danger)
                    }
                    .font(.caption2)
                }
                HStack {
                    Button("Delete", role: .destructive) { isConfirmingDelete = true }
                    if entry.status != .waiting {
                        Button("Retry") { client.retry(entry.id) }
                    }
                }
                .font(.footnote.weight(.semibold))
                .controlSize(.small)
            }
        }
        .confirmationDialog("Delete this entry?", isPresented: $isConfirmingDelete) {
            Button("Delete", role: .destructive) { client.discard(entry.id) }
        } message: {
            Text("If your iPhone already received it, it stays in your budget.")
        }
    }
}
