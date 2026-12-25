import Foundation
import UIKit

enum BudgetCommandAccess: Sendable {
    case shortcuts, watch

    func allowed(by settings: AppSettings) -> Bool {
        self == .watch || settings.shortcutsEnabled
    }
}

@MainActor
final class ShortcutsBudgetSession {
    private let appState: AppState
    let isDeviceLocked: @MainActor () -> Bool
    private var sawUnreadableSelection = false
    private var isWriting = false
    private var writeWaiters: [WriteWaiter] = []

    private struct WriteWaiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, any Error>
    }

    /// Number of writes currently waiting behind the active one.
    var queuedWriteCount: Int { writeWaiters.count }

    /// Complete-class protected data goes away shortly after the device locks,
    /// so its absence is the public signal that the device is locked.
    init(
        appState: AppState,
        isDeviceLocked: @escaping @MainActor () -> Bool = { !UIApplication.shared.isProtectedDataAvailable }
    ) {
        self.appState = appState
        self.isDeviceLocked = isDeviceLocked
    }

    func requireEnabled() throws {
        guard appState.settings.shortcutsEnabled else {
            throw ShortcutsError.shortcutsDisabled
        }
    }

    /// Whether an add-only action must ask the user to unlock before touching
    /// the budget. Those actions are `.alwaysAllowed` because the system reads
    /// the policy from build-time metadata, so the setting is enforced here.
    func needsUnlockToLog() throws -> Bool {
        try requireEnabled()
        return isDeviceLocked() && !appState.settings.shortcutsLockedLoggingEnabled
    }

    /// Only the selection spans a question. A restore can replace the opening
    /// while Siri waits, but a different selection must never receive the answer.
    func prepare<Input: Sendable>(
        resolving input: @MainActor () async throws -> Input,
        unlockToLog: (@MainActor () async throws -> Void)? = nil
    ) async throws -> (PreparedBudget, Input) {
        try requireEnabled()
        let selection = ShortcutSelection(appState.settings)
        let revision = appState.budgetSelectionGeneration.current
        let value = try await input()
        try Task.checkCancellation()
        let request = request()
        guard request.selection == selection,
              appState.budgetSelectionGeneration.isCurrent(revision, requiringNotCancelled: false)
        else { throw ShortcutsError.budgetBusy }
        if let unlockToLog, try needsUnlockToLog() {
            try await unlockToLog()
            guard try !needsUnlockToLog() else { throw ShortcutsError.deviceLocked }
        }
        return (try await prepare(request), value)
    }

    private struct Request: Sendable {
        let selection: ShortcutSelection
        let generation: Int
        let awaitingFirstUnlock: Bool
    }

    private func request() -> Request {
        let settings = appState.settings
        return Request(
            selection: ShortcutSelection(settings), generation: appState.localFirstStore.budgetSessionGeneration,
            awaitingFirstUnlock: !appState.localFirstStore.hasOpenBudget
                && !settings.shortcutsLockedLoggingEnabled && isDeviceLocked()
        )
    }

    /// Before the first unlock after a restart the settings can read as if no budget were
    /// selected. They are read once per launch, so the doubt outlasts the unlock.
    func isSelectionUnreadable() -> Bool {
        guard appState.settings.selectedBudgetID == nil else {
            sawUnreadableSelection = false
            return false
        }
        if isDeviceLocked() { sawUnreadableSelection = true }
        return sawUnreadableSelection
    }

    @discardableResult
    func prepare(access: BudgetCommandAccess = .shortcuts, matching budgetID: String? = nil) async throws -> PreparedBudget {
        let input = request()
        if let budgetID, input.selection.budgetID != budgetID { throw ShortcutsError.noBudgetSelected }
        return try await prepare(input, access: access)
    }

    private func prepare(_ request: Request, access: BudgetCommandAccess = .shortcuts) async throws -> PreparedBudget {
        if access == .shortcuts { try requireEnabled() }
        let settings = appState.settings
        let store = appState.localFirstStore
        guard request.selection == ShortcutSelection(settings)
        else { throw ShortcutsError.budgetBusy }
        guard appState.setupPhase != .needsConnection,
              let budgetID = settings.selectedBudgetID, !budgetID.isEmpty else {
            throw ShortcutsError.noBudgetSelected
        }

        let generation: Int
        if store.isOpen(budgetID: budgetID) {
            generation = store.budgetSessionGeneration
            // A cold foreground restore installs exactly one generation. Closing
            // or replacing it advances the generation again, even for the same file.
            guard generation == request.generation || (
                request.awaitingFirstUnlock && !isDeviceLocked() && generation == request.generation &+ 1
                    && store.session?.cloudFileID == request.selection.fileID
            ) else { throw ShortcutsError.budgetBusy }
        } else {
            guard request.generation == store.budgetSessionGeneration, !store.hasOpenBudget else { throw ShortcutsError.budgetBusy }
            guard let budget = reconstructedBudget(budgetID: budgetID, settings: settings) else {
                throw ShortcutsError.noBudgetSelected
            }
            let transitions = appState.budgetSessionTransitions
            let joining = transitions.isTransitionInFlight
            let opened = await transitions.run(.intent, budgetID: budgetID) { [appState] () -> Result<Int, ShortcutsError> in
                guard request.selection == ShortcutSelection(appState.settings), access.allowed(by: appState.settings)
                else { return .failure(.budgetBusy) }
                if joining, store.isOpen(budgetID: budgetID) {
                    guard store.budgetSessionGeneration == request.generation &+ 1 else { return .failure(.budgetBusy) }
                    return .success(store.budgetSessionGeneration)
                }
                guard !store.hasOpenBudget else { return .failure(.budgetBusy) }
                do {
                    guard try await store.openCachedBudget(budget, expectedGeneration: request.generation),
                          store.isOpen(budgetID: budgetID) else { return .failure(.budgetFileMissing) }
                    return .success(store.budgetSessionGeneration)
                } catch {
                    return .failure(ShortcutsError.mapping(error, fallback: .budgetFileMissing))
                }
            }
            guard let opened else { throw ShortcutsError.budgetBusy }
            generation = try opened.get()
        }
        guard generation == store.budgetSessionGeneration else { throw ShortcutsError.budgetBusy }
        // A concurrent open installs the session before seeding its first month.
        let currency: BudgetCurrency
        if let loaded = store.cachedBudgetMonth(budgetID: budgetID) {
            currency = loaded.currency
        } else {
            do {
                currency = try await store.readBudgetMonth(budgetID: budgetID, month: WidgetMonthID.current()).currency
            } catch {
                throw ShortcutsError.mapping(error)
            }
        }
        let prepared = PreparedBudget(
            budgetID: budgetID, store: store,
            currency: currency, generation: generation,
            selection: request.selection, appState: appState, access: access
        )
        try prepared.requireCurrent()
        return prepared
    }

    func withExclusiveWrite<T: Sendable>(
        in context: PreparedBudget? = nil,
        _ work: @MainActor (PreparedBudget) async throws -> T
    ) async throws -> T {
        let prepared: PreparedBudget
        if let context { prepared = context } else { prepared = try await prepare() }
        try await acquireWrite()
        defer { finishWrite() }
        try prepared.requireCurrent()
        do {
            return try await work(prepared)
        } catch {
            throw ShortcutsError.mapping(error)
        }
    }

    func enqueueRoute(_ route: AppRoute, in prepared: PreparedBudget? = nil) throws {
        try prepared?.requireCurrent()
        try requireEnabled()
        appState.routeCoordinator.enqueue(route)
        switch route {
        case .tab(let tab):
            appState.accountNavigationPath = []
            appState.selectedTab = tab
        case .spendingSearch:
            appState.accountNavigationPath = []
            appState.selectedTab = .spending
        case .account:
            appState.selectedTab = .accounts
        case .category, .uncategorized, .history, .settings:
            appState.selectedTab = .budget
        case .newTransaction, .sharedTransaction:
            break
        }
    }

    /// Returns owning the write lock, or throws without owning it when the
    /// task is cancelled while queued.
    private func acquireWrite() async throws {
        guard isWriting else {
            isWriting = true
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    writeWaiters.append(WriteWaiter(id: id, continuation: continuation))
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancelQueuedWrite(id) }
        }
    }

    private func cancelQueuedWrite(_ id: UUID) {
        guard let index = writeWaiters.firstIndex(where: { $0.id == id }) else { return }
        writeWaiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }

    /// Ownership passes straight to the next waiter, so `isWriting` stays true
    /// across the hand-off and a newly arriving write cannot jump the queue.
    private func finishWrite() {
        guard !writeWaiters.isEmpty else {
            isWriting = false
            return
        }
        writeWaiters.removeFirst().continuation.resume()
    }

    func accounts(includeClosed: Bool, matching query: String? = nil) async throws -> [AccountEntity] {
        try await prepare().accounts(includeClosed: includeClosed, matching: query)
    }

    func categories(
        includeHidden: Bool,
        includeIncome: Bool? = nil,
        matching query: String? = nil,
        month preferredMonth: String? = nil
    ) async throws -> [CategoryEntity] {
        try await prepare().categories(includeHidden: includeHidden, includeIncome: includeIncome, matching: query, month: preferredMonth)
    }

    func payees(includeTransfers: Bool, matching query: String? = nil) async throws -> [PayeeEntity] {
        try await prepare().payees(includeTransfers: includeTransfers, matching: query)
    }

    func months(matching query: String? = nil) async throws -> [BudgetMonthEntity] {
        let month = try await loadedMonth()
        return month.availableMonths.compactMap { monthID in
            let entity = BudgetMonthEntity.make(monthID: monthID)
            if let query {
                let matchesID = ShortcutEntityMatching.name(monthID, matches: query)
                let matchesName = ShortcutEntityMatching.name(entity.name, matches: query)
                guard matchesID || matchesName else {
                    return nil
                }
            }
            return entity
        }
    }

    func loadedMonth(preferred: String? = nil) async throws -> LoadedBudgetMonth {
        try await prepare().loadedMonth(preferred: preferred)
    }

    private func reconstructedBudget(budgetID: String, settings: AppSettings) -> ActualBudget? {
        ActualBudget.resolved(
            budgetID: budgetID,
            selectedBudget: appState.selectedBudget,
            budgets: appState.budgets,
            settings: settings
        )
    }
}

