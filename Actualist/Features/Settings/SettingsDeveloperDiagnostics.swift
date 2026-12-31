import SwiftUI

#if DEBUG
/// Settings → Developer, compiled into Debug and Dev builds only.
struct DeveloperSettingsView: View {
    @Environment(AppState.self) private var appState
    @Environment(ReviewPromptCoordinator.self) private var reviewPrompt: ReviewPromptCoordinator?

    @State private var isRetryingSync = false
    @State private var debugNotification = DebugNotificationViewModel()
    @State private var isPickingNewTransactions = false
    @State private var markedNewCount: Int?

    var body: some View {
        List {
            Section("Local-First Sync") {
                LocalFirstSyncDiagnosticRows(
                    status: appState.localFirstSyncStatus,
                    debug: appState.settings.localFirstSyncDebug,
                    endpointHealth: appState.localFirstStore.endpointHealthDisplay
                )

                Button {
                    Task { await retrySync() }
                } label: {
                    SettingsActionLabel(
                        title: isRetryingSync ? "Retrying Sync" : "Retry Pending Sync",
                        systemImage: "arrow.triangle.2.circlepath"
                    )
                }
                .disabled(isRetryingSync || appState.localFirstSyncStatus?.pendingLocalMessageCount == 0)
            }
            .settingsSectionChrome()

            if AppInstallationIdentity.current == .development {
                Section {
                    Toggle("Share App Store Links", isOn: Binding(
                        get: { appState.settings.devSharesAppStoreLinks },
                        set: { appState.updateDevSharesAppStoreLinks($0) }
                    ))
                } header: {
                    Text("Sharing")
                } footer: {
                    Text("Shared transaction links open in the App Store version of Actualist instead of this Dev build.")
                }
                .settingsSectionChrome()
            }

            Section {
                Button {
                    Task { await debugNotification.post(using: appState) }
                } label: {
                    SettingsActionLabel(
                        title: debugNotification.isPosting ? "Posting Test Alert" : "Post Test Transaction Alert",
                        systemImage: "bell.badge"
                    )
                }
                .disabled(debugNotification.isPosting)

                if let message = debugNotification.message {
                    Text(message)
                        .font(.footnote)
                        .foregroundStyle(ActualistTheme.secondaryText)
                }

                Button {
                    isPickingNewTransactions = true
                } label: {
                    SettingsActionLabel(title: "Mark Transactions as New", systemImage: "app.badge")
                }
                .disabled(!appState.canMarkTransactionsAsNew())
                .accessibilityIdentifier("developer-mark-new")

                if let markedNewCount {
                    Text("Marked \(CountedNoun.text(markedNewCount, "transaction")) as new.")
                        .font(.footnote)
                        .foregroundStyle(ActualistTheme.secondaryText)
                        .accessibilityIdentifier("developer-marked-new")
                }
            } header: {
                Text("Notifications")
            } footer: {
                if !appState.canMarkTransactionsAsNew() {
                    Text("Mark Transactions as New needs an open budget in Actualist Dev, or the demo budget.")
                }
            }
            .settingsSectionChrome()

            if let reviewPrompt {
                Section("Rating Prompt") {
                    ReviewPromptDiagnosticRows(coordinator: reviewPrompt)
                }
                .settingsSectionChrome()
            }

            Section("Background Refresh Logs") {
                BackgroundRefreshDebugRows(debug: appState.settings.backgroundRefreshDebug)
            }
            .settingsSectionChrome()
        }
        .themedList()
        .navigationTitle("Developer")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $isPickingNewTransactions) {
            NewMarkerPicker { markedNewCount = $0 }
                .appSwitcherPrivacyProtected(using: appState)
        }
    }

    private func retrySync() async {
        guard !isRetryingSync else {
            return
        }
        isRetryingSync = true
        await appState.retryPendingLocalFirstSync()
        isRetryingSync = false
    }
}

private struct LocalFirstSyncDiagnosticRows: View {
    let status: LocalFirstSyncStatus?
    let debug: LocalFirstSyncDebugInfo
    let endpointHealth: ServerEndpointHealthDisplay

    var body: some View {
        LabeledContent("Endpoint cache") {
            Text(endpointHealth.summaryText)
                .foregroundStyle(
                    endpointHealth.willSkipPrimary
                        ? ActualistTheme.warning
                        : ActualistTheme.secondaryText
                )
        }

        ForEach(endpointHealth.pairs) { pair in
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent(pair.isCurrentPair ? "Primary" : "Cached primary") {
                    Text(pair.statusText)
                        .foregroundStyle(
                            pair.isDown ? ActualistTheme.warning : ActualistTheme.secondaryText
                        )
                }
                Text(pair.primaryHost)
                    .font(.footnote)
                    .foregroundStyle(ActualistTheme.primaryText)
                if !pair.fallbackHost.isEmpty {
                    Text(pair.fallbackHost)
                        .font(.caption)
                        .foregroundStyle(ActualistTheme.secondaryText)
                }
            }
        }

