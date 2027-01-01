import Foundation
import Testing
@testable import Actualist

/// New transactions that Spending's filters hide: which ones count, the tap that marks them as seen,
/// and what leaving a filtered list may mark by itself.
@MainActor
struct SpendingHiddenNewTransactionsTests {
    private let fixtures = LocalFirstActualStoreTests()

    /// `off` is in an off-budget account, `family` is a split, `old` is past the first page and `gone` is deleted.
    private static let fixtureSQL = """
        INSERT INTO transactions (id, acct, date, amount, category, cleared, is_parent) VALUES
            ('dinner', 'savings', 20260702, -200, 'dining', 1, 0),
            ('off', 'tracking', 20260701, -300, NULL, 1, 0),
            ('family', 'savings', 20260630, -500, NULL, 0, 1),
            ('old', 'checking', 20250101, -400, 'groceries', 0, 0);
        INSERT INTO transactions (id, acct, date, amount, category, parent_id, isChild) VALUES
            ('family-food', 'savings', 20260630, -200, 'dining', 'family', 1),
            ('family-power', 'savings', 20260630, -300, 'utilities', 'family', 1);
        UPDATE transactions SET notes = (SELECT name FROM accounts WHERE id = 'savings') WHERE id = 'family-food';
        INSERT INTO transactions (id, acct, date, amount, tombstone) VALUES ('gone', 'tracking', 20260701, -1, 1);
        INSERT INTO transactions (id, acct, date, amount, category)
            WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 300)
            SELECT 'filler-' || i, 'checking', 20260601, -100, 'groceries' FROM n;
        """
    private static let accounts = ["txn": "checking", "dinner": "savings", "off": "tracking", "family": "savings",
                                   "old": "checking", "gone": "tracking"]
    private nonisolated static let onBudget = TransactionFeedQuery(conditions: [.accountOnBudget(true)])

    @MainActor
    private final class BadgeLog {
        var counts: [Int] = []
    }

    @MainActor
    private final class Fixture {
        let bundle: LocalFirstActualStoreTests.OpenedWritableStoreBundle
        let state: AppState
        let visit = SpendingVisit()
        let host = UUID()
        private let badgeLog = BadgeLog()
        var badges: [Int] { badgeLog.counts }

        init(_ fixtures: LocalFirstActualStoreTests) async throws {
            bundle = try await fixtures.makeOpenedWritableStoreBundle(additionalFixtureSQL: fixtureSQL)
            state = try fixtures.makeAppState(for: bundle, applicationBadgeUpdater: { [badgeLog] in badgeLog.counts.append($0) })
            state.selectedTab = .spending
        }

        var pending: Set<String> { state.pendingNewTransactionIDs(budgetID: "group-1") }
        var request: SpendingHiddenNewTransactions.Request? {
            SpendingHiddenNewTransactions.request(visit.model, state: state)
        }
        /// What the indicator says is hidden, and a tap would mark.
        var shown: Set<String> { visit.hiddenNew.ids(for: request) }

        /// Through the markers a sync records.
        func makeNew(_ ids: String...) async throws {
            try await bundle.store.pendingTransactions.registerRemotePendingNewTransactions(
                ids.map { .init(accountID: accounts[$0] ?? "checking", transactionIDs: [$0]) },
                budgetID: "group-1", notificationID: "sync"
            )
            await state.prepareBackgroundTransactionNotifications()
        }

        func filter(_ query: TransactionFeedQuery) async {
            _ = visit.mount(host, state: state)
            await visit.model.feedDidAppear(
                budgetID: "group-1", changeRevision: nil, repository: state.transactionRepository
            )
            await visit.model.selectFilter(query.status, budgetID: "group-1", repository: state.transactionRepository)
            guard query.hasStructuredConditions else { return }
            await visit.model.applyStructuredConditions(
                query.conditions, join: query.conditionsJoin, savedFilterID: nil,
                budgetID: "group-1", repository: state.transactionRepository
            )
        }

        func refreshHidden() async { await visit.hiddenNew.update(request, state: state) }

        func rows() -> [AccountTransactionRowPresentation] {
            visit.model.displayState(
                budgetID: "group-1", repository: state.transactionRepository,
                pendingNewTransactionIDs: [], privacyModeEnabled: false
            ).groups.flatMap(\.rows)
        }
    }

    // MARK: - Which transactions are hidden

    nonisolated struct Hidden: Sendable {
        let query: TransactionFeedQuery
        let expected: Set<String>
    }

