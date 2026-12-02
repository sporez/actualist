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

    /// Today the gate reads `is_parent` first, so with both columns it misses
    /// the parent `isParent` marks.
    private func expectedRefusal(for variant: Variant) -> Bool {
        switch variant {
        case .onlySnakeCase: true
        case .bothDisagreeing: false
        }
    }
}
