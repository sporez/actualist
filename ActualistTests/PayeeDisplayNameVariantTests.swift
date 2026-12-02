import Foundation
import GRDB
import Testing
@testable import Actualist

/// Where the readers of a payee's display name differ. All of them show a
/// stored name and, for a transfer payee without one, its account's name
/// (`PayeeDisplayName`); around that rule they disagree. These pin today's
/// answers so a decision to align them shows each change.
@MainActor
struct PayeeDisplayNameVariantTests {
    struct Names: Equatable {
        /// `TransactionReadSQL.nameMaps`: feeds, Uncategorized, reports.
        var feed: String?
        /// `RuleSQL.fetchRuleEditorOptions`: the rule editor's payee choices.
        var ruleEditor: String?
        /// `PayeeSQL.reviewPayeeNames`: batch, duplicate and merge review rows.
        var review: String?
    }

    @Test func readersDisagreeOnBlankSpacedAndDeletedAccountPayees() async throws {
        let bundle = try await LocalFirstActualStoreTests().makeOpenedWritableStoreBundle(
            additionalFixtureSQL: """
                INSERT INTO accounts VALUES ('gone', 'Gone', 0, 0, 1, 9);
                INSERT INTO payees VALUES ('blank', '', NULL, 0);
                INSERT INTO payees VALUES ('spaced', '  ', 'savings', 0);
                INSERT INTO payees VALUES ('xfer-gone', '', 'gone', 0);
                INSERT INTO payee_mapping VALUES ('blank', 'blank');
                INSERT INTO payee_mapping VALUES ('spaced', 'spaced');
                INSERT INTO payee_mapping VALUES ('xfer-gone', 'xfer-gone');
                """
        )
        let database = try #require(bundle.store.database)
        let ids = ["blank", "spaced", "xfer-gone"]

        let feed = try await TransactionReadSQL.nameMaps(database).payeeNames
        let editor = try await RuleSQL.fetchRuleEditorOptions(in: database).payees
        let review = try await Self.reviewNames(ids, in: database)

        let observed = Dictionary(uniqueKeysWithValues: ids.map { id in
            (id, Names(
                feed: feed[id],
                ruleEditor: editor.first { $0.id == id }?.name,
                review: review[id]
            ))
        })
        #expect(observed == [
            // No name and no account: an empty name, "Unknown payee", or no
            // entry (the review keeps its generic row title).
            "blank": Names(feed: "", ruleEditor: "Unknown payee", review: nil),
            // A name of spaces: only the review trims it and falls back to
            // the account.
            "spaced": Names(feed: "  ", ruleEditor: "  ", review: "Savings"),
            // A transfer payee whose account is deleted: only the review
            // reads the deleted account's name.
            "xfer-gone": Names(feed: "", ruleEditor: "Unknown payee", review: "Gone"),
        ])
    }

    private static func reviewNames(_ ids: [String], in database: isolated BudgetDatabase) throws -> [String: String] {
        try database.queue.read { db in try PayeeSQL.reviewPayeeNames(payeeIDs: ids, in: database, db: db) }
    }
}