    private nonisolated static func category(_ id: String) -> TransactionQueryCondition { .category(.equals(id)) }

    nonisolated static let hiddenCases: [Hidden] = [
        Hidden(query: onBudget, expected: ["off"]),
        Hidden(query: .init(conditions: [.accountOnBudget(false)]), expected: ["txn", "dinner", "family", "old"]),
        Hidden(query: .init(status: .cleared), expected: ["txn", "family", "old"]),
        Hidden(query: .init(status: .uncategorized), expected: ["txn", "dinner", "off", "family", "old"]),
        // One split line is enough to put its family on the list.
        Hidden(query: .init(conditions: [category("utilities")]), expected: ["txn", "dinner", "off", "old"]),
        // So is one whose own notes are the pattern for the account they share.
        Hidden(
            query: .init(conditions: [.name(.init(field: .account, operation: .matches, text: "$notes"))]),
            expected: ["txn", "dinner", "off", "old"]
        ),
        Hidden(
            query: .init(conditionsJoin: .or, conditions: [.accountOnBudget(false), category("dining")]),
            expected: ["txn", "old"]
        ),
        Hidden(
            query: .init(conditions: [.accountOnBudget(true), category("groceries")]),
            expected: ["dinner", "off", "family"]
        ),
        Hidden(
            query: .init(status: .cleared, conditions: [.accountOnBudget(true)]),
            expected: ["txn", "off", "family", "old"]
        ),
        // A search hides nothing by itself, alone or beside a filter.
        Hidden(query: .init(text: "nothing", conditions: [.accountOnBudget(true)]), expected: ["off"]),
        Hidden(query: .init(text: "nothing"), expected: []),
        Hidden(query: .init(), expected: []),
    ]

    @Test(arguments: hiddenCases)
    func hiddenMeansTheListLeavesItOut(_ example: Hidden) async throws {
        let query = example.query
        let bundle = try await fixtures.makeOpenedWritableStoreBundle(additionalFixtureSQL: Self.fixtureSQL)
        let candidates = Set(Self.accounts.keys)

        let hidden = try await bundle.store.pendingTransactions.newTransactionIDs(
            candidates, hiddenBy: query, budgetID: "group-1"
        )

        #expect(hidden == example.expected)
        // The whole list, read as its pages are, agrees.
        let list = try await bundle.store.transactions.transactionPage(
            budgetID: "group-1", scope: .spending, query: query.replacingText(nil), limit: 500, offset: 0
        )
        #expect(hidden == candidates.subtracting(["gone"]).subtracting(list.transactions.compactMap(\.id)))
    }

    // MARK: - Marking them as seen

    @Test func oneTapMarksOnlyWhatIsHiddenAndLeavesTheListAlone() async throws {
        let fixture = try await Fixture(fixtures)
        try await fixture.makeNew("txn", "old", "off")
        #expect(fixture.request == nil)
        await fixture.filter(Self.onBudget)
        await fixture.refreshHidden()
        // `old` matches the filter, so not being loaded yet does not make it hidden.
        #expect(!fixture.rows().map(\.id).contains("old"))
        #expect(fixture.shown == ["off"])
        let rows = fixture.rows()
        let database = try #require(fixture.bundle.store.database)
        let unsent = try await database.pendingLocalSyncMessageCount()

        await fixture.visit.markHiddenNewSeen(state: fixture.state)

        #expect(fixture.pending == ["txn", "old"])
        #expect(fixture.badges == [2])
        #expect(fixture.shown.isEmpty)
        #expect(fixture.visit.hiddenNew.markedFeedback == 1 && !fixture.visit.hiddenNew.markFailed)
        #expect(fixture.visit.model.activeFeedQuery == Self.onBudget)
        #expect(fixture.rows() == rows)
        #expect(try await database.pendingLocalSyncMessageCount() == unsent)
        #expect(fixture.state.settingsStore.load().pendingNewTransactionIDsByAccount == ["group-1|checking": ["old", "txn"]])
        #expect(try await PendingNewTransactionSQL.pendingNewTransactionIDsByAccount(in: database) == ["checking": ["old", "txn"]])

        // With the filter gone the marked one is on the list as it was, no longer new.
        await fixture.filter(.all)
        #expect(fixture.request == nil && fixture.shown.isEmpty)
        #expect(fixture.rows().first { $0.id == "off" }?.transaction.cleared == true)
    }

