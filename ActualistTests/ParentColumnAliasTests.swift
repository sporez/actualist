import Foundation
import GRDB
import Testing
@testable import Actualist

/// Which column says a transaction is a split parent when a budget has both
/// spellings. Actual's schema names it `isParent`; `is_parent` is an alias.
@MainActor
struct ParentColumnAliasTests {
    enum Variant: String, CaseIterable, CustomTestStringConvertible {
        /// The fixture's own column: `is_parent = 1`.
        case onlySnakeCase
        /// Both columns, disagreeing: `isParent = 1`, `is_parent = 0`.
        case bothDisagreeing

        var testDescription: String { rawValue }

        var fixtureSQL: String {
            switch self {
            case .onlySnakeCase:
                "UPDATE transactions SET is_parent = 1 WHERE id = 'txn';"
            case .bothDisagreeing:
                """
                ALTER TABLE transactions ADD COLUMN isParent INTEGER DEFAULT 0;
                UPDATE transactions SET isParent = 1, is_parent = 0 WHERE id = 'txn';
                """
            }
        }
    }

    /// `TransactionEditSQL.validateCategorizationTarget` refuses to
    /// categorize a split parent.
    @Test(arguments: Variant.allCases)
    func categorizingASplitParentIsRefused(variant: Variant) async throws {
        let bundle = try await LocalFirstActualStoreTests().makeOpenedWritableStoreBundle(
            additionalFixtureSQL: variant.fixtureSQL
        )
        let database = try #require(bundle.store.database)

        let refused = try await Self.refusesCategorization(of: "txn", in: database)

        #expect(refused == expectedRefusal(for: variant))
    }

    private static func refusesCategorization(of transactionID: String, in database: isolated BudgetDatabase) throws -> Bool {
        try database.queue.read { db in
            let columns = try database.columnSet(for: "transactions", db: db)
            do {
                try TransactionEditSQL.validateCategorizationTarget(
                    transactionID: transactionID,
                    columns: columns,
                    payeeColumn: "description",
                    in: database,
                    db: db
                )
                return false
            } catch LocalFirstError.unsupportedSplitWrite {
                return true
            }
        }
    }

    /// The gate reads `TransactionRowColumns.isParent(in:)`, which prefers
    /// Actual's `isParent`, so a parent is refused either way.
    private func expectedRefusal(for variant: Variant) -> Bool {
        true
    }

    /// `CategoryLearningSQL.categoryLearningRuleMessages` learns a payee's category from its
    /// latest rows but skips split parents. Three `coffee` rows share a
    /// category; when `isParent` marks one of them (and `is_parent` does not),
    /// only two count, so nothing is learned.
    @Test(arguments: [false, true])
    func categoryLearningSkipsAParentThatIsParentMarks(thirdRowIsParent: Bool) async throws {
        let bundle = try await LocalFirstActualStoreTests().makeOpenedWritableStoreBundle(
            additionalFixtureSQL: """
                ALTER TABLE transactions ADD COLUMN isParent INTEGER DEFAULT 0;
                ALTER TABLE payees ADD COLUMN learn_categories INTEGER DEFAULT 1;
                CREATE TABLE preferences (id TEXT PRIMARY KEY, value TEXT, tombstone INTEGER);
                INSERT INTO preferences VALUES ('learn-categories', 'true', 0);
                CREATE TABLE rules (id TEXT PRIMARY KEY, conditions TEXT, actions TEXT, tombstone INTEGER);
                INSERT INTO transactions (id, acct, date, amount, category, tombstone, description, is_parent, isParent)
                VALUES ('learn-1', 'savings', 20260303, -900, 'groceries', 0, 'coffee', 0, 0),
                       ('learn-2', 'savings', 20260302, -800, 'groceries', 0, 'coffee', 0, 0),
                       ('learn-3', 'savings', 20260301, -700, 'groceries', 0, 'coffee', 0, \(thirdRowIsParent ? 1 : 0));
                """
        )
        let database = try #require(bundle.store.database)

        let messages = try await Self.categoryLearningMessages(changed: ["learn-1"], in: database)

        #expect(messages.isEmpty == thirdRowIsParent)
    }

    private static func categoryLearningMessages(
        changed: Set<String>,
        in database: isolated BudgetDatabase
    ) throws -> [ActualSyncDecodedMessage] {
        try database.queue.read { db in
            var builder = LocalFirstSyncMessageBuilder()
            return try CategoryLearningSQL.categoryLearningRuleMessages(
                changedTransactionIDs: changed, builder: &builder, in: database, db: db
            )
        }
    }
}
