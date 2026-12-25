import Foundation
import Observation
import WidgetKit

struct WidgetFinancialPublicationGate {
    private var generation = 0
    private(set) var activeGeneration: Int?

    var isActive: Bool { activeGeneration != nil }

    mutating func begin() -> Int {
        if let activeGeneration { return activeGeneration }
        generation &+= 1
        activeGeneration = generation
        return generation
    }

    mutating func end() {
        activeGeneration = nil
    }

    func accepts(_ candidate: Int) -> Bool {
        activeGeneration == candidate
    }
}

/// Publishes a current-budget display snapshot into the App Group container
/// so widget extensions can render without opening SQLite.
@MainActor
final class WidgetSnapshotCoordinator {
    static let shared = WidgetSnapshotCoordinator()

    var onPublication: (@MainActor (WidgetSnapshot?) -> Void)?
    private weak var appState: AppState?
    private var snapshotStore: WidgetSnapshotStore
    private var isArmed = false
    private var financialPublicationGate = WidgetFinancialPublicationGate()
    private var publicationGeneration = OperationGeneration()
    private(set) var publishTask: Task<Void, Never>?
    private let themeStore: WidgetThemeStore
    private let reloadAllTimelines: () -> Void
    /// A burst of revisions collapses into one read and write after this quiet period.
    private let publishDelay: Duration
    /// Returns nil when the budget is not ready to publish (setup incomplete or not open).
    private let loadSource: @MainActor (AppState, String) async throws -> WidgetBudgetSource?
    /// What this process last wrote (or found on disk once), so a revision does not
    /// re-read and re-decode the file just to compare it. Nil means no saved snapshot.
    private var lastWritten: WidgetSnapshot?
    private var hasSeededLastWritten = false
    #if DEBUG
    var beforePromotion: (@MainActor () async -> Void)?
    #endif
    /// A staged snapshot must never cross an erase.
    private var clearEpoch = 0
    private var observedFinancialInputs: FinancialInputs?

    init(
        snapshotStore: WidgetSnapshotStore = .live,
        themeStore: WidgetThemeStore = .live,
        publishDelay: Duration = .milliseconds(300),
        reloadAllTimelines: @escaping () -> Void = { WidgetCenter.shared.reloadAllTimelines() },
        loadSource: @escaping @MainActor (AppState, String) async throws -> WidgetBudgetSource? = { appState, budgetID in
            guard appState.setupPhase == .ready,
                  appState.localFirstStore.isOpen(budgetID: budgetID) else { return nil }
            return try await appState.localFirstStore.widgetSource.fetchWidgetSource(budgetID: budgetID)
        }
    ) {
        self.snapshotStore = snapshotStore
        self.themeStore = themeStore
        self.publishDelay = publishDelay
        self.reloadAllTimelines = reloadAllTimelines
        self.loadSource = loadSource
    }

    func configure(appState: AppState, snapshotStore: WidgetSnapshotStore = .live) {
        _ = publicationGeneration.begin()
        publishTask?.cancel()
        self.appState = appState
        self.snapshotStore = snapshotStore
        lastWritten = nil
        hasSeededLastWritten = false
        guard !isArmed else {
            return
        }
        snapshotStore.removeAbandonedStages()
        isArmed = true
        armTheme()
        refresh()
    }

    private func armTheme() {
        guard let appState else { return }
        let appearance = withObservationTracking {
            appState.settings.appearance
        } onChange: { [weak self] in
            Task { @MainActor in self?.armTheme() }
        }
        if themeStore.saveIfChanged(appearance) {
            reloadAllTimelines()
        }
    }

    /// What the financial snapshot depends on. The change revision covers the
    /// month, the accounts and the recent transactions the widgets show.
    private struct FinancialInputs: Equatable {
        let budgetID: String?
        let budgetName: String?
        let randomized: Bool
        let openingGeneration: Int?
        let changeRevision: UInt64?

        @MainActor init(_ appState: AppState) {
            budgetID = appState.settings.selectedBudgetID
            budgetName = appState.settings.selectedBudgetName
            randomized = appState.settings.randomizedDisplayValuesEnabled
            openingGeneration = appState.localFirstStore.widgetSource.publicationOpening
            changeRevision = appState.dataRevision(of: [.budgetMonth, .accounts, .transactionFeeds])
        }
    }

