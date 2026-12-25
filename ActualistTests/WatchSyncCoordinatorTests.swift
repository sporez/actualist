import Foundation
import Testing
@testable import Actualist

@MainActor
struct WatchSyncCoordinatorTests {
    private let fixtures = LocalFirstActualStoreTests()
    private let files = WatchFileStore(directoryURL: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))

    private final class Link: PhoneWatchLink {
        var rejectContext = false
        var isPaired = true
        var isWatchAppInstalled = true
        var isComplicationEnabled = true
        var remainingComplicationUserInfoTransfers = 2
        var onAvailabilityChange: (@MainActor () -> Void)?
        var onMessage: (@MainActor (WatchMessage, WatchReply?) async -> Void)?
        var contexts = [WatchBudgetState]()
        var complications = [WatchMessage]()
        var queued = [WatchMessage]()
        var replies = [WatchMessage?]()

        func activate() { onAvailabilityChange?() }
        func updateApplicationContext(_ message: WatchMessage) throws {
            if rejectContext { throw CancellationError() }
            if case .state(let state) = message { contexts.append(state) }
        }
        func transferCurrentComplicationUserInfo(_ message: WatchMessage) { complications.append(message) }
        func transferUserInfo(_ message: WatchMessage) { queued.append(message) }
        func deliver(_ message: WatchMessage) async {
            await onMessage?(message, { self.replies.append($0) })
        }
    }

    @Test func installDeduplicatesAndEraseInvalidatesAnInFlightRead() async throws {
        let bundle = try await fixtures.makeOpenedWritableStoreBundle()
        let app = try fixtures.makeAppState(for: bundle)
        let link = Link()
        link.isWatchAppInstalled = false
        let widgets = WidgetSnapshotCoordinator(snapshotStore: WidgetSnapshotStore(directoryURL: nil), reloadAllTimelines: {})
        let coordinator = WatchSyncCoordinator(
            appState: app, session: ShortcutsBudgetSession(appState: app), link: link,
            widgets: widgets, files: files, inBackground: { false }
        )
        #expect(coordinator.pendingPublication == nil)
        #expect(link.contexts.isEmpty)
        link.isWatchAppInstalled = true
        link.onAvailabilityChange?()
        await coordinator.pendingPublication?.value
        link.onAvailabilityChange?()
        await coordinator.pendingPublication?.value
        #expect(link.contexts.count == 1)
        #expect(link.contexts.first?.budget?.id == "group-1")
        #expect(link.complications.isEmpty)
        link.remainingComplicationUserInfoTransfers = 0
        coordinator.enteringBackground()
        #expect(link.complications.isEmpty)
        link.remainingComplicationUserInfoTransfers = 1
        coordinator.enteringBackground()
        coordinator.enteringBackground()
        #expect(link.complications.count == 1)

        let paused = TestLatch(), resume = TestLatch()
        defer { resume.trip() }
        coordinator.beforeSend = {
            paused.trip()
            await resume.wait()
        }
        link.onAvailabilityChange?()
        let obsolete = try #require(coordinator.pendingPublication)
        try #require(await paused.wait(timeout: TestWait.defaultTimeout))
        widgets.clearSnapshot()
        #expect(link.contexts.count == 2)
        #expect(link.contexts.last?.budget == nil)
        resume.trip()
        await obsolete.value
        #expect(link.contexts.count == 2)
        #expect(link.contexts[1].order.isLater(than: link.contexts[0].order))
    }

    /// Erased while the watch could not be reached: it is told the next time it can be, also
    /// when the phone is locked by then and its settings could merely be unreadable.
    @Test func anEraseTheWatchMissedIsSentLater() async throws {
        let bundle = try await fixtures.makeOpenedWritableStoreBundle()
        let app = try fixtures.makeAppState(for: bundle)
        let link = Link()
        let locked = TestLatch()
        let widgets = WidgetSnapshotCoordinator(snapshotStore: WidgetSnapshotStore(directoryURL: nil), reloadAllTimelines: {})
        func coordinator() -> WatchSyncCoordinator {
            WatchSyncCoordinator(
                appState: app, session: ShortcutsBudgetSession(appState: app, isDeviceLocked: { locked.isOpen }),
                link: link, widgets: widgets, files: files, inBackground: { false }
            )
        }
        var first: WatchSyncCoordinator? = coordinator()
        await first?.pendingPublication?.value
        try #require(link.contexts.last?.budget != nil)
        link.isWatchAppInstalled = false
        link.onAvailabilityChange?()
        app.settings.selectedBudgetID = nil
        widgets.clearSnapshot()
        #expect(link.contexts.last?.budget != nil)

        first = nil
        locked.trip()
        link.isWatchAppInstalled = true
        let relaunched = coordinator()
        await relaunched.pendingPublication?.value
        #expect(link.contexts.last?.budget == nil)
        let count = link.contexts.count
        // Told once. From here an empty selection on a locked phone means unreadable settings.
        widgets.clearSnapshot()
        link.onAvailabilityChange?()
        await link.deliver(.refresh)
        #expect(link.contexts.count == count)
        #expect(link.replies == [nil])
        withExtendedLifetime(relaunched) {}
    }

    @Test func liveRefreshWorksBeforeInstallationIsReportedAndWhenContextFails() async throws {
        let bundle = try await fixtures.makeOpenedWritableStoreBundle()
        let app = try fixtures.makeAppState(for: bundle)
        let link = Link()
        link.isPaired = false
        link.isWatchAppInstalled = false
        let coordinator = WatchSyncCoordinator(
            appState: app, session: ShortcutsBudgetSession(appState: app), link: link,
            widgets: WidgetSnapshotCoordinator(), files: files
        )
        defer { withExtendedLifetime(coordinator) {} }
        await link.deliver(.refresh)
        link.isPaired = true
        link.isWatchAppInstalled = true
        link.rejectContext = true
        await link.deliver(.refresh)
        #expect(link.contexts.isEmpty)
        try #require(link.replies.count == 2)
        for reply in link.replies {
            guard case .state(let state)? = reply else { Issue.record("Refresh missing"); continue }
            #expect(state.budget?.id == "group-1")
            #expect(state.budget?.entry != nil)
        }
        // The watch got those numbers in a reply only. An erase must still reach it.
        link.rejectContext = false
        app.settings.selectedBudgetID = nil
        await link.deliver(.refresh)
        #expect(link.contexts.last?.budget == nil)
        #expect(!link.contexts.isEmpty)
    }

    @Test func coldRefreshRepliesLocallyThenSyncsOnceAndAcknowledgesBothChannels() async throws {
        let transport = RecordingSyncTransport()
        let execution = FakeBackgroundExecution()
        let bundle = try await fixtures.makeOpenedWritableStoreBundle(
            syncTransportFactory: { _ in transport }, pendingLocalMessageFlushRetryDelays: [.zero],
            backgroundExecution: execution
        )
        try bundle.keychain.saveActualSyncToken("token")
        bundle.store.reset()
        let app = try fixtures.makeAppState(for: bundle)
        app.settings.shortcutsEnabled = false
        let link = Link()
        let coordinator = WatchSyncCoordinator(
            appState: app, session: ShortcutsBudgetSession(appState: app), link: link,
            widgets: WidgetSnapshotCoordinator(), files: files,
            inBackground: { true }
        )
        defer { withExtendedLifetime(coordinator) {} }
        await coordinator.pendingPublication?.value
        await link.deliver(.refresh)
        let counts = await transport.messageCounts()
        #expect(!counts.isEmpty)
        await link.deliver(.refresh)
        #expect(await transport.messageCounts() == counts)
        try #require(link.replies.count == 2)
        for reply in link.replies {
            guard case .state(let state)? = reply else { Issue.record("Refresh missing"); continue }
            #expect(state.budget?.id == "group-1")
            #expect(state.budget?.entry != nil)
        }
        let entry = WatchTransactionRequest(
            id: UUID(), budgetID: "group-1", direction: .expense, amountMinorUnits: 100, accountID: "checking",
            payeeID: nil, payeeName: nil, categoryID: "groceries", createdAt: Date(), timeZoneIdentifier: TimeZone.current.identifier
        )
        await link.deliver(.transaction(entry))
        let answer = WatchMessage.result(.init(requestID: entry.id, outcome: .saved(categoryName: "Groceries")))
        #expect(link.replies.last == answer)
        #expect(link.queued.isEmpty)
        await link.onMessage?(.transaction(entry), nil)
        #expect(link.queued == [answer])
        #expect(link.complications.count >= 2)
        #expect(execution.active == 0)
        #expect(execution.begins == execution.ends)
    }

    /// A cold launch answers only once the budget is open, with everything needed to log.
    @Test func aRefreshWaitsForABudgetThatIsStillOpening() async throws {
        let bundle = try await fixtures.makeOpenedWritableStoreBundle()
        let app = try fixtures.makeAppState(for: bundle)
        bundle.store.reset()
        let link = Link()
        let coordinator = WatchSyncCoordinator(
            appState: app, session: ShortcutsBudgetSession(appState: app), link: link, widgets: WidgetSnapshotCoordinator(), files: files
        )
        defer { withExtendedLifetime(coordinator) {} }
        let opening = TestLatch(), resume = TestLatch()
        defer { resume.trip() }
        let restore = Task {
            await app.budgetSessionTransitions.run(.restore, budgetID: "group-1") {
                opening.trip()
                await resume.wait()
                _ = try? await bundle.store.openCachedBudget(bundle.budget)
            }
        }
        try #require(await opening.wait(timeout: TestWait.defaultTimeout))
        let refresh = Task { await link.deliver(.refresh) }
        #expect(await ObservedTestState { app.budgetSessionTransitions.waitingRequestCount == 1 }.holds())
        #expect(link.replies.isEmpty)
        resume.trip()
        _ = await restore.value
        await refresh.value
        guard case .state(let state)?? = link.replies.first else {
            Issue.record("Missing refresh state")
            return
        }
        #expect(state.budget?.entry != nil)
        #expect(state.budget?.spending != nil)
    }

    @Test func aRefreshWithoutAReadableBudgetLeavesTheWatchItsCopy() async throws {
        let bundle = try await fixtures.makeOpenedWritableStoreBundle()
        let app = try fixtures.makeAppState(for: bundle)
        bundle.store.reset()
        app.setupPhase = .needsConnection
        let link = Link()
        let unlocked = TestLatch()
        let coordinator = WatchSyncCoordinator(
            appState: app, session: ShortcutsBudgetSession(appState: app, isDeviceLocked: { !unlocked.isOpen }),
            link: link, widgets: WidgetSnapshotCoordinator(), files: files
        )
        defer { withExtendedLifetime(coordinator) {} }
        await link.deliver(.refresh)
        // Before the first unlock the selection can read as empty. That is not an erase.
        app.settings.selectedBudgetID = nil
        await link.deliver(.refresh)
        // The settings were read before the unlock, so only a new launch can tell.
        unlocked.trip()
        await link.deliver(.refresh)
        #expect(link.replies == [nil, nil, nil])
        let relaunched = WatchSyncCoordinator(
            appState: app, session: ShortcutsBudgetSession(appState: app, isDeviceLocked: { false }),
            link: link, widgets: WidgetSnapshotCoordinator(), files: files
        )
        defer { withExtendedLifetime(relaunched) {} }
        await link.deliver(.refresh)
        guard case .state(let empty)? = link.replies.last else {
            Issue.record("Missing refresh state")
            return
        }
        #expect(empty.budget == nil)
    }
}
