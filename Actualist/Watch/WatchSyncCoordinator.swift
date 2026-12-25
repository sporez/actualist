import Observation
import UIKit

@MainActor
final class WatchSyncCoordinator {
    private let appState: AppState
    private let session: ShortcutsBudgetSession
    private let link: any PhoneWatchLink
    private let snapshotStore: WidgetSnapshotStore
    private let inBackground: @MainActor () -> Bool
    private var publication = OperationSlot()
    private var removal = OperationGeneration()
    private var lastContext: WatchBudgetState?
    private var lastComplication: WatchBudgetState?
    private var lastRefresh: Date?
    private var preferences: Preferences?

    private struct Preferences: Equatable {
        let selection: ShortcutSelection
        let appearance: ActualistAppearance
        let privacy: Bool
        let defaultID: String?
        let order: [String]

        @MainActor init(_ settings: AppSettings) {
            selection = ShortcutSelection(settings)
            appearance = settings.appearance
            privacy = settings.randomizedDisplayValuesEnabled
            let id = settings.selectedBudgetID ?? ""
            defaultID = settings.defaultAccountIDByBudgetID[id]
            order = settings.accountOrderByBudgetID[id] ?? []
        }
    }

    init(
        appState: AppState, session: ShortcutsBudgetSession, link: any PhoneWatchLink,
        widgets: WidgetSnapshotCoordinator = .shared, snapshotStore: WidgetSnapshotStore = .live,
        inBackground: @escaping @MainActor () -> Bool = { UIApplication.shared.applicationState == .background }
    ) {
        self.appState = appState
        self.session = session
        self.link = link
        self.snapshotStore = snapshotStore
        self.inBackground = inBackground
        widgets.onPublication = { [weak self] snapshot in
            guard let self else { return }
            if let snapshot { publish(snapshot: snapshot) } else { clear() }
        }
        link.onAvailabilityChange = { [weak self] in self?.availabilityChanged() }
        link.onMessage = { [weak self] message, reply in
            guard let self else { reply?(nil); return }
            await self.receive(message, reply: reply)
        }
        observePreferences()
        link.activate()
    }

    private var installed: Bool { link.isPaired && link.isWatchAppInstalled }

    private func observePreferences() {
        let prior = preferences
        let next = withObservationTracking {
            Preferences(appState.settings)
        } onChange: { [weak self] in
            Task { @MainActor in self?.observePreferences() }
        }
        preferences = next
        guard let prior, prior != next else { return }
        if prior.selection != next.selection || prior.privacy != next.privacy {
            clear()
        }
        if next.selection.budgetID != nil { publish() }
    }

    private func availabilityChanged() {
        guard installed else {
            publication.cancel()
            lastContext = nil
            lastComplication = nil
            return
        }
        publish()
    }

    private func clear() {
        _ = removal.begin()
        publication.cancel()
        if lastContext?.budget != nil { lastContext = nil }
        if lastComplication?.budget != nil { lastComplication = nil }
        guard installed else { return }
        send(WatchStateBuilder.make(snapshot: nil, source: nil, appearance: appState.settings.appearance))
    }

    func enteringBackground() {
        guard installed, let lastContext, matchesSelection(lastContext) else { return }
        transferComplication(lastContext)
    }

    private func matchesSelection(_ state: WatchBudgetState) -> Bool {
        guard let budget = state.budget else { return appState.settings.selectedBudgetID == nil }
        return budget.id == appState.settings.selectedBudgetID
            && budget.usesSampleValues == appState.settings.randomizedDisplayValuesEnabled
    }

    private func send(_ state: WatchBudgetState) {
        if lastContext?.hasSameContent(as: state) != true {
            do {
                try link.updateApplicationContext(.state(state))
                lastContext = state
            } catch {
                // A later publication can retry the same content.
            }
        }
        if inBackground() { transferComplication(state) }
    }

    private func transferComplication(_ state: WatchBudgetState) {
        guard link.isComplicationEnabled, link.remainingComplicationUserInfoTransfers > 0,
              lastComplication?.hasSameContent(as: state) != true else { return }
        do {
            try link.transferCurrentComplicationUserInfo(.state(state))
            lastComplication = state
        } catch {
            // The application context still carries the update.
        }
    }

