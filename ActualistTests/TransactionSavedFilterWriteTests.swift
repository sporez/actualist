import Foundation
import GRDB
import Testing
@testable import Actualist

@MainActor
struct TransactionSavedFilterWriteTests {
    private let support = LocalFirstActualStoreTests()

    @Test func nameOnlyUpdatePreservesConditionBytesAndUnchangedUpdateIsNoOp() async throws {
        let raw = #"[{"field":"account","op":"oneOf","value":["b","a"],"type":"id"}]"#
        let url = try fixture(filterRows: "INSERT INTO transaction_filters VALUES ('filter-1', 'Old', '\(raw)', 'and', 0);")
        let database = try await TestDatabaseFixtures.openedDatabase(at: url, localNodeID: "savedfilternode")

        var builder = LocalFirstSyncMessageBuilder()
        let renamed = try await SavedFilterSQL.updateSavedTransactionFilter(
            SavedTransactionFilterUpdate(filterID: "filter-1", name: "New", conditions: nil, join: nil),
            builder: &builder,
            in: database
        )
        #expect(renamed.changed)
        #expect(try savedFilterRow("filter-1", at: url).name == "New")
        #expect(try savedFilterRow("filter-1", at: url).conditions == raw)
        let emitted = try support.storedCRDTMessages(at: url)
        #expect(emitted.map(\.column) == ["name"])

        let clockBefore = await database.localClock
        let pendingBefore = try await database.pendingLocalSyncMessageCount()
        var noOpBuilder = LocalFirstSyncMessageBuilder()
        let unchanged = try await SavedFilterSQL.updateSavedTransactionFilter(
            SavedTransactionFilterUpdate(filterID: "filter-1", name: "New", conditions: nil, join: nil),
            builder: &noOpBuilder,
            in: database
        )
        #expect(!unchanged.changed)
        #expect(await database.localClock == clockBefore)
        #expect(try await database.pendingLocalSyncMessageCount() == pendingBefore)
        #expect(try support.storedCRDTMessages(at: url).count == 1)
    }

    @Test func duplicateNamePrecedesEquivalentConditionsAndUpdateRejectsLivePeer() async throws {
        let raw = #"[{"field":"account","op":"is","value":"checking","type":"id"}]"#
        let url = try fixture(filterRows: """
            INSERT INTO transaction_filters VALUES ('aSelf', 'Self', '\(raw)', 'and', 0);
            INSERT INTO transaction_filters VALUES ('zPeer', 'Peer', '\(raw)', 'and', 0);
            """)
        let database = try await TestDatabaseFixtures.openedDatabase(at: url, localNodeID: "savedfilternode")
        let condition = try #require(SavedFilterCondition(.account(.equals("checking"))))

        do {
            var builder = LocalFirstSyncMessageBuilder()
            _ = try await SavedFilterSQL.updateSavedTransactionFilter(
                SavedTransactionFilterUpdate(filterID: "aSelf", name: "Peer", conditions: [condition], join: .and),
                builder: &builder,
                in: database
            )
            Issue.record("Duplicate names must be rejected before condition equivalence")
        } catch {
            #expect(error.localizedDescription.contains("already a saved filter named Peer"))
        }

        do {
            var builder = LocalFirstSyncMessageBuilder()
            _ = try await SavedFilterSQL.updateSavedTransactionFilter(
                SavedTransactionFilterUpdate(filterID: "aSelf", name: "Self", conditions: [condition], join: .and),
                builder: &builder,
                in: database
            )
            Issue.record("An equivalent live peer must be rejected while self is excluded")
        } catch {
            #expect(error.localizedDescription.contains("already saved as Peer"))
        }
        #expect(try support.storedCRDTMessages(at: url).isEmpty)
        #expect(try savedFilterRow("aSelf", at: url).name == "Self")
        #expect(try savedFilterRow("zPeer", at: url).name == "Peer")
    }