    @Test func aTapLeavesLaterArrivalsAndTransactionsThatCameToMatch() async throws {
        let fixture = try await Fixture(fixtures)
        try await fixture.makeNew("dinner", "off", "family")
        await fixture.filter(TransactionFeedQuery(conditions: [.category(.equals("groceries"))]))
        await fixture.refreshHidden()
        #expect(fixture.shown == ["dinner", "off", "family"])

        // Neither has reached the indicator yet: a new arrival, and an edit from another device.
        try await fixture.makeNew("txn")
        try await fixture.bundle.store.pendingTransactions.registerRemotePendingNewTransactions(
            [.init(accountID: "checking", transactionIDs: ["old"])], budgetID: "group-1", notificationID: "late"
        )
        let database = try #require(fixture.bundle.store.database)
        _ = try await database.applyRemoteSyncMessages([
            fixtures.remoteMessage(index: 1, row: "dinner", column: "category", value: .string("groceries"))
        ])
        await fixture.visit.markHiddenNewSeen(state: fixture.state)

        #expect(fixture.pending == ["dinner", "txn", "old"])
        #expect(fixture.badges.last == 3)
        await fixture.refreshHidden()
        #expect(fixture.shown.isEmpty)
    }

    /// A missing flag counts as no for a quick filter and matches no condition, so the three lists differ.
    /// Only `family` has both. Switching counts again and marks nothing.
    @Test func aQuickFilterItsConditionsAndASavedCopyEachHideTheirOwn() async throws {
        let fixture = try await Fixture(fixtures)
        let (model, repository) = (fixture.visit.model, fixture.state.transactionRepository)
        let database = try #require(fixture.bundle.store.database)
        _ = try await database.applyRemoteSyncMessages([
            fixtures.remoteMessage(index: 1, row: "family", column: "reconciled", value: .int(0))
        ])
        try await fixture.makeNew("txn", "dinner", "old", "family")
        await fixture.filter(.init(status: .uncleared))
        await fixture.refreshHidden()
        #expect(fixture.shown == ["dinner"])

        let conditions = TransactionFilterDraft(preset: .uncleared)
        await model.changeFilters(budgetID: "group-1", repository: repository) { $0.apply(conditions) }?.value
        #expect(fixture.shown.isEmpty)
        await fixture.refreshHidden()
        #expect(fixture.shown == ["txn", "dinner", "old"])
        #expect(fixture.rows().map(\.id) == ["family"])

        await model.selectSavedFilter(
            .saved("copy", conditions.conditions.map(\.query)), budgetID: "group-1", repository: repository
        )
        await fixture.refreshHidden()
        #expect(fixture.shown == ["txn", "dinner", "old"])
        await model.selectFilter(.uncleared, budgetID: "group-1", repository: repository)
        await fixture.refreshHidden()
        #expect(fixture.shown == ["dinner"])
        #expect(fixture.pending == ["txn", "dinner", "old", "family"] && fixture.badges.isEmpty)
    }

    @Test func aSecondTapWhileTheFirstRunsDoesNothing() async throws {
        let fixture = try await Fixture(fixtures)
        try await fixture.makeNew("txn", "off")
        await fixture.filter(Self.onBudget)
        await fixture.refreshHidden()

        async let first: Void = fixture.visit.markHiddenNewSeen(state: fixture.state)
        async let second: Void = fixture.visit.markHiddenNewSeen(state: fixture.state)
        _ = await (first, second)

        #expect(fixture.pending == ["txn"])
        #expect(fixture.badges == [1])
        #expect(fixture.visit.hiddenNew.markedFeedback == 1)
    }

    @Test func aFailedTapKeepsTheMarkersAndSaysSo() async throws {
        let fixture = try await Fixture(fixtures)
        try await fixture.makeNew("txn", "off")
        await fixture.filter(Self.onBudget)
        await fixture.refreshHidden()
        try #require(fixture.bundle.store.database).invalidateSessionWrites()

        await fixture.visit.markHiddenNewSeen(state: fixture.state)

        #expect(fixture.visit.hiddenNew.markFailed && !fixture.visit.hiddenNew.isMarking)
        #expect(fixture.shown == ["off"] && fixture.pending == ["txn", "off"])
        #expect(fixture.badges.isEmpty && fixture.visit.hiddenNew.markedFeedback == 0)
        // Another filter is another question, without the old failure.
        await fixture.filter(TransactionFeedQuery(status: .cleared))
        #expect(fixture.shown.isEmpty)
        await fixture.refreshHidden()
        #expect(fixture.shown == ["txn"] && !fixture.visit.hiddenNew.markFailed)
    }