    #if DEBUG
    var beforeSend: (@MainActor () async -> Void)?
    #endif
    var pendingPublication: Task<Void, Never>? { publication.task }

    private func publish(snapshot: WidgetSnapshot? = nil) {
        guard installed else { return }
        guard appState.settings.selectedBudgetID != nil else { clear(); return }
        let ticket = publication.begin()
        let opening = appState.localFirstStore.budgetSessionGeneration
        let selection = appState.budgetSelectionGeneration.current
        publication.task = Task { [weak self] in
            guard let self else { return }
            defer { publication.finish(ticket) }
            guard opening == appState.localFirstStore.budgetSessionGeneration,
                  appState.budgetSelectionGeneration.isCurrent(selection, requiringNotCancelled: true) else { return }
            guard let state = await build(snapshot: snapshot, ticket: ticket),
                  publication.isCurrent(ticket), installed, matchesSelection(state) else { return }
            send(state)
        }
    }

    // A live request proves a watch is listening even when WCSession still reports
    // the app as uninstalled. Only unsolicited publications need an active ticket.
    private func build(snapshot supplied: WidgetSnapshot?, ticket: Int? = nil) async -> WatchBudgetState? {
        let inputs = Preferences(appState.settings)
        guard let id = inputs.selection.budgetID else { return nil }
        let epoch = removal.current
        let store = appState.localFirstStore
        let opening = store.budgetSessionGeneration
        let revision = appState.budgetSelectionGeneration.current
        let caches: Set<BudgetCache> = [.budgetMonth, .accounts, .transactionFeeds, .payees]
        let dataRevision = appState.dataRevision(of: caches)
        let now = Date()
        func current() -> Bool {
            (ticket.map { publication.isCurrent($0) && installed } ?? true)
                && removal.isCurrent(epoch, requiringNotCancelled: true) && inputs == Preferences(appState.settings)
                && opening == store.budgetSessionGeneration && dataRevision == appState.dataRevision(of: caches)
                && appState.budgetSelectionGeneration.isCurrent(revision, requiringNotCancelled: true)
                && !appState.budgetSessionTransitions.isReplacingSession(of: id)
        }
        guard current(), store.isOpen(budgetID: id) else { return nil }
        var snapshot = supplied
        if snapshot == nil,
           let local = try? await store.widgetSource.fetchWidgetSource(budgetID: id, now: now) {
            guard current() else { return nil }
            snapshot = WidgetFinancialSnapshotBuilder.make(
                source: local, budgetID: id, budgetName: appState.settings.selectedBudgetName ?? "",
                privacyEnabled: inputs.privacy, now: now
            )
        }
        guard current(), let snapshot, snapshot.budgetID == id, snapshot.privacyEnabled == inputs.privacy,
              snapshot.overview?.displayedSummary != nil else { return nil }
        var source: WatchBudgetSource?
        if snapshot.month == WidgetMonthID.current(now: now) {
            source = try? await store.watchSource.fetch(
                budgetID: id, privacyEnabled: inputs.privacy, preferredIDs: inputs.order,
                defaultID: inputs.defaultID, now: now
            )
        }
        guard current() else { return nil }
        let state = WatchStateBuilder.make(snapshot: snapshot, source: source, appearance: inputs.appearance, now: now)
        #if DEBUG
        await beforeSend?()
        #endif
        return current() ? state : nil
    }