        LabeledContent("Pending Changes") {
            Text((status?.pendingLocalMessageCount ?? 0).formatted())
                .foregroundStyle(pendingColor)
        }

        LabeledContent("Last Attempt") {
            Text(formattedDate(status?.lastSyncAttemptAt))
                .foregroundStyle(ActualistTheme.secondaryText)
        }

        LabeledContent("Last Success") {
            Text(formattedDate(status?.lastSyncedAt))
                .foregroundStyle(ActualistTheme.secondaryText)
        }

        if let status {
            LabeledContent("Last Upload") {
                Text(status.lastUploadedMessageCount.formatted())
                    .foregroundStyle(ActualistTheme.secondaryText)
            }

            LabeledContent("Last Download") {
                Text(status.lastAppliedMessageCount.formatted())
                    .foregroundStyle(ActualistTheme.secondaryText)
            }

            if let error = status.lastError {
                Text(SafeSyncDiagnostic.storedError(error))
                    .font(.footnote)
                    .foregroundStyle(ActualistTheme.danger)
            }
        }

        LabeledContent("Recorded Events") {
            Text(debug.totalEventCount.formatted())
                .foregroundStyle(ActualistTheme.secondaryText)
        }

        if debug.recentEvents.isEmpty {
            Text("No local-first sync events recorded yet")
                .font(.footnote)
                .foregroundStyle(ActualistTheme.secondaryText)
        } else {
            ForEach(debug.recentEvents.prefix(20)) { event in
                LocalFirstSyncDebugEventRow(event: event)
            }
        }
    }

    private var pendingColor: Color {
        (status?.pendingLocalMessageCount ?? 0) == 0
            ? ActualistTheme.secondaryText
            : ActualistTheme.warning
    }

    private func formattedDate(_ date: Date?) -> String {
        DiagnosticTimestamp.text(date, placeholder: "Never")
    }
}

private struct LocalFirstSyncDebugEventRow: View {
    let event: LocalFirstSyncDebugEvent

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(event.date.formatted(.dateTime.month(.abbreviated).day().hour().minute().second()))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ActualistTheme.primaryText)

                Spacer(minLength: 8)

                Text(outcomeTitle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(outcomeColor)
            }

            Text(event.diagnosticMessage)
                .font(.footnote)
                .foregroundStyle(ActualistTheme.secondaryText)

            HStack(spacing: 6) {
                if let endpoint = event.endpoint {
                    Text(endpoint == .fallback ? "Fallback" : "Primary")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(endpointColor(endpoint))
                }
                Text("Pending \(event.pendingBefore) → \(event.pendingAfter) · Uploaded \(event.uploadedCount) · Downloaded \(event.downloadedCount)")
                    .font(.caption)
                    .foregroundStyle(ActualistTheme.secondaryText)
            }
        }
        .padding(.vertical, 2)
    }

    private var outcomeTitle: String {
        switch event.outcome {
        case .queued: "Queued"
        case .succeeded: "Confirmed"
        case .failed: "Failed"
        }
    }

    private var outcomeColor: Color {
        switch event.outcome {
        case .queued: ActualistTheme.warning
        case .succeeded: ActualistTheme.positive
        case .failed: ActualistTheme.danger
        }
    }

    private func endpointColor(_ endpoint: LocalFirstSyncDebugEvent.Endpoint) -> Color {
        endpoint == .fallback ? ActualistTheme.accent : ActualistTheme.secondaryText
    }
}
#endif

struct SettingsActionLabel: View {
    let title: String
    let systemImage: String
    /// Swaps the icon for a spinner while the row's action is working.
    var isBusy = false

    var body: some View {
        Label {
            Text(title)
                .foregroundStyle(ActualistTheme.primaryText)
        } icon: {
            if isBusy {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(title)
            } else {
                Image(systemName: systemImage)
                    .foregroundStyle(ActualistTheme.accent)
            }
        }
    }
}

struct SettingsStatusRow: View {
    let status: ServerConnectionStatus
    var usedFallback: Bool = false

    var body: some View {
        LabeledContent("Status") {
            HStack(spacing: 8) {
                Circle()
                    .fill(color)
                    .frame(width: 8, height: 8)
                    .shadow(color: color.opacity(0.45), radius: 4)

                Text(title)
                    .foregroundStyle(ActualistTheme.secondaryText)
            }
        }
    }

    private var title: String {
        switch status {
        case .online:
            usedFallback ? "Connected (via fallback)" : "Connected"
        case .connecting:
            "Checking"
        case .offline:
            "Offline"
        case .syncBlocked:
            "Needs Attention"
        }
    }

