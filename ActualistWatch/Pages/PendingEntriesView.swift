import SwiftUI

/// Leads to entries the phone has not confirmed. Shows nothing without any.
struct PendingEntriesLink: View {
    @Environment(WatchClient.self) private var client
    @Environment(\.watchPalette) private var palette

    var body: some View {
        let entries = client.outbox.entries
        let needsAttention = entries.contains { $0.status != .waiting }
        if !entries.isEmpty {
            NavigationLink(value: WatchRoute.pending) {
                WatchCard {
                    Label {
                        Text(needsAttention ? "\(entries.count) not saved" : "\(entries.count) waiting for iPhone")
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
                } else {
                    Text("Your iPhone saves these the next time it is in reach.")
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

    /// These are real entries, so Sample Values hides what they say.
    private var isMasked: Bool { client.state?.budget?.usesSampleValues == true }

    var body: some View {
        WatchCard {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text(isMasked ? "Logged Entry" : entry.title).font(.body.weight(.medium)).lineLimit(1)
                    Spacer(minLength: 2)
                    Text(isMasked ? "•••" : entry.amountText).font(.watchAmount(.footnote)).layoutPriority(1).privacySensitive()
                }
                if case .refused(let reason) = entry.status {
                    Text(reason)
                        .font(.caption2)
                        .foregroundStyle(palette.danger)
                        .fixedSize(horizontal: false, vertical: true)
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
