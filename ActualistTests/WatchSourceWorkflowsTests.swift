import Foundation
import Testing
@testable import Actualist

@MainActor
struct WatchSourceWorkflowsTests {
    // The month oracle has no daily display or comparison with a widget snapshot.
    @Test(arguments: [false, true])
    func dailySpendingBalancesToTheWidget(tracking: Bool) async throws {
        let sql = """
            \(TrackingBudgetLifecycleTests.sql)
            UPDATE preferences SET value = '\(tracking ? "tracking" : "envelope")' WHERE id = 'budgetType';
            UPDATE categories SET hidden = 1 WHERE id = 'utilities';
            INSERT INTO category_mapping VALUES ('merged', 'groceries');
            INSERT INTO transactions (id, acct, date, amount, category, tombstone, parent_id, is_parent, isChild) VALUES
              ('before', 'checking', 20260531, -99, 'groceries', 0, NULL, 0, 0),
              ('last', 'checking', 20260630, -2800, 'merged', 0, NULL, 0, 0),
              ('split', 'checking', 20260701, -900, 'groceries', 0, NULL, 1, 0),
              ('child', 'checking', 20260701, -700, 'merged', 0, 'split', 0, 1),
              ('hidden', 'checking', 20260701, -200, 'utilities', 0, 'split', 0, 1),
              ('refund', 'checking', 20260702, 100, 'groceries', 0, NULL, 0, 0),
              ('deleted', 'checking', 20260702, -400, 'groceries', 1, NULL, 0, 0),
              ('other', 'tracking', 20260702, -500, 'groceries', 0, NULL, 0, 0),
              ('blank', 'credit', 20260702, -600, NULL, 0, NULL, 0, 0),
              ('pay', 'checking', 20260702, 10000, 'salary', 0, NULL, 0, 0);
            INSERT INTO transactions (id, acct, date, amount, description, transferred_id) VALUES
              ('send', 'checking', 20260702, -4000, 'xfer-savings', 'get'),
              ('get', 'savings', 20260702, 4000, 'xfer-checking', 'send');
            """
        let bundle = try await LocalFirstActualStoreTests().makeOpenedWritableStoreBundle(additionalFixtureSQL: sql)
        let now = try #require(ActualDateOnly.noonDate(fromDayID: "2026-07-04"))
        let source = try await bundle.store.watchSource.fetch(
            budgetID: "group-1", privacyEnabled: false, preferredIDs: ["tracking", "savings"], defaultID: nil, now: now
        )
        #expect(source.accountIDs.first == "savings")
        #expect(source.accountIDs.last == "tracking")
        #expect(source.entry?.defaultAccountID == "savings")
        let widget = try await bundle.store.widgetSource.fetchWidgetSource(budgetID: "group-1", now: now)
        let snapshot = WidgetFinancialSnapshotBuilder.make(
            source: widget, budgetID: "group-1", budgetName: "Test", privacyEnabled: false, now: now
        )
        #expect(source.spending.thisMonth == [tracking ? 700 : 900, -100, 12345, 0])
        #expect(source.spending.thisMonth.reduce(0, +) == snapshot.overview?.spent.minorUnits)
        #expect(source.spending.lastMonth == Array(repeating: 0, count: 29) + [2800])
    }

    @Test func laterTransactionsAffectOnlyTheFullMonthOverview() async throws {
        let bundle = try await LocalFirstActualStoreTests().makeOpenedWritableStoreBundle(additionalFixtureSQL: """
            INSERT INTO transactions (id, acct, date, amount, category, tombstone)
            VALUES ('later', 'checking', 20260715, -700, 'groceries', 0);
            """)
        let now = try #require(ActualDateOnly.noonDate(fromDayID: "2026-07-04"))
        let source = try await bundle.store.watchSource.fetch(
            budgetID: "group-1", privacyEnabled: false, preferredIDs: [], defaultID: nil, now: now
        )
        let widget = try await bundle.store.widgetSource.fetchWidgetSource(budgetID: "group-1", now: now)
        let snapshot = WidgetFinancialSnapshotBuilder.make(
            source: widget, budgetID: "group-1", budgetName: "Test", privacyEnabled: false, now: now
        )
        let state = WatchStateBuilder.make(
            order: WatchStateOrder(issuer: UUID(), number: 1), snapshot: snapshot, source: source,
            appearance: .fixed(.actualPurple), now: now
        )
        let budget = try #require(state.budget)
        #expect(budget.overview.spent.text == source.currency.formatted(13_045))
        #expect(budget.spending?.total.text == source.currency.formatted(12_345))
        #expect(budget.spending?.thisMonth.last == 123.45)
    }

    // The picker oracle stops at ten and does not suggest categories.
    @Test func favoritesAndRecentMappedPayeesSuggestOnlyTheLatestVisibleExpense() async throws {
        let now = try #require(ActualDateOnly.noonDate(fromDayID: "2026-07-10"))
        let cutoff = PackedDate.packed(fromISO: PayeeSQL.recentPayeeCutoff(now: now))
        let sql = """
            \(TrackingBudgetLifecycleTests.sql)
            ALTER TABLE payees ADD COLUMN favorite INTEGER DEFAULT 0;
            UPDATE categories SET hidden = 1 WHERE id = 'utilities';
            UPDATE categories SET tombstone = 1 WHERE id = 'dining';
            INSERT INTO category_mapping VALUES ('oldcat', 'groceries');
            INSERT INTO payee_mapping VALUES ('old', 'coffee');
            INSERT INTO payees VALUES
                ('fav', 'Favorite', NULL, 0, 1), ('blank', '  ', NULL, 0, 1), ('deleted', 'Gone', NULL, 1, 1),
                ('transfer', 'Savings', 'savings', 0, 1), ('none', 'Never', NULL, 0, 0),
                ('expired', 'Aged', NULL, 0, 0), ('b', 'B', NULL, 0, 0), ('c', 'C', NULL, 0, 0),
                ('d', 'D', NULL, 0, 0);
            INSERT INTO transactions (id, acct, date, amount, description, category, tombstone) VALUES
                ('o', 'checking', \(cutoff), -40, 'expired', 'groceries', 0),
                ('m', 'checking', 20260707, -40, 'old', 'oldcat', 0),
                ('n', 'checking', 20260708, -40, 'coffee', NULL, 0),
                ('p', 'checking', 20260709, -40, 'coffee', 'utilities', 1),
                ('q', 'checking', 20260709, -40, 'old', NULL, 0),
                ('r', 'checking', 20260706, -40, 'b', 'groceries', 0),
                ('s', 'checking', 20260708, -40, 'b', 'utilities', 0),
                ('t', 'checking', 20260708, 100, 'c', 'salary', 0),
                ('u', 'checking', 20260708, -40, 'd', 'dining', 0);
            """
        let bundle = try await LocalFirstActualStoreTests().makeOpenedWritableStoreBundle(additionalFixtureSQL: sql)
        let source = try await bundle.store.watchSource.fetch(
            budgetID: "group-1", privacyEnabled: false, preferredIDs: [], defaultID: "credit", now: now
        )
        let entry = try #require(source.entry)
        #expect(entry.defaultAccountID == "credit")
        #expect(entry.incomeCategories == [.init(id: "salary", name: "Salary")])
        #expect(entry.payees.map(\.id) == ["fav", "coffee", "b", "c", "d"])
        #expect(entry.payees.map(\.categoryID) == [nil, "groceries", nil, nil, nil])
    }
}