enum ShortcutEntityMatching {
    static func name(_ name: String, matches query: String) -> Bool {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else {
            return true
        }
        return name.localizedStandardContains(needle)
    }
}

/// The selection is captured before an intent can suspend for authentication.
/// A cold open replaces its initial generation with the coordinated open's ticket.
struct ShortcutSelection: Equatable, Sendable {
    let budgetID: String?
    let fileID: String?
    let groupID: String?
    let serverURL: String

    init(_ settings: AppSettings) {
        budgetID = settings.selectedBudgetID
        fileID = settings.selectedLocalFirstFileID
        groupID = settings.selectedLocalFirstGroupID
        serverURL = settings.localFirstServerURLString
    }
}

@MainActor
struct PreparedBudget {
    let budgetID: String
    let store: LocalFirstActualStore
    nonisolated let currency: BudgetCurrency
    let generation: Int
    let selection: ShortcutSelection
    let appState: AppState
    let access: BudgetCommandAccess

    func requireCurrent() throws {
        guard !Task.isCancelled, access.allowed(by: appState.settings),
              selection == ShortcutSelection(appState.settings),
              !appState.budgetSessionTransitions.isReplacingSession(of: budgetID),
              let opening = store.session,
              store.ownsSyncSession(database: opening.database, budgetID: budgetID, generation: generation)
        else { throw ShortcutsError.budgetBusy }
    }