    @Test func createAllowsSupportedMultiIDArrayEvenWhenPeerHasSameValues() async throws {
        let raw = #"[{"field":"account","op":"oneOf","value":["acct-a","acct-b"],"type":"id"}]"#
        let url = try fixture(filterRows: "INSERT INTO transaction_filters VALUES ('existing', 'Existing', '\(raw)', 'and', 0);")
        let database = try await TestDatabaseFixtures.openedDatabase(at: url, localNodeID: "savedfilternode")
        let condition = try #require(SavedFilterCondition(.account(.oneOf(["acct-a", "acct-b"]))))

        var builder = LocalFirstSyncMessageBuilder()
        let created = try await SavedFilterSQL.createSavedTransactionFilter(
            id: "created",
            draft: SavedTransactionFilterDraft(name: "Another name", conditions: [condition], join: .and),
            builder: &builder,
            in: database
        )
        #expect(created.changed)
        #expect(try savedFilterRow("created", at: url).name == "Another name")
        #expect(try savedFilterRow("created", at: url).conditions != nil)
        #expect(try await database.pendingLocalSyncMessageCount() == 4)
    }

    /// The same conditions in another key order, another sequence, twice, without a join, or with the
    /// payee under the name earlier versions stored, are nothing to write.
    @Test(arguments: [
        (#"[{"value":"checking","type":"id","op":"is","field":"account"},{"field":"payee","op":"is","value":"p"}]"#,
         #"[{"field":"payee","op":"is","value":"p"},{"field":"account","op":"is","value":"checking","type":"id"}]"#),
        (#"[{"field":"account","op":"onBudget","value":"abc"},{"field":"account","op":"onBudget","value":"abc"}]"#,
         #"[{"value":"abc","op":"onBudget","field":"account"},{"value":"abc","op":"onBudget","field":"account"}]"#),
        (#"[{"field":"description","op":"is","value":"p","type":"id"}]"#, #"[{"field":"payee","op":"is","value":"p","type":"id"}]"#),
    ])
    func savingTheSameConditionsSendsNothing(stored: String, saved: String) async throws {
        let url = try fixture(filterRows: "INSERT INTO transaction_filters VALUES ('filter-1', 'Old', '\(stored)', NULL, 0);")
        let database = try await TestDatabaseFixtures.openedDatabase(at: url, localNodeID: "savedfilternode")
        var builder = LocalFirstSyncMessageBuilder()
        let conditions = SavedFilterCondition.stored(saved)
        #expect(!conditions.isEmpty)
        let receipt = try await SavedFilterSQL.updateSavedTransactionFilter(
            SavedTransactionFilterUpdate(filterID: "filter-1", name: nil, conditions: conditions, join: .and),
            builder: &builder, in: database
        )
        #expect(!receipt.changed)
        #expect(try savedFilterRow("filter-1", at: url).conditions == stored)
        #expect(try support.storedCRDTMessages(at: url).isEmpty)
    }

    /// A condition edit started before another device's rename arrived. One of two equal conditions
    /// removed is a change, though the rows stay the same.
    @Test func aConditionSaveSendsNoNameAndSeesARemovedDuplicate() async throws {
        let twice = #"[{"field":"account","op":"onBudget","value":"abc"},{"field":"account","op":"onBudget","value":"abc"}]"#
        let url = try fixture(filterRows: "INSERT INTO transaction_filters VALUES ('filter-1', 'Renamed elsewhere', '\(twice)', 'and', 0);")
        let database = try await TestDatabaseFixtures.openedDatabase(at: url, localNodeID: "savedfilternode")
        var builder = LocalFirstSyncMessageBuilder()
        let conditions = Array(SavedFilterCondition.stored(twice).dropFirst())
        let receipt = try await SavedFilterSQL.updateSavedTransactionFilter(
            SavedTransactionFilterUpdate(filterID: "filter-1", name: nil, conditions: conditions, join: .and),
            builder: &builder, in: database
        )
        #expect(receipt.changed)
        #expect(try savedFilterRow("filter-1", at: url).name == "Renamed elsewhere")
        #expect(try savedFilterRow("filter-1", at: url).conditions == #"[{"field":"account","op":"onBudget","value":"abc"}]"#)
        #expect(try support.storedCRDTMessages(at: url).map(\.column) == ["conditions", "conditions_op"])
    }

    @Test func payeeFieldRepairRenamesOnlyLiveFiltersThatNeedItAndRunsOnce() async throws {
        let stored = #"[{"customName":"kept","field":"description","op":"oneOf","type":"id","value":["p"]},{"field":"notes","op":"is","value":"description"}]"#
        let repaired = stored.replacingOccurrences(of: #""field":"description""#, with: #""field":"payee""#)
        let clean = #"[{"field":"notes","op":"is","value":"description"}]"#
        let url = try fixture(filterRows: """
            INSERT INTO transaction_filters VALUES ('old', 'Old', '\(stored)', 'or', 0);
            INSERT INTO transaction_filters VALUES ('clean', 'Clean', '\(clean)', 'and', 0);
            INSERT INTO transaction_filters VALUES ('deleted', 'Deleted', '\(stored)', 'and', 1);
            """)
        let database = try await TestDatabaseFixtures.openedDatabase(at: url, localNodeID: "savedfilternode")
        var builder = LocalFirstSyncMessageBuilder()

        #expect(try await SavedFilterSQL.repairPayeeFields(builder: &builder, in: database) != nil)
        let decoder = JSONDecoder()
        let rewritten = try #require(try savedFilterRow("old", at: url).conditions)
        let expected = try decoder.decode(RuleJSONValue.self, from: Data(repaired.utf8))
        #expect(try decoder.decode(RuleJSONValue.self, from: Data(rewritten.utf8)) == expected)
        #expect(try savedFilterRow("clean", at: url).conditions == clean)
        #expect(try savedFilterRow("deleted", at: url).conditions == stored)
        #expect(try support.storedCRDTMessages(at: url).map(\.column) == ["conditions"])

        #expect(try await SavedFilterSQL.repairPayeeFields(builder: &builder, in: database) == nil)
        #expect(try support.storedCRDTMessages(at: url).count == 1)
    }

    @Test func deleteTombstonesUnsupportedFilterWithoutRewritingItsRawConditions() async throws {
        let raw = #"[{"field":"future_condition","op":"is","value":{"opaque":true}}]"#
        let url = try fixture(filterRows: "INSERT INTO transaction_filters VALUES ('unsupported', 'Future', '\(raw)', 'and', 0);")
        let database = try await TestDatabaseFixtures.openedDatabase(at: url, localNodeID: "savedfilternode")
        var builder = LocalFirstSyncMessageBuilder()
        #expect(try await SavedFilterSQL.deleteSavedTransactionFilter(id: "unsupported", builder: &builder, in: database).changed)
        #expect(try savedFilterRow("unsupported", at: url).conditions == raw)
        #expect(try savedFilterRow("unsupported", at: url).tombstone == 1)
        #expect(try support.storedCRDTMessages(at: url).map(\.column) == ["tombstone"])
    }

    @Test func deleteTreatsNullTombstoneAsLive() async throws {
        let raw = #"[{"field":"amount","op":"gt","value":100}]"#
        let url = try fixture(filterRows: "INSERT INTO transaction_filters VALUES ('null-tombstone', 'Legacy', '\(raw)', 'and', NULL);")
        let database = try await TestDatabaseFixtures.openedDatabase(at: url, localNodeID: "savedfilternode")
        var builder = LocalFirstSyncMessageBuilder()
        #expect(try await SavedFilterSQL.deleteSavedTransactionFilter(id: "null-tombstone", builder: &builder, in: database).changed)
        #expect(try savedFilterRow("null-tombstone", at: url).tombstone == 1)
    }

    private func fixture(filterRows: String) throws -> URL {
        try support.makeSQLiteFixture(extraSQL: """
            CREATE TABLE transaction_filters (
                id TEXT PRIMARY KEY, name TEXT, conditions TEXT, conditions_op TEXT, tombstone INTEGER
            );
            \(filterRows)
            """)
    }

    private func savedFilterRow(_ id: String, at url: URL) throws -> (name: String?, conditions: String?, tombstone: Int?) {
        let queue = try DatabaseQueue(path: url.path)
        return try queue.readSync { db in
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT name, conditions, tombstone FROM transaction_filters WHERE id = ?",
                arguments: [id]
            ) else { return (nil, nil, nil) }
            return (row["name"], row["conditions"], row["tombstone"])
        }
    }
}