    private func receive(_ message: WatchMessage, reply: WatchReply?) async {
        var pending = reply
        func answer(_ message: WatchMessage?) {
            let handler = pending
            pending = nil
            handler?(message)
        }
        let work = Task { @MainActor in
            switch message {
            case .refresh:
                await refresh(reply: answer)
            case .transaction(let request):
                let result = await WatchTransactionReceiver(session: session).receive(request)
                if reply != nil { answer(.result(result)) }
                else { try? link.transferUserInfo(.result(result)) }
                guard case .saved = result.outcome, appState.settings.selectedBudgetID == request.budgetID else { return }
                let store = appState.localFirstStore
                let flush = store.syncLane?.scheduledFlushTask
                publish()
                await pendingPublication?.value
                if let flush {
                    await flush.value
                } else if store.openedServerURLString == nil {
                    // A cold cached open has no server assigned to schedule an outbox flush.
                    await sync(budgetID: request.budgetID)
                }
            case .result, .state:
                answer(nil)
            }
        }
        let handle = appState.localFirstStore.backgroundExecution.begin(name: "Actualist Apple Watch") {
            work.cancel()
            answer(nil)
        }
        defer { handle.end() }
        await work.value
    }

    // A saved snapshot can answer the requesting watch but must never replace
    // a newer application context or spend a complication transfer.
    private func savedReply(budgetID: String) async -> WatchBudgetState? {
        guard let snapshot = await snapshotStore.loadOffMain(),
              snapshot.budgetID == budgetID,
              snapshot.privacyEnabled == appState.settings.randomizedDisplayValuesEnabled,
              snapshot.overview?.displayedSummary != nil else { return nil }
        return WatchStateBuilder.make(snapshot: snapshot, source: nil, appearance: appState.settings.appearance)
    }

    private func refresh(reply: WatchReply) async {
        guard let id = appState.settings.selectedBudgetID else {
            reply(.state(WatchStateBuilder.make(snapshot: nil, source: nil, appearance: appState.settings.appearance)))
            clear()
            return
        }
        publication.cancel()
        let epoch = removal.current
        let selection = appState.budgetSelectionGeneration.current
        let store = appState.localFirstStore
        var saved: WatchBudgetState?
        // A foreground restore may still be discovering the server. Prefer the
        // matching widget file to joining that transition just to answer the watch.
        if !store.isOpen(budgetID: id), appState.budgetSessionTransitions.isTransitionInFlight {
            saved = await savedReply(budgetID: id)
        }
        if saved == nil, !store.isOpen(budgetID: id), removal.isCurrent(epoch, requiringNotCancelled: true) {
            _ = try? await session.prepare(access: .watch, matching: id)
        }
        var local: WatchBudgetState?
        if store.isOpen(budgetID: id), removal.isCurrent(epoch, requiringNotCancelled: true) {
            local = await build(snapshot: nil)
        }
        if local == nil, saved == nil, removal.isCurrent(epoch, requiringNotCancelled: true) {
            saved = await savedReply(budgetID: id)
        }
        guard removal.isCurrent(epoch, requiringNotCancelled: true),
              appState.budgetSelectionGeneration.isCurrent(selection, requiringNotCancelled: true),
              appState.settings.selectedBudgetID == id else {
            if appState.settings.selectedBudgetID == nil {
                reply(.state(WatchStateBuilder.make(snapshot: nil, source: nil, appearance: appState.settings.appearance)))
            } else {
                reply(lastContext.flatMap { matchesSelection($0) ? .state($0) : nil })
            }
            return
        }
        let state = (local ?? saved).flatMap { matchesSelection($0) ? $0 : nil }
        if let lastContext, matchesSelection(lastContext), lastContext.sentAt > (state?.sentAt ?? .distantPast) {
            reply(.state(lastContext))
        } else {
            // An empty reply preserves the watch's copy when both the budget and
            // the widget file are inaccessible before the first unlock.
            reply(state.map(WatchMessage.state))
            if let local, installed, matchesSelection(local) { send(local) }
        }
        await sync(budgetID: id)
    }

    private func sync(budgetID: String) async {
        guard !Task.isCancelled, appState.settings.selectedBudgetID == budgetID,
              appState.localFirstStore.isOpen(budgetID: budgetID), !appState.isDemoMode, appState.hasSyncCredentials,
              !appState.budgetSessionTransitions.isReplacingSession(of: budgetID),
              lastRefresh.map({ Date().timeIntervalSince($0) >= 60 }) ?? true else { return }
        lastRefresh = Date()
        if await appState.refreshLocalFirstData(budgetID: budgetID), !Task.isCancelled {
            publish()
            await pendingPublication?.value
        }
    }
}