    func minorUnits(from amount: ShortcutMoney.Input) throws -> Int {
        try requireCurrent()
        return try ShortcutMoney.minorUnits(from: amount.resolved(in: currency), currency: currency)
    }

    private func accountDisplays() async throws -> [AccountDisplay] {
        try requireCurrent()
        if store.accounts.cachedAccountDisplays == nil {
            guard let opening = store.session else { throw ShortcutsError.budgetBusy }
            try await store.accounts.reloadAccountCaches(in: opening, caches: [.accounts])
            try requireCurrent()
        }
        guard let displays = store.accounts.cachedAccountDisplays else { throw ShortcutsError.budgetBusy }
        return displays
    }

    func accountForLogging(id: String?) async throws -> ActualAccount {
        let displays = try await accountDisplays()
        if let id {
            guard let account = displays.first(where: { $0.id == id })?.account else { throw ShortcutsError.accountNotFound }
            guard !account.closed else { throw ShortcutsError.accountClosed }
            return account
        }
        let defaultID = appState.defaultAccountID(forBudgetID: budgetID)
        if let account = AccountListLayout.openDefault(in: displays, id: defaultID) { return account }

        let groups = try await store.accounts.loadedAccountGroups(budgetID: budgetID)
        try requireCurrent()
        guard let currentDisplays = store.accounts.cachedAccountDisplays else { throw ShortcutsError.budgetBusy }
        guard let account = AccountListLayout.firstOpenAccount(
            displays: currentDisplays, groups: groups,
            preferredIDs: appState.settings.accountOrderByBudgetID[budgetID] ?? []
        ) else { throw ShortcutsError.defaultAccountMissing }
        return account
    }