    @Test func aTapAfterTheBudgetWasReopenedOrSwitchedMarksNothing() async throws {
        let fixture = try await Fixture(fixtures)
        let state = fixture.state
        try await fixture.makeNew("txn", "off")
        await fixture.filter(Self.onBudget)
        await fixture.refreshHidden()
        let other = try fixtures.installCachedBudget(in: fixture.bundle, fileID: "file-2", groupID: "group-2")
        try #require(try await fixture.bundle.store.openCachedBudget(other))
        state.settings.selectBudget(other)
        await state.prepareBackgroundTransactionNotifications()

        // The copied budget brought its own markers.
        #expect(state.pendingNewTransactionIDs(budgetID: "group-2") == ["txn", "off"])
        #expect(fixture.shown.isEmpty)
        await fixture.visit.markHiddenNewSeen(state: state)

        #expect(state.pendingNewTransactionIDs(budgetID: "group-2") == ["txn", "off"])
        #expect(fixture.pending == ["txn", "off"])
        #expect(!fixture.visit.hiddenNew.markFailed)
    }

    // MARK: - Leaving a filtered list

    enum Departure: CaseIterable {
        case appeared, uncovered, onlyBehindACover, becameNewOnScreen, unfiltered, search, alert
    }

    /// `txn` is always on screen. `old` matches the filter and never appears. `off` is hidden by it.
    @Test(arguments: Departure.allCases)
    func leavingMarksOnlyWhatAppearedWhileFiltered(_ departure: Departure) async throws {
        let fixture = try await Fixture(fixtures)
        let (visit, state, host) = (fixture.visit, fixture.state, fixture.host)
        try await fixture.makeNew("txn", "old", "off")
        if departure != .becameNewOnScreen { try await fixture.makeNew("dinner") }
        await fixture.filter(departure == .unfiltered || departure == .search ? .all : Self.onBudget)
        if departure == .search {
            visit.model.searchTextDidChange("dinner", budgetID: "group-1", repository: state.transactionRepository)
        }
        if departure == .alert { await state.routeToSpendingFromNotification(budgetID: "group-1") }

        let isCovered = departure == .uncovered || departure == .onlyBehindACover
        visit.presentationChanged(presented: true, in: host, state: state)
        visit.visibilityChanged("txn", visible: true, in: host, state: state, presented: true)
        visit.presentationChanged(presented: !isCovered, in: host, state: state)
        visit.visibilityChanged("dinner", visible: true, in: host, state: state, presented: !isCovered)
        switch departure {
        case .uncovered: visit.presentationChanged(presented: true, in: host, state: state)
        case .onlyBehindACover:
            visit.visibilityChanged("dinner", visible: false, in: host, state: state, presented: false)
            visit.presentationChanged(presented: true, in: host, state: state)
        case .becameNewOnScreen:
            try await fixture.makeNew("dinner")
            visit.presentationChanged(presented: true, in: host, state: state)
        case .appeared, .unfiltered, .search, .alert: break
        }
        await visit.leave(state: state)?.value

        let expected: Set<String> = switch departure {
        case .appeared, .uncovered, .becameNewOnScreen, .search: ["old", "off"]
        case .onlyBehindACover: ["dinner", "old", "off"]
        case .unfiltered: []
        case .alert: ["txn", "dinner", "old", "off"]
        }
        #expect(fixture.pending == expected)
        #expect(fixture.badges.last == (departure == .alert ? nil : expected.count))
    }

    @Test func hiddenOnesWaitThroughNavigationUntilTheTap() async throws {
        let fixture = try await Fixture(fixtures)
        try await fixture.makeNew("off")
        await fixture.filter(Self.onBudget)
        await fixture.refreshHidden()
        #expect(await fixture.visit.leave(state: fixture.state)?.value == nil)
        #expect(fixture.pending == ["off"])

        await fixture.filter(Self.onBudget)
        await fixture.refreshHidden()
        #expect(fixture.shown == ["off"])
        async let tap: Void = fixture.visit.markHiddenNewSeen(state: fixture.state)
        fixture.visit.leave(state: fixture.state)
        _ = await tap
        #expect(fixture.pending.isEmpty && fixture.badges.last == 0)
    }
}