    private func armFinancialObservation(generation: Int) {
        guard financialPublicationGate.accepts(generation), let appState else { return }
        observedFinancialInputs = withObservationTracking {
            FinancialInputs(appState)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, let appState = self.appState,
                      self.financialPublicationGate.accepts(generation) else { return }
                // A change to a table the widgets do not read publishes too.
                if FinancialInputs(appState) != self.observedFinancialInputs { self.refresh() }
                self.armFinancialObservation(generation: generation)
            }
        }
    }

    /// Widget finance reads stay dormant until the Budget host reports its first
    /// frame. This prevents setup observation from competing with launch seeding.
    func beginFinancialPublication() {
        let wasActive = financialPublicationGate.isActive
        let generation = financialPublicationGate.begin()
        if !wasActive {
            armFinancialObservation(generation: generation)
        }
        refresh()
    }

    func endFinancialPublication() {
        financialPublicationGate.end()
        _ = publicationGeneration.begin()
        publishTask?.cancel()
        publishTask = nil
        refresh()
    }

    /// Removes the saved snapshot now and invalidates any in-flight publish, so
    /// sign-out never waits on the asynchronous observation path.
    func clearSnapshot() {
        _ = publicationGeneration.begin()
        publishTask?.cancel()
        publishTask = nil
        removeSnapshot()
    }

    func refresh() {
        let generation = publicationGeneration.begin()
        publishTask?.cancel()
        publishTask = Task { @MainActor [weak self, publishDelay] in
            do {
                try await Task.sleep(for: publishDelay)
            } catch {
                return // Superseded by a newer revision inside the quiet period.
            }
            await self?.publish(generation: generation)
        }
    }

    /// Completes once the newest scheduled publication has finished or been superseded.
    func waitForPendingPublication() async {
        await publishTask?.value
    }

    private func publish(generation: Int) async {
        guard let appState, publicationGeneration.isCurrent(generation, requiringNotCancelled: true) else { return }
        let inputs = FinancialInputs(appState)
        guard let budgetID = inputs.budgetID, !budgetID.isEmpty else {
            removeSnapshot()
            return
        }
        await seedLastWritten(generation: generation)
        guard publicationGeneration.isCurrent(generation, requiringNotCancelled: true),
              FinancialInputs(appState) == inputs else { return }
        if let previous = lastWritten,
           previous.budgetID != budgetID || previous.privacyEnabled != inputs.randomized {
            removeSnapshot()
        }
        guard let gate = financialPublicationGate.activeGeneration else { return }
        let epoch = clearEpoch
        func isCurrent() -> Bool {
            publicationGeneration.isCurrent(generation, requiringNotCancelled: true)
                && financialPublicationGate.accepts(gate) && clearEpoch == epoch
                && FinancialInputs(appState) == inputs
        }
        do {
            guard let source = try await loadSource(appState, budgetID), isCurrent() else { return }
            let snapshot = WidgetFinancialSnapshotBuilder.make(
                source: source, budgetID: budgetID, budgetName: inputs.budgetName ?? "",
                privacyEnabled: inputs.randomized
            )
            if lastWritten?.hasSameDisplayContent(as: snapshot) == true {
                onPublication?(snapshot)
                return
            }
            let staged = try await snapshotStore.stageOffMain(snapshot)
            defer { staged.discard() }
            #if DEBUG
            await beforePromotion?()
            #endif
            guard isCurrent() else { return }
            try staged.promote()
            lastWritten = snapshot
            reloadAllTimelines()
            onPublication?(snapshot)
        } catch {
            // Keep the last good snapshot on a transient read or write failure.
        }
    }

    /// Reads the saved file once per store, off the main thread.
    private func seedLastWritten(generation: Int) async {
        guard !hasSeededLastWritten else { return }
        let store = snapshotStore
        let saved = await store.loadOffMain()
        guard !hasSeededLastWritten, publicationGeneration.isCurrent(generation, requiringNotCancelled: true) else { return }
        lastWritten = saved
        hasSeededLastWritten = true
    }

    private func removeSnapshot() {
        clearEpoch &+= 1
        lastWritten = nil
        hasSeededLastWritten = true
        onPublication?(nil)
        if snapshotStore.clear() {
            reloadAllTimelines()
        }
    }
}