    func accounts(includeClosed: Bool, matching query: String? = nil) async throws -> [AccountEntity] {
        try await accountDisplays().compactMap { display in
            if !includeClosed, display.account.closed {
                return nil
            }
            if let query, !ShortcutEntityMatching.name(display.account.name, matches: query) {
                return nil
            }
            return AccountEntity.make(from: display, currency: currency)
        }
    }

    func categories(
        includeHidden: Bool,
        includeIncome: Bool? = nil,
        matching query: String? = nil,
        month preferredMonth: String? = nil
    ) async throws -> [CategoryEntity] {
        let month = try await loadedMonth(preferred: preferredMonth)
        return Self.categories(in: month, includeHidden: includeHidden, includeIncome: includeIncome, matching: query)
    }

    static func categories(
        in month: LoadedBudgetMonth, includeHidden: Bool = true, includeIncome: Bool? = true,
        matching query: String? = nil
    ) -> [CategoryEntity] {
        return month.month.categoryGroups.flatMap { group in
            group.categories.map { (group, $0) }
        }.compactMap { group, category in
            let isHidden = BudgetCategoryVisibility.isEffectivelyHidden(category: category, group: group)
            if !includeHidden, isHidden {
                return nil
            }
            if !(includeIncome ?? month.isTrackingBudget), category.isIncome {
                return nil
            }
            if let query, !ShortcutEntityMatching.name(category.name, matches: query) {
                return nil
            }
            return CategoryEntity.make(
                from: category,
                groupName: group.name,
                currency: month.currency,
                isHidden: isHidden,
                isTrackingBudget: month.isTrackingBudget
            )
        }
    }

    func payees(includeTransfers: Bool, matching query: String? = nil) async throws -> [PayeeEntity] {
        try requireCurrent()
        if store.payees.cachedPayeeManagementSnapshot(budgetID: budgetID) == nil {
            try await store.payees.refreshPayeeManagementSnapshot(budgetID: budgetID)
            try requireCurrent()
        }
        let payees = store.payees.cachedPayeeManagementSnapshot(budgetID: budgetID)?.payees ?? []
        return payees.compactMap { payee in
            if !includeTransfers, payee.isTransfer {
                return nil
            }
            if let query, !ShortcutEntityMatching.name(payee.displayName, matches: query) {
                return nil
            }
            return PayeeEntity.make(from: payee)
        }
    }

    func loadedMonth(preferred: String? = nil) async throws -> LoadedBudgetMonth {
        try requireCurrent()
        let selected = preferred ?? store.session?.budgetMonth.loaded?.selectedMonth
            ?? WidgetMonthID.current()
        let loaded = try await store.readBudgetMonth(budgetID: budgetID, month: selected)
        try requireCurrent()
        return loaded
    }

    func account(id: String, includeClosed: Bool = true) async throws -> AccountEntity {
        let accounts = try await accounts(includeClosed: includeClosed)
        guard let account = accounts.first(where: { $0.id == id }) else {
            throw ShortcutsError.accountNotFound
        }
        return account
    }

    func transaction(id: String) async throws -> TransactionEntity {
        let original = try await actualTransaction(id: id)
        let maps = try await nameMaps(for: original)
        guard let entity = TransactionEntity.make(from: original, maps: maps, currency: currency) else {
            throw ShortcutsError.transactionNotFound
        }
        return entity
    }

    func actualTransaction(id: String) async throws -> ActualTransaction {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw ShortcutsError.transactionNotFound
        }
        try requireCurrent()
        let row = try await store.transactions.fetchTransaction(
            budgetID: budgetID,
            id: trimmed
        )
        try requireCurrent()
        guard let match = row else {
            throw ShortcutsError.transactionNotFound
        }
        return match
    }

    func nameMaps(for transaction: ActualTransaction) async throws -> TransactionNameMaps {
        try requireCurrent()
        try await store.transactions.refreshTransactions(
            budgetID: budgetID,
            scope: .account(transaction.account),
            query: TransactionFeedQuery()
        )
        try requireCurrent()
        if let loaded = store.transactions.cachedTransactions(
            budgetID: budgetID,
            scope: .account(transaction.account),
            query: TransactionFeedQuery()
        ) {
            return TransactionNameMaps(loaded)
        }
        return TransactionNameMaps(
            accountNames: [:],
            categoryNames: [:],
            payeeNames: [:],
            transferPayeeIDs: []
        )
    }

    func transferPayee(forAccountID accountID: String) async throws -> PayeeEntity {
        let payees = try await payees(includeTransfers: true)
        guard let payee = payees.first(where: { $0.transferAccountID == accountID }) else {
            throw ShortcutsError.transferDestinationMissing
        }
        return payee
    }
}
