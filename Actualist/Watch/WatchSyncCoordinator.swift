import Observation
import UIKit

@MainActor
final class WatchSyncCoordinator {
    private let appState: AppState
    private let session: ShortcutsBudgetSession
    private let link: any PhoneWatchLink
    private let ledger: WatchStateLedger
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
        widgets: WidgetSnapshotCoordinator = .shared, files: WatchFileStore = .live,
        inBackground: @escaping @MainActor () -> Bool = { UIApplication.shared.applicationState == .background }
    ) {
        self.appState = appState
        self.session = session
        self.link = link
        ledger = WatchStateLedger(files: files)
        self.inBackground = inBackground
        widgets.onPublication = { [weak self] snapshot in
            guard let self else { return }
            if let snapshot {
                publish(snapshot: snapshot)
            } else if !session.isSelectionUnreadable() {
                clear()
            }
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
        ledger.owesClear = true
        guard installed else { return }
        send(cleared())
    }

    private func cleared() -> WatchBudgetState {
        WatchStateBuilder.make(order: ledger.next(), snapshot: nil, source: nil, appearance: appState.settings.appearance)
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
                // What the watch has now is unknown, so nothing may count as already sent.
                lastContext = nil
            }
        }
        // Either state replaces the numbers an erase was meant to remove.
        if lastContext?.hasSameContent(as: state) == true { ledger.owesClear = false }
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
        guard appState.settings.selectedBudgetID != nil else {
            if ledger.owesClear || !session.isSelectionUnreadable() { clear() }
            return
        }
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
              snapshot.month == WidgetMonthID.current(now: now),
              snapshot.overview?.displayedSummary != nil else { return nil }
        // Without this read the state could not log, and it would replace one that can.
        guard let source = try? await store.watchSource.fetch(
            budgetID: id, privacyEnabled: inputs.privacy, preferredIDs: inputs.order,
            defaultID: inputs.defaultID, now: now
        ), current() else { return nil }
        let state = WatchStateBuilder.make(
            order: ledger.next(), snapshot: snapshot, source: source, appearance: inputs.appearance, now: now
        )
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
                guard case .saved = result.outcome, appState.settings.selectedBudgetID != nil else { return }
                let store = appState.localFirstStore
                let flush = store.syncLane?.scheduledFlushTask
                publish()
                await pendingPublication?.value
                if let flush {
                    await flush.value
                    // The flush can bring changes from other devices. Widgets publish them only
                    // once the Budget screen is up, which a background launch never shows.
                    publish()
                    await pendingPublication?.value
                } else if store.openedServerURLString == nil {
                    // A cold cached open has no server assigned to schedule an outbox flush.
                    await sync(budgetID: appState.settings.selectedBudgetID ?? request.budgetID)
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

    private func refresh(reply: WatchReply) async {
        guard let id = appState.settings.selectedBudgetID else {
            guard ledger.owesClear || !session.isSelectionUnreadable() else {
                reply(nil)
                return
            }
            reply(.state(cleared()))
            clear()
            return
        }
        publication.cancel()
        let epoch = removal.current
        let selection = appState.budgetSelectionGeneration.current
        let store = appState.localFirstStore
        // The watch keeps showing its own copy meanwhile, so wait for a budget that is still
        // opening. The widget file could answer sooner, but without anything to log with.
        if !store.isOpen(budgetID: id) { _ = try? await session.prepare(access: .watch, matching: id) }
        var state: WatchBudgetState?
        // A read that a change overtakes gives nothing. Opening a budget often brings one.
        for _ in 0..<3 where state == nil && removal.isCurrent(epoch, requiringNotCancelled: true) {
            state = await build(snapshot: nil)
        }
        guard removal.isCurrent(epoch, requiringNotCancelled: true),
              appState.budgetSelectionGeneration.isCurrent(selection, requiringNotCancelled: true),
              appState.settings.selectedBudgetID == id else {
            if appState.settings.selectedBudgetID == nil {
                reply(.state(cleared()))
            } else {
                reply(lastContext.flatMap { matchesSelection($0) ? .state($0) : nil })
            }
            return
        }
        state = state.flatMap { matchesSelection($0) ? $0 : nil }
        if let lastContext, matchesSelection(lastContext), state.map({ lastContext.order.isLater(than: $0.order) }) ?? true {
            reply(.state(lastContext))
        } else {
            // An empty reply leaves the watch its copy when the budget cannot open yet.
            reply(state.map(WatchMessage.state))
            if let state, installed { send(state) }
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
