import Foundation
import GRDB
import Observation
import Testing
@testable import Actualist

/// After a change, each cache on the store holds what the database holds.
@MainActor
struct CacheCoherenceStoreTests {
    private typealias Bundle = LocalFirstActualStoreTests.OpenedWritableStoreBundle
    private static let budgetID = "group-1"

    enum Change: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case remoteRuleEdit = "a remote rule edit refreshes the rules"
        case remoteFilterEdit = "a remote saved-filter edit refreshes the saved filters"
        case payeeRenameUndo = "undoing a payee rename refreshes the payees"
        case accountCreate = "creating an account refreshes the payees"
        case transactionDelete = "deleting a transaction refreshes the payees"
        case payeeMerge = "merging payees refreshes the rules"
        case learnedCategoryUndo = "undoing a learned category refreshes the rules"
        case categoryNote = "a category note refreshes the template browser"

        var testDescription: String { rawValue }
    }

    private enum CacheValue: Equatable {
        /// Conditions and actions get a new `id` on every read, so rules compare by these fields.
        case rules([String])
        case payees(PayeeManagementSnapshot)
        case filterNames([String])
        /// Template drafts default to the current date, so the browser compares by each category's lock.
        case templateLocks([String: BudgetTemplateCategoryLock])
        case missing
    }

    private static let fixtureSQL = """
        CREATE TABLE preferences (id TEXT PRIMARY KEY, value TEXT, tombstone INTEGER);
        CREATE TABLE notes (id TEXT PRIMARY KEY, note TEXT);
        CREATE TABLE rules (id TEXT PRIMARY KEY, stage TEXT, conditions TEXT, actions TEXT, conditions_op TEXT, tombstone INTEGER);
        CREATE TABLE transaction_filters (
            id TEXT PRIMARY KEY, name TEXT, conditions TEXT, conditions_op TEXT, tombstone INTEGER
        );
        INSERT INTO transaction_filters VALUES (
            'filter', 'Before', '[{"field":"account","op":"is","value":"checking","type":"id"}]', 'and', 0
        );
        ALTER TABLE payees ADD COLUMN learn_categories INTEGER DEFAULT 1;
        ALTER TABLE categories ADD COLUMN template_settings TEXT;
        INSERT INTO payees (id, name, tombstone) VALUES ('cafe-a', 'Cafe A', 0), ('cafe-b', 'Cafe B', 0);
        INSERT INTO payee_mapping VALUES ('cafe-a', 'cafe-a'), ('cafe-b', 'cafe-b');
        INSERT INTO rules VALUES (
            'rule', NULL,
            '[{"field":"description","op":"is","value":"cafe-a","type":"id"}]',
            '[{"field":"category","op":"set","value":"groceries","type":"id"}]', 'and', 0
        );
        INSERT INTO transactions (id, acct, date, amount, category, tombstone, description, cleared, is_parent) VALUES
            ('hist-1', 'savings', 20260301, -900, 'groceries', 0, 'coffee', 1, 0),
            ('hist-2', 'savings', 20260302, -800, 'groceries', 0, 'coffee', 1, 0),
            ('edit-1', 'savings', 20260305, -700, NULL, 0, 'coffee', 0, 0);
        """

    @Test(arguments: Change.allCases)
    func theStoreCacheMatchesTheDatabaseAfter(_ change: Change) async throws {
        let server = MerkleAwareSyncTransport()
        let bundle = try await LocalFirstActualStoreTests().makeOpenedWritableStoreBundle(
            syncTransportFactory: { _ in server }, additionalFixtureSQL: Self.fixtureSQL
        )
        let store = bundle.store
        let database = try store.requireDatabase(for: Self.budgetID)
        try await prepare(change, store: store)
        let openList: (RulesListViewModel, AppState)?
        if change == .learnedCategoryUndo {
            let appState = try LocalFirstActualStoreTests().makeAppState(for: bundle)
            let model = RulesListViewModel()
            await model.load(scope: .all, using: appState)
            openList = (model, appState)
        } else {
            try await store.rules.refreshRules(budgetID: Self.budgetID)
            openList = nil
        }
        try await store.payees.refreshPayeeManagementSnapshot(budgetID: Self.budgetID)
        let savedFilters = SavedTransactionFiltersPresentation()
        if change == .remoteFilterEdit {
            let appState = try LocalFirstActualStoreTests().makeAppState(for: bundle)
            savedFilters.present(viewModel: AccountTransactionsViewModel(scope: .spending), appState: appState)
            let sheet = try #require(savedFilters.coordinator)
            await sheet.load()
            let filter = try #require(sheet.filters.first)
            #expect(filter.queryConditions == [.account(.equals("checking"))])
            sheet.beginRename(filter)
            sheet.renameDraft = "Draft"
        } else {
            _ = try await store.savedFilters.refreshSavedTransactionFilters(budgetID: Self.budgetID)
        }
        _ = try await store.templates.categoryTemplateBrowserSnapshot(budgetID: Self.budgetID)
        let before = try await cached(change, store: store)
        #expect(try await stored(change, database: database, store: store) == before)

        try await apply(change, bundle: bundle, server: server)

        let stored = try await stored(change, database: database, store: store)
        try #require(stored != before, "The change must alter what this cache reads")
        #expect(try await cached(change, store: store) == stored)
        if let sheet = savedFilters.coordinator {
            await sheet.load()
            #expect(sheet.filters.first?.queryConditions == [.account(.equals("savings"))])
            #expect(sheet.filterBeingRenamed?.id == "filter")
            #expect(sheet.renameDraft == "Draft")
        }
        if let (model, appState) = openList {
            #expect(ruleFacts(model.rules) == before)
            await model.followChange(
                appState.dataRevision(of: RulesListViewModel.followedCaches), scope: .all, using: appState
            )
            #expect(ruleFacts(model.rules) == stored)
        }
    }

    @Test func retainedRulesReaderFollowsReopenedBudget() async throws {
        let fixtures = LocalFirstActualStoreTests()
        let bundle = try await fixtures.makeOpenedWritableStoreBundle(additionalFixtureSQL: Self.fixtureSQL)
        let store = bundle.store
        let reader = store.rules
        weak let firstOpening = store.session
        weak var otherOpening: BudgetSession?
        try #require(firstOpening?.budgetID == Self.budgetID)
        let other = try fixtures.installCachedBudget(in: bundle, fileID: "file-2", groupID: "group-2")
        let id = Self.budgetID
        try await reader.refreshRules(budgetID: id)
        try #require(reader.cachedRules(budgetID: id)?.map(\.id) == ["rule"])

        func observe(_ budgetID: String) -> TestLatch {
            let changed = TestLatch()
            withObservationTracking {
                _ = reader.cachedRules(budgetID: budgetID)
            } onChange: { changed.trip() }
            return changed
        }

        let entered = TestLatch()
        let release = TestLatch()
        store.seams.rulesReadHook = { [weak store] _ in
            store?.seams.rulesReadHook = nil
            entered.trip()
            try await release.waitOrThrow(timeoutError: RulesReadFailure())
        }
        let parked = Task { try await reader.refreshRules(budgetID: id) }
        do {
            try await entered.waitOrThrow(timeoutError: RulesReadFailure())

            let leavingA = observe(id)
            try #require(try await store.openCachedBudget(other))
            #expect(leavingA.isOpen)
            #expect(reader.cachedRules(budgetID: id) == nil)
            try await reader.refreshRules(budgetID: other.syncID)
            #expect(reader.cachedRules(budgetID: other.syncID)?.map(\.id) == ["rule"])

            otherOpening = store.session
            try #require(otherOpening?.budgetID == other.syncID)
            let leavingB = observe(other.syncID)
            try #require(try await store.openCachedBudget(bundle.budget))
            #expect(leavingB.isOpen)
            #expect(reader === store.rules)
            #expect(reader.cachedRules(budgetID: id) == nil)
            let published = observe(id)
            try await reader.refreshRules(budgetID: id)
            #expect(published.isOpen)
            try #require(reader.cachedRules(budgetID: id)?.map(\.id) == ["rule"])
            // Deleted only now, so the retired cache never publishes past the parked read.
            try await reader.deleteRuleAndRefresh(budgetID: id, ruleID: "rule")
            try #require(reader.cachedRules(budgetID: id) == [])
        } catch {
            release.trip()
            _ = await parked.result
            throw error
        }
        release.trip()
        await #expect(throws: CancellationError.self) { try await parked.value }
        #expect(firstOpening == nil)
        #expect(otherOpening == nil)
        #expect(store.session?.budgetID == id)
        #expect(reader.cachedRules(budgetID: id) == [])
        store.closeOpenBudget()
        #expect(reader.cachedRules(budgetID: id) == nil)
        await #expect(throws: LocalFirstError.budgetNotOpened) { try await reader.refreshRules(budgetID: id) }
    }

    @Test func aSessionRetiredMidApplyPublishesNothingAndStops() async throws {
        let store = try await LocalFirstActualStoreTests().makeOpenedWritableStoreBundle(
            additionalFixtureSQL: Self.fixtureSQL
        ).store
        let database = try store.requireDatabase(for: Self.budgetID)
        try await store.payees.refreshPayeeManagementSnapshot(budgetID: Self.budgetID)
        try await store.rules.refreshRules(budgetID: Self.budgetID)
        let empty = try await store.schedules.refreshSchedules(budgetID: Self.budgetID, asOf: TestLocalDay.today())
        #expect(empty.schedules.isEmpty)
        #expect(store.schedules.cachedSchedules(budgetID: Self.budgetID) == empty)
        store.seams.payeeSnapshotReadHook = { [store] _ in store.closeOpenBudget() }

        await #expect(throws: CancellationError.self) {
            try await store.cacheCoherence.apply(.wholeBudget, database: database, budgetID: Self.budgetID)
        }

        #expect(store.payees.cachedPayeeManagementSnapshot(budgetID: Self.budgetID) == nil)
        #expect(store.schedules.cachedSchedules(budgetID: Self.budgetID) == nil)
        // Neither the owner that was reading nor a later one republishes.
        #expect(store.rules.cachedRules(budgetID: Self.budgetID) == nil)
        #expect(store.accounts.accountDisplays(budgetID: Self.budgetID).isEmpty)
    }

    private struct RulesReadFailure: Error {}

    @Test func aChangeWhoseRefreshFailedJoinsTheNextApply() async throws {
        let store = try await LocalFirstActualStoreTests().makeOpenedWritableStoreBundle(
            additionalFixtureSQL: Self.fixtureSQL
        ).store
        let database = try store.requireDatabase(for: Self.budgetID)
        try await store.rules.refreshRules(budgetID: Self.budgetID)
        let before = try await cached(.categoryNote, store: store)
        _ = try await store.schedules.refreshSchedules(budgetID: Self.budgetID, asOf: TestLocalDay.today())
        let entered = TestLatch()
        let release = TestLatch()
        defer { release.trip() }
        store.seams.rulesReadHook = { _ in
            entered.trip()
            try await release.waitOrThrow(timeoutError: RulesReadFailure())
        }
        let older = Task { try await store.rules.refreshRules(budgetID: Self.budgetID) }
        try await entered.waitOrThrow(timeoutError: RulesReadFailure())
        let revision = store.cacheCoherence.revisions.latest
        let applied = try await database.applyRemoteSyncMessagesTrackingInserts([
            remoteEdit("rules", "rule", "stage", "S:pre"),
            remoteEdit("notes", "groceries", "note", "S:#template 50", counter: 1)
        ])
        store.seams.rulesReadHook = { _ in throw RulesReadFailure() }
        await #expect(throws: RulesReadFailure.self) {
            try await store.cacheCoherence.apply(applied.change, database: database, budgetID: Self.budgetID)
        }
        store.seams.rulesReadHook = nil
        release.trip()
        await #expect(throws: CancellationError.self) { try await older.value }
        #expect(store.cacheCoherence.revisions.latest == revision + 1)
        #expect(store.payees.cachedPayeeManagementSnapshot(budgetID: Self.budgetID) != nil)
        #expect(store.rules.cachedRules(budgetID: Self.budgetID) == nil)
        #expect(store.schedules.cachedSchedules(budgetID: Self.budgetID) == nil)
        let fresh = try await self.stored(.categoryNote, database: database, store: store)
        try #require(fresh != before)
        #expect(try await cached(.categoryNote, store: store) == fresh)

        _ = try await store.schedules.refreshSchedules(budgetID: Self.budgetID, asOf: TestLocalDay.today())
        try await store.cacheCoherence.apply(.none, database: database, budgetID: Self.budgetID)
        #expect(store.schedules.cachedSchedules(budgetID: Self.budgetID) == nil)

        let stored = ruleFacts(try await RuleSQL.fetchRules(in: database))
        #expect(store.rules.cachedRules(budgetID: Self.budgetID).map(ruleFacts) == stored)
    }

    // Oracle gap: a damaged device-local Wallet link must not interrupt other cache owners.
    @Test func failedWalletRefreshSupersedesOnlyOlderReads() async throws {
        let support = LocalFirstActualStoreTests()
        let store = try await support.makeOpenedWritableStoreBundle(additionalFixtureSQL: Self.fixtureSQL).store
        let opening = try #require(store.session)
        let database = opening.database
        try await store.rules.refreshRules(budgetID: Self.budgetID)
        let stored = store.rules.cachedRules(budgetID: Self.budgetID).map(ruleFacts)
        try await store.payees.refreshPayeeManagementSnapshot(budgetID: Self.budgetID)
        store.openedServerURLString = "https://budget.example.com"
        let client = TestWalletClient()
        let wallet = WalletImportWorkflows(store: store, client: client)
        let link = WalletLink(source: client.shared[0], accountID: "checking", cutoff: Date())
        try await wallet.link([link], budgetID: Self.budgetID, generation: wallet.generation)
        try #require(wallet.cachedLinks(budgetID: Self.budgetID)?.links == [link])
        let queue = await database.queue
        let oldRead = try await support.parkedRead(.walletLinks, on: store, read: {
            try await wallet.publishLinks(in: opening)
        }, whileParked: {
            try await queue.write { db in
                try db.execute(sql: "UPDATE actualist_wallet_links SET payload = X'FF'")
            }
            await #expect(throws: DecodingError.self) { _ = try await wallet.snapshot(budgetID: Self.budgetID) }
            _ = try await database.applyRemoteSyncMessagesTrackingInserts([
                remoteEdit("rules", "rule", "stage", "S:post", counter: 1),
                remoteEdit("payees", "cafe-a", "name", "S:Renamed", counter: 2)
            ])
            try await store.cacheCoherence.apply(.wholeBudget, database: database, budgetID: Self.budgetID)
            #expect(opening.walletLinks.value == nil)
        })
        try oldRead.get()
        #expect(opening.walletLinks.value == nil)

        let failedRead = try await support.parkedRead(.walletLinks, on: store, read: {
            try await store.cacheCoherence.apply(
                .init(tables: ["actualist_wallet_links"], scope: .tables), database: database, budgetID: Self.budgetID
            )
        }, whileParked: {
            let payload = try JSONEncoder().encode(link)
            try await queue.write { db in
                try db.execute(sql: "UPDATE actualist_wallet_links SET payload = ?", arguments: [payload])
            }
            try await wallet.warmLinksIfNeeded(budgetID: Self.budgetID)
        })
        try failedRead.get()
        #expect(wallet.cachedLinks(budgetID: Self.budgetID)?.links == [link])
        let updated = ruleFacts(try await RuleSQL.fetchRules(in: database))
        #expect(updated != stored && store.rules.cachedRules(budgetID: Self.budgetID).map(ruleFacts) == updated)
        let payees = try await PayeeManagementSQL.fetchPayeeManagementSnapshot(in: database)
        #expect(store.payees.cachedPayeeManagementSnapshot(budgetID: Self.budgetID) == payees)
    }

    enum CancelledRound: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case pull = "a pull cancelled after it applied messages"
        case pullAfterFlush = "a pull cancelled after its flush applied messages"
        case flush = "a flush cancelled after it applied messages"
        case refresh = "a refresh whose caller is already cancelled"

        var testDescription: String { rawValue }
    }

    @Test(arguments: CancelledRound.allCases)
    func aCancelledRoundKeepsItsChangeForTheNextApply(_ round: CancelledRound) async throws {
        let server = MerkleAwareSyncTransport()
        let bundle = try await LocalFirstActualStoreTests().makeOpenedWritableStoreBundle(
            syncTransportFactory: { _ in server }, additionalFixtureSQL: Self.fixtureSQL
        )
        let store = bundle.store
        let database = try store.requireDatabase(for: Self.budgetID)
        try await store.rules.refreshRules(budgetID: Self.budgetID)
        let before = try await cached(.remoteRuleEdit, store: store)
        if round == .flush || round == .pullAfterFlush {
            _ = try await database.commitLocalSyncMessagesAndEnqueue([ActualSyncDecodedMessage(
                timestamp: "2026-07-05T12:00:00.000Z-0000-0123456789abcdef",
                dataset: "payees", row: "cafe-a", column: "name", serializedValue: "S:Local"
            )])
        }
        if round == .pull || round == .flush {
            // A timestamp no client can supply, so the round asks again after applying.
            await server.addPhantom("2026-07-04T11:00:00.000Z-0000-0000000000000099")
        }
        // The first request delivers the rule edit. The second one is cancelled.
        await server.setOnRequest { request in
            if request == 2 { withUnsafeCurrentTask { $0?.cancel() } }
        }

        // Its own task, so cancelling the round does not cancel the test.
        await Task {
            switch round {
            case .pull, .pullAfterFlush:
                await #expect(throws: CancellationError.self) {
                    try await pull("rules", "rule", "stage", "S:pre", bundle: bundle, server: server)
                }
            case .flush:
                await #expect(throws: Never.self) {
                    try await seed("rules", "rule", "stage", "S:pre", bundle: bundle, server: server)
                }
                let outcome = await store.flushPendingLocalMessagesIfPossible(
                    database: database, budgetID: Self.budgetID, serverURLString: "https://sync.example"
                )
                #expect(outcome == .cancelled)
            case .refresh:
                await #expect(throws: CancellationError.self) {
                    let applied = try await database.applyRemoteSyncMessagesTrackingInserts(
                        [remoteEdit("rules", "rule", "stage", "S:pre")]
                    )
                    withUnsafeCurrentTask { $0?.cancel() }
                    try await store.cacheCoherence.apply(applied.change, database: database, budgetID: Self.budgetID)
                }
            }
        }.value
        let stored = try await stored(.remoteRuleEdit, database: database, store: store)
        try #require(stored != before, "The round must apply the rule edit before it is cancelled")

        try await store.cacheCoherence.apply(.none, database: database, budgetID: Self.budgetID)

        #expect(try await cached(.remoteRuleEdit, store: store) == stored)
    }

    enum Overlap: String, CaseIterable, Sendable, CustomTestStringConvertible {
        case unrelatedApply = "an unrelated change during a feed refresh"
        case cancelledNewerRead = "a newer rules read that is cancelled during a refresh"
        case firstFeedRead = "an unrelated change during a feed's first read"

        var testDescription: String { rawValue }
    }

    @Test(arguments: Overlap.allCases)
    func anOverlapNeverDropsARefresh(_ overlap: Overlap) async throws {
        let store = try await LocalFirstActualStoreTests().makeOpenedWritableStoreBundle(
            additionalFixtureSQL: Self.fixtureSQL
        ).store
        let database = try store.requireDatabase(for: Self.budgetID)
        let month = "2026-03"
        let entered = TestLatch()
        let release = TestLatch()
        defer { release.trip() }
        var reads = 0
        // Parks the first read after its database fetch, and cancels a newer one at the same point.
        let park: @MainActor () async -> Void = {
            reads += 1
            guard reads == 1 else {
                if overlap == .cancelledNewerRead { withUnsafeCurrentTask { $0?.cancel() } }
                return
            }
            entered.trip()
            await release.wait()
        }
        let refresh: Task<Void, any Error>
        switch overlap {
        case .unrelatedApply:
            _ = try await store.transactions.uncategorizedTransactions(budgetID: Self.budgetID, month: month)
            store.seams.readPublicationHook = { if $0 == .uncategorizedFeed { await park() } }
            refresh = Task { try await applyRemote(remoteEdit("transactions", "edit-1", "notes", "S:newer"), store, database) }
        case .cancelledNewerRead:
            try await store.rules.refreshRules(budgetID: Self.budgetID)
            store.seams.rulesReadHook = { _ in await park() }
            refresh = Task { try await applyRemote(remoteEdit("rules", "rule", "stage", "S:pre"), store, database) }
        case .firstFeedRead:
            store.seams.readPublicationHook = { if $0 == .categoryFeed { await park() } }
            refresh = Task {
                try await store.transactions.refreshCategoryTransactions(
                    budgetID: Self.budgetID, categoryID: "groceries", month: month
                )
            }
        }
        try #require(await entered.wait { release.trip() }, "The refresh never reached its publication point")

        let overlapping = TestLatch()
        let other = Task {
            if overlap == .cancelledNewerRead {
                await #expect(throws: CancellationError.self) {
                    try await store.rules.refreshRules(budgetID: Self.budgetID)
                }
                overlapping.trip()
            } else {
                let applied = try await database.applyRemoteSyncMessagesTrackingInserts(
                    [remoteEdit("transaction_filters", "filter", "name", "S:After", counter: 1)]
                )
                // `apply` runs to its first suspension before the main actor gets back to the test.
                overlapping.trip()
                try await store.cacheCoherence.apply(applied.change, database: database, budgetID: Self.budgetID)
            }
        }
        try #require(await overlapping.wait { release.trip() })
        release.trip()
        try await refresh.value
        try await other.value

        switch overlap {
        case .unrelatedApply:
            let feed = store.transactions.cachedUncategorizedTransactions(budgetID: Self.budgetID, month: month)
            #expect(feed?.transactions.first { $0.id == "edit-1" }?.notes == "newer")
        case .cancelledNewerRead:
            let stored = try await stored(.remoteRuleEdit, database: database, store: store)
            #expect(try await cached(.remoteRuleEdit, store: store) == stored)
        case .firstFeedRead:
            let feed = store.transactions.cachedCategoryTransactions(
                budgetID: Self.budgetID, categoryID: "groceries", month: month
            )
            #expect(feed?.transactions.isEmpty == false)
        }
    }

    private func applyRemote(
        _ message: ActualSyncDecodedMessage, _ store: LocalFirstActualStore, _ database: BudgetDatabase
    ) async throws {
        let applied = try await database.applyRemoteSyncMessagesTrackingInserts([message])
        try await store.cacheCoherence.apply(applied.change, database: database, budgetID: Self.budgetID)
    }

    private func remoteEdit(
        _ dataset: String, _ row: String, _ column: String, _ value: String, counter: Int = 0
    ) -> ActualSyncDecodedMessage {
        ActualSyncDecodedMessage(
            timestamp: "2026-07-04T12:00:00.000Z-000\(counter)-00000000000000cc",
            dataset: dataset, row: row, column: column, serializedValue: value
        )
    }

    private func prepare(_ change: Change, store: LocalFirstActualStore) async throws {
        switch change {
        case .payeeRenameUndo:
            try await store.payees.renamePayeeAndRefresh(budgetID: Self.budgetID, payeeID: "coffee", name: "Renamed")
        case .learnedCategoryUndo:
            let row = LocalFirstActualStoreTests().makeTransaction(
                id: "edit-1", account: "savings", category: nil, payee: "coffee", date: "2026-03-05"
            )
            _ = try await store.transactions.categorizeTransactionAndRefresh(
                row, categoryID: "groceries", budgetID: Self.budgetID
            ) {}
        default:
            break
        }
    }

    private func apply(_ change: Change, bundle: Bundle, server: MerkleAwareSyncTransport) async throws {
        let store = bundle.store
        let budgetID = Self.budgetID
        switch change {
        case .remoteRuleEdit:
            try await pull("rules", "rule", "stage", "S:pre", bundle: bundle, server: server)
        case .remoteFilterEdit:
            try await server.seed([remoteEdit(
                "transaction_filters", "filter", "conditions",
                #"S:[{"field":"account","op":"is","value":"savings","type":"id"}]"#, counter: 1
            )])
            try await pull("transaction_filters", "filter", "name", "S:After", bundle: bundle, server: server)
        case .payeeRenameUndo, .learnedCategoryUndo:
            let record = try #require(try await store.history.recentBudgetActions(budgetID: budgetID).first)
            try await store.history.undoBudgetActionAndRefresh(actionID: record.id, budgetID: budgetID)
        case .accountCreate:
            try await store.accounts.createAccountAndRefresh(budgetID: budgetID, name: "Vacation", offbudget: false)
        case .transactionDelete:
            let row = LocalFirstActualStoreTests().makeTransaction(
                id: "hist-1", account: "savings", category: "groceries", payee: "coffee", date: "2026-03-01"
            )
            _ = try await store.transactions.deleteTransactionAndRefresh(row, budgetID: budgetID) {}
        case .payeeMerge:
            try await store.payees.mergePayeesAndRefresh(
                budgetID: budgetID, sourcePayeeIDs: ["cafe-a"], targetPayeeID: "cafe-b"
            )
        case .categoryNote:
            let database = try store.requireDatabase(for: budgetID)
            let before = try await store.templates.previewBudgetTemplatePair(
                budgetID: budgetID, month: "2026-07", excluding: []
            )
            let target = try #require(ActualNoteTarget.category(id: "groceries", title: "Groceries"))
            try await store.entityNotes.setEntityNoteAndRefresh(
                target: target, userBody: "#template 50", budgetID: budgetID
            )
            #expect(store.session?.templateBrowser.snapshot == nil)
            let after = try await store.templates.previewBudgetTemplatePair(
                budgetID: budgetID, month: "2026-07", excluding: []
            )
            #expect(try await TemplatePreviewSQL.previewBudgetTemplatePair(month: "2026-07", in: database) == after)
            guard case .ready(let old) = before.overwrite, case .ready(let fresh) = after.overwrite else {
                Issue.record("Expected the paired review to include blocked templates")
                return
            }
            #expect(old.reviewRevision != fresh.reviewRevision)
        }
    }

    private func pull(
        _ dataset: String, _ row: String, _ column: String, _ value: String,
        bundle: Bundle, server: MerkleAwareSyncTransport
    ) async throws {
        try await seed(dataset, row, column, value, bundle: bundle, server: server)
        try await bundle.store.refresh(budgetID: Self.budgetID, serverURLString: "https://sync.example")
    }

    private func seed(
        _ dataset: String, _ row: String, _ column: String, _ value: String,
        bundle: Bundle, server: MerkleAwareSyncTransport
    ) async throws {
        try bundle.keychain.saveActualSyncToken("token")
        await bundle.store.syncClient.configure(LocalFirstSyncConfiguration(
            fileID: "file-1", groupID: Self.budgetID, nodeID: "node1", encryptionKeyID: nil, encryptionContext: nil
        ))
        try await server.seed([remoteEdit(dataset, row, column, value)])
    }

    private func cached(_ change: Change, store: LocalFirstActualStore) async throws -> CacheValue {
        switch change {
        case .remoteRuleEdit, .payeeMerge, .learnedCategoryUndo:
            return store.rules.cachedRules(budgetID: Self.budgetID).map(ruleFacts) ?? .missing
        case .payeeRenameUndo, .accountCreate, .transactionDelete:
            return store.payees.cachedPayeeManagementSnapshot(budgetID: Self.budgetID).map(CacheValue.payees) ?? .missing
        case .remoteFilterEdit:
            return filterNames(store.session?.savedFilters.result)
        case .categoryNote:
            return templateLocks(try await store.templates.categoryTemplateBrowserSnapshot(budgetID: Self.budgetID))
        }
    }

    private func stored(
        _ change: Change, database: BudgetDatabase, store: LocalFirstActualStore
    ) async throws -> CacheValue {
        switch change {
        case .remoteRuleEdit, .payeeMerge, .learnedCategoryUndo:
            return ruleFacts(try await RuleSQL.fetchRules(in: database))
        case .payeeRenameUndo, .accountCreate, .transactionDelete:
            return .payees(try await PayeeManagementSQL.fetchPayeeManagementSnapshot(in: database))
        case .remoteFilterEdit:
            return filterNames(try await SavedFilterSQL.fetchSavedTransactionFilters(in: database))
        case .categoryNote:
            return templateLocks(try await TemplateAuthoringSQL.categoryTemplateBrowserSnapshot(in: database))
        }
    }

    private func ruleFacts(_ rules: [ManagedRule]) -> CacheValue {
        .rules(rules.map { rule in
            "\(rule.id) \(rule.rawStage ?? "-") \(rule.rawActionsJSON) \(rule.payeeIDs.sorted()) \(rule.isCompletedScheduleRule)"
        }.sorted())
    }

    private func templateLocks(_ snapshot: BudgetTemplateBrowserSnapshot) -> CacheValue {
        .templateLocks(Dictionary(uniqueKeysWithValues: snapshot.categories.map { ($0.id, $0.lock) }))
    }

    private func filterNames(_ result: SavedTransactionFilterReadResult?) -> CacheValue {
        guard case .available(let filters) = result else { return .missing }
        return .filterNames(filters.map(\.name))
    }
}
