import Foundation

/// Accounts on the store: the account and account-group reads and their
/// reload, creating an account and the account-group writes. The store owns
/// it; the account caches stay on the store, which publishes them.
@MainActor
final class AccountWorkflows {
    // The store creates this lazily and keeps it for its whole life, so the
    // store outlives every holder of it.
    private unowned let store: LocalFirstActualStore

    init(store: LocalFirstActualStore) {
        self.store = store
    }

    func accountDisplays(budgetID: String) -> [AccountDisplay] {
        store.accountsByBudget[budgetID] ?? []
    }

    func accountGroups(budgetID: String) -> [ActualAccountGroup] {
        store.accountGroupsByBudget[budgetID] ?? []
    }

    func refreshAccountsWithBalances(budgetID: String) async throws {
        let database = try store.requireDatabase(for: budgetID)
        try await reloadAccountCaches(database: database, budgetID: budgetID)
    }

    /// Re-reads `caches` (accounts, account groups or both). `bestEffort`
    /// keeps a cache's previous value when its read fails, for launch warmup.
    func reloadAccountCaches(
        database: BudgetDatabase,
        budgetID: String,
        caches: Set<BudgetCache> = [.accounts, .accountGroups],
        bestEffort: Bool = false
    ) async throws {
        let generation = store.budgetSessionGeneration
        if caches.contains(.accounts) {
            let accounts: [AccountDisplay]?
            if bestEffort { accounts = try? await AccountSQL.fetchAccountDisplays(in: database) }
            else { accounts = try await AccountSQL.fetchAccountDisplays(in: database) }
            #if DEBUG
            if bestEffort { await store.testSeams?.launchWarmupSuspension?() }
            #endif
            try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
            if let accounts { store.accountsByBudget[budgetID] = accounts }
        }
        if caches.contains(.accountGroups) {
            let groups: [ActualAccountGroup]?
            if bestEffort { groups = try? await AccountGroupSQL.fetchAccountGroups(in: database) }
            else { groups = try await AccountGroupSQL.fetchAccountGroups(in: database) }
            try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
            if let groups { store.accountGroupsByBudget[budgetID] = groups }
        }
    }

    @discardableResult
    func createAccountAndRefresh(
        budgetID: String,
        name: String,
        offbudget: Bool,
        actionSource: BudgetActionSource = .ui
    ) async throws -> String {
        let database = try store.requireDatabase(for: budgetID)
        let accountID = UUID().uuidString
        var builder = LocalFirstSyncMessageBuilder()
        let messages = try await AccountSQL.createAccountMessages(
            accountID: accountID,
            name: name,
            offbudget: offbudget,
            builder: &builder,
            in: database
        )

        let change = try await database.commitUserAction(
            messages,
            descriptor: .account(AccountActionDescriptor(name: name, offbudget: offbudget)),
            source: actionSource
        ).change
        await store.finishCommittedWrite(database: database, budgetID: budgetID, change: change)
        return accountID
    }

    func createAccountGroupAndRefresh(budgetID: String, name: String) async throws {
        let database = try store.requireDatabase(for: budgetID)
        var builder = LocalFirstSyncMessageBuilder()
        let messages = try await AccountGroupSQL.createAccountGroupMessages(
            groupID: UUID().uuidString,
            name: name,
            builder: &builder,
            in: database
        )
        try await commitAccountGroupMessages(
            messages,
            database: database,
            budgetID: budgetID
        )
    }

    func renameAccountGroupAndRefresh(
        budgetID: String,
        groupID: String,
        name: String
    ) async throws {
        let database = try store.requireDatabase(for: budgetID)
        var builder = LocalFirstSyncMessageBuilder()
        let messages = try await AccountGroupSQL.renameAccountGroupMessages(
            groupID: groupID,
            name: name,
            builder: &builder,
            in: database
        )
        try await commitAccountGroupMessages(
            messages,
            database: database,
            budgetID: budgetID
        )
    }

    func deleteAccountGroupAndRefresh(budgetID: String, groupID: String) async throws {
        let database = try store.requireDatabase(for: budgetID)
        var builder = LocalFirstSyncMessageBuilder()
        let messages = try await AccountGroupSQL.deleteAccountGroupMessages(
            groupID: groupID,
            builder: &builder,
            in: database
        )
        try await commitAccountGroupMessages(
            messages,
            database: database,
            budgetID: budgetID
        )
    }

    func moveAccountToGroupAndRefresh(
        budgetID: String,
        accountID: String,
        groupID: String?
    ) async throws {
        let database = try store.requireDatabase(for: budgetID)
        var builder = LocalFirstSyncMessageBuilder()
        let messages = try await AccountGroupSQL.moveAccountToGroupMessages(
            accountID: accountID,
            groupID: groupID,
            builder: &builder,
            in: database
        )
        try await commitAccountGroupMessages(
            messages,
            database: database,
            budgetID: budgetID
        )
    }

    func moveAccountGroupAndRefresh(
        budgetID: String,
        groupID: String,
        beforeGroupID: String?
    ) async throws {
        let database = try store.requireDatabase(for: budgetID)
        var builder = LocalFirstSyncMessageBuilder()
        let messages = try await AccountGroupSQL.moveAccountGroupMessages(
            groupID: groupID,
            beforeGroupID: beforeGroupID,
            builder: &builder,
            in: database
        )
        try await commitAccountGroupMessages(
            messages,
            database: database,
            budgetID: budgetID
        )
    }

    private func commitAccountGroupMessages(
        _ messages: [ActualSyncDecodedMessage],
        database: BudgetDatabase,
        budgetID: String
    ) async throws {
        guard !messages.isEmpty else {
            return
        }
        let change = try await database.commitLocalSyncMessagesAndEnqueue(messages).change
        await store.finishCommittedWrite(database: database, budgetID: budgetID, change: change)
    }
}

extension AccountWorkflows: AccountRepositoryProtocol { }

extension AccountWorkflows: BudgetCacheOwner {
    /// Re-reads the stale account caches whether or not a screen loaded them.
    func refreshCaches(
        _ caches: Set<BudgetCache>,
        after change: BudgetDataChange,
        database: BudgetDatabase,
        budgetID: String
    ) async throws {
        try await reloadAccountCaches(database: database, budgetID: budgetID, caches: caches)
    }
}