    private var color: Color {
        switch status {
        case .online:
            ActualistTheme.positive
        case .connecting:
            ActualistTheme.warning
        case .offline:
            ActualistTheme.danger
        case .syncBlocked:
            ActualistTheme.warning
        }
    }
}

#if DEBUG
private struct BackgroundRefreshDebugRows: View {
    let debug: BackgroundRefreshDebugInfo

    var body: some View {
        LabeledContent("Schedule Count") {
            Text(debug.totalScheduleAttemptCount.formatted())
                .foregroundStyle(ActualistTheme.secondaryText)
        }

        if debug.recentScheduleAttempts.isEmpty {
            Text("No schedule attempts yet")
                .font(.footnote)
                .foregroundStyle(ActualistTheme.secondaryText)
        } else {
            ForEach(debug.recentScheduleAttempts.prefix(5)) { attempt in
                BackgroundRefreshScheduleAttemptRow(attempt: attempt)
            }
        }

        LabeledContent("Wake Count") {
            Text(debug.totalWakeCount.formatted())
                .foregroundStyle(ActualistTheme.secondaryText)
        }

        if debug.recentRuns.isEmpty {
            Text("No background wakes yet")
                .font(.footnote)
                .foregroundStyle(ActualistTheme.secondaryText)
        } else {
            ForEach(debug.recentRuns.prefix(20)) { run in
                BackgroundRefreshDebugRunRow(run: run)
            }
        }

        if debug.recentPendingIDClears.isEmpty {
            Text("No pending notification IDs cleared")
                .font(.footnote)
                .foregroundStyle(ActualistTheme.secondaryText)
        } else {
            ForEach(debug.recentPendingIDClears.prefix(10)) { event in
                Text("\(event.date.formatted(.dateTime.month(.abbreviated).day().hour().minute().second())) · Cleared \(event.clearedCount) · \(event.scope.rawValue)")
                    .font(.caption)
                    .foregroundStyle(ActualistTheme.secondaryText)
            }
        }
    }
}

private struct BackgroundRefreshScheduleAttemptRow: View {
    let attempt: BackgroundRefreshScheduleAttempt

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(formattedDate(attempt.date))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ActualistTheme.primaryText)

                Spacer(minLength: 8)

                Text(attempt.succeeded ? "Accepted" : "Rejected")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(attempt.succeeded ? ActualistTheme.positive : ActualistTheme.danger)
            }

            if let earliestBeginDate = attempt.earliestBeginDate {
                Text("Earliest \(formattedDate(earliestBeginDate))")
                    .font(.caption)
                    .foregroundStyle(ActualistTheme.secondaryText)
            }

            Text(SafeSyncDiagnostic.backgroundMessage(attempt.message, succeeded: attempt.succeeded))
                .font(.footnote)
                .foregroundStyle(ActualistTheme.secondaryText)
                .lineLimit(2)
        }
        .padding(.vertical, 2)
    }

    private func formattedDate(_ date: Date?) -> String {
        DiagnosticTimestamp.text(date, placeholder: "Not yet")
    }
}

private struct BackgroundRefreshDebugRunRow: View {
    let run: BackgroundRefreshDebugRun

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(formattedDate(run.wakeDate))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(ActualistTheme.primaryText)

                Spacer(minLength: 8)

                Text(resultText)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(resultColor)
            }

            if let completionDate = run.completionDate {
                Text("Finished \(formattedDate(completionDate))")
                    .font(.caption)
                    .foregroundStyle(ActualistTheme.secondaryText)
            }

            Text(SafeSyncDiagnostic.backgroundMessage(run.message, succeeded: run.succeeded))
                .font(.footnote)
                .foregroundStyle(ActualistTheme.secondaryText)
                .lineLimit(4)

            if let details = run.diagnosticDetails {
                ForEach(BackgroundRefreshDiagnosticProjection.lines(details), id: \.self) { line in
                    Text(line)
                        .font(.caption)
                        .foregroundStyle(ActualistTheme.secondaryText)
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var resultText: String {
        guard let succeeded = run.succeeded else {
            return "Started"
        }

        return succeeded ? "Succeeded" : "Failed"
    }

    private var resultColor: Color {
        switch run.succeeded {
        case true:
            ActualistTheme.positive
        case false:
            ActualistTheme.danger
        case nil:
            ActualistTheme.secondaryText
        }
    }

    private func formattedDate(_ date: Date?) -> String {
        DiagnosticTimestamp.text(date, placeholder: "Not yet")
    }
}

enum DiagnosticTimestamp {
    static func text(_ date: Date?, placeholder: String) -> String {
        date?.formatted(.dateTime.month(.abbreviated).day().hour().minute().second()) ?? placeholder
    }
}
#endif
