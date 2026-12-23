import Foundation
import Observation

@MainActor
@Observable
final class AccountCacheState {
    fileprivate(set) var displays: [AccountDisplay]?
    fileprivate(set) var groups: [ActualAccountGroup]?
    @ObservationIgnored fileprivate var displayReads = CacheReadOrder()
    @ObservationIgnored fileprivate var groupReads = CacheReadOrder()
}

/// The repository survives a switch. Each opening orders its two lists independently.
@MainActor
final class AccountWorkflows {
    private unowned let store: LocalFirstActualStore

    init(store: LocalFirstActualStore) {
        self.store = store
    }

    /// Diagnostics and background sync distinguish unread from loaded-empty.
    var cachedAccountDisplays: [AccountDisplay]? { store.session?.accounts.displays }

    func accountDisplays(budgetID: String) -> [AccountDisplay] {
        guard store.isOpen(budgetID: budgetID) else { return [] }
        return cachedAccountDisplays ?? []
    }

    func accountGroups(budgetID: String) -> [ActualAccountGroup] {
        guard store.isOpen(budgetID: budgetID) else { return [] }
        return store.session?.accounts.groups ?? []
    }

    func loadedAccountGroups(budgetID: String) async throws -> [ActualAccountGroup] {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        if opening.accounts.groups == nil {
            try await reloadAccountCaches(in: opening, caches: [.accountGroups])
        }
        guard let groups = opening.accounts.groups else { throw CancellationError() }
        return groups
    }

    func refreshAccountsWithBalances(budgetID: String) async throws {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        try await reloadAccountCaches(in: opening)
    }

    /// Launch warmup keeps each previous value on failure and still tries the other list.
    func reloadAccountCaches(
        in opening: BudgetSession,
        caches: Set<BudgetCache> = [.accounts, .accountGroups],
        bestEffort: Bool = false
    ) async throws {
        let database = opening.database
        let budgetID = opening.budgetID
        let cache = opening.accounts
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
        if caches.contains(.accounts) {
            let ticket = cache.displayReads.begin()
            let accounts: [AccountDisplay]?
            if bestEffort { accounts = try? await AccountSQL.fetchAccountDisplays(in: database) }
            else { accounts = try await AccountSQL.fetchAccountDisplays(in: database) }
            try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
            #if DEBUG
            if let hook = store.testSeams?.readPublicationHook {
                await hook(.accounts)
                try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
            }
            #endif
            if let accounts, cache.displayReads.accept(ticket) { cache.displays = accounts }
        }
        if caches.contains(.accountGroups) {
            let ticket = cache.groupReads.begin()
            let groups: [ActualAccountGroup]?
            if bestEffort { groups = try? await AccountGroupSQL.fetchAccountGroups(in: database) }
            else { groups = try await AccountGroupSQL.fetchAccountGroups(in: database) }
            try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
            #if DEBUG
            if let hook = store.testSeams?.readPublicationHook {
                await hook(.accountGroups)
                try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
            }
            #endif
            if let groups, cache.groupReads.accept(ticket) { cache.groups = groups }
        }
    }

    @discardableResult
    func createAccountAndRefresh(
        budgetID: String,
        name: String,
        offbudget: Bool,
        actionSource: BudgetActionSource = .ui
    ) async throws -> String {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        let accountID = UUID().uuidString
        var builder = LocalFirstSyncMessageBuilder()
        let messages = try await AccountSQL.createAccountMessages(
            accountID: accountID,
            name: name,
            offbudget: offbudget,
            builder: &builder,
            in: opening.database
        )

        let database = opening.database
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
        let change = try await database.commitUserAction(
            messages,
            descriptor: .account(AccountActionDescriptor(name: name, offbudget: offbudget)),
            source: actionSource
        ).change
        if store.ownsSyncSession(database: database, budgetID: budgetID, generation: opening.generation) {
            await store.finishCommittedWrite(database: database, budgetID: budgetID, change: change)
        }
        return accountID
    }

    func createAccountGroupAndRefresh(budgetID: String, name: String) async throws {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        var builder = LocalFirstSyncMessageBuilder()
        let messages = try await AccountGroupSQL.createAccountGroupMessages(
            groupID: UUID().uuidString,
            name: name,
            builder: &builder,
            in: opening.database
        )
        try await commitAccountGroupMessages(messages, in: opening)
    }

    func renameAccountGroupAndRefresh(
        budgetID: String,
        groupID: String,
        name: String
    ) async throws {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        var builder = LocalFirstSyncMessageBuilder()
        let messages = try await AccountGroupSQL.renameAccountGroupMessages(
            groupID: groupID,
            name: name,
            builder: &builder,
            in: opening.database
        )
        try await commitAccountGroupMessages(messages, in: opening)
    }

    func deleteAccountGroupAndRefresh(budgetID: String, groupID: String) async throws {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        var builder = LocalFirstSyncMessageBuilder()
        let messages = try await AccountGroupSQL.deleteAccountGroupMessages(
            groupID: groupID,
            builder: &builder,
            in: opening.database
        )
        try await commitAccountGroupMessages(messages, in: opening)
    }

    func moveAccountToGroupAndRefresh(
        budgetID: String,
        accountID: String,
        groupID: String?
    ) async throws {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        var builder = LocalFirstSyncMessageBuilder()
        let messages = try await AccountGroupSQL.moveAccountToGroupMessages(
            accountID: accountID,
            groupID: groupID,
            builder: &builder,
            in: opening.database
        )
        try await commitAccountGroupMessages(messages, in: opening)
    }

    func moveAccountGroupAndRefresh(
        budgetID: String,
        groupID: String,
        beforeGroupID: String?
    ) async throws {
        let opening = try BudgetSession.require(store.session, for: budgetID)
        var builder = LocalFirstSyncMessageBuilder()
        let messages = try await AccountGroupSQL.moveAccountGroupMessages(
            groupID: groupID,
            beforeGroupID: beforeGroupID,
            builder: &builder,
            in: opening.database
        )
        try await commitAccountGroupMessages(messages, in: opening)
    }

    private func commitAccountGroupMessages(
        _ messages: [ActualSyncDecodedMessage], in opening: BudgetSession
    ) async throws {
        let database = opening.database
        let budgetID = opening.budgetID
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
        guard !messages.isEmpty else { return }
        let change = try await database.commitLocalSyncMessagesAndEnqueue(messages).change
        if store.ownsSyncSession(database: database, budgetID: budgetID, generation: opening.generation) {
            await store.finishCommittedWrite(database: database, budgetID: budgetID, change: change)
        }
    }
}

extension AccountWorkflows: AccountRepositoryProtocol { }

extension AccountWorkflows: BudgetCacheOwner {
    func invalidateCaches(_ caches: Set<BudgetCache>, in opening: BudgetSession) {
        if caches.contains(.accounts) {
            opening.accounts.displayReads.invalidate()
            opening.accounts.displays = nil
        }
        if caches.contains(.accountGroups) {
            opening.accounts.groupReads.invalidate()
            opening.accounts.groups = nil
        }
    }

    /// Re-reads the stale account caches whether or not a screen loaded them.
    func refreshCaches(
        _ caches: Set<BudgetCache>,
        after change: BudgetDataChange,
        database: BudgetDatabase,
        budgetID: String
    ) async throws {
        guard let opening = store.session else { throw CancellationError() }
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
        try await reloadAccountCaches(in: opening, caches: caches)
    }
}
