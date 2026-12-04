import Foundation
import GRDB
@testable import Actualist

/// Replays the BudgetNotes oracle contract through the production note commands: the world Actual's
/// handlers left (accounts, category groups, categories, notes) is seeded into a starter-schema budget;
/// a write case saves the note through `EntityNoteWorkflows.setEntityNoteAndRefresh` and compares the net
/// CRDT writes and the notes rows with what Actual's `notes-save` left; a read case compares whether the
/// production read shows a note with what Actual's notes button shows.
/// `scripts/budget-notes-parity/README.md` lists what is compared.
@MainActor
enum BudgetNotesOracleReplay {
    static let domain = "BudgetNotes"
    static let fileName = "budget-notes-contract.json"
    private static let seededTables = ["accounts", "category_groups", "categories", "category_mapping", "notes"]

    static func expected(_ entry: [String: Any]) throws -> OracleValue {
        if try OracleJSON.string(entry, "kind") == "read" {
            return .object(["hasNotes": try OracleValue(json: entry["hasNotes"] ?? NSNull())])
        }
        var fields: [String: OracleValue] = [
            "writes": OracleWriteReplay.sortedWrites(try OracleValue(json: entry["writes"] ?? NSNull())),
            "notes": try OracleValue(json: entry["notes"] ?? NSNull()).sortedByID,
        ]
        // A note Actual's modal does not send has no outcome to compare.
        if !(entry["handlerCall"] is NSNull) {
            fields["outcome"] = .string(entry["handlerError"] == nil ? "ok" : "refused")
        }
        return .object(fields)
    }

    static func replay(entry: [String: Any]) async throws -> OracleValue {
        let permit = await OracleReplayGate.shared.acquire()
        defer { permit.release() }
        let harness = try await OracleWorldStore(world: try OracleJSON.object(entry["before"], "before"), tables: seededTables)
        defer { harness.remove() }
        let input = try OracleJSON.object(entry["input"], "input")
        let target = try Self.target(try OracleJSON.object(input["target"], "target"))

        if try OracleJSON.string(entry, "kind") == "read" {
            let body = try await harness.store.entityNotes.entityNote(target: target, budgetID: OracleWorldStore.budgetID)
            return .object(["hasNotes": .number(body.hasUserNote ? 1 : 0)])
        }

        var outcome = "ok"
        do {
            try await harness.store.entityNotes.setEntityNoteAndRefresh(
                target: target,
                userBody: try OracleJSON.string(input, "userBody"),
                budgetID: OracleWorldStore.budgetID
            )
        } catch {
            outcome = "refused"
        }
        let messages = try await harness.database.pendingLocalSyncMessages(limit: 100_000).map(\.message)
        var fields: [String: OracleValue] = [
            "writes": OracleWriteReplay.sortedWrites(OracleWriteReplay.netWrites(messages)),
            "notes": try await readNotes(harness.database),
        ]
        if !(entry["handlerCall"] is NSNull) {
            fields["outcome"] = .string(outcome)
        }
        return .object(fields)
    }

    private static func target(_ target: [String: Any]) throws -> ActualNoteTarget {
        let entityID = try OracleJSON.string(target, "entityID")
        let made: ActualNoteTarget?
        switch try OracleJSON.string(target, "kind") {
        case "category": made = .category(id: entityID, title: "Note")
        case "categoryGroup": made = .categoryGroup(id: entityID, title: "Note")
        case "account": made = .account(id: entityID, title: "Note")
        case "budgetMonth": made = .budgetMonth(month: entityID, title: "Note")
        default: made = nil
        }
        guard let made else { throw OracleReplayError.malformedFixture("unknown note target") }
        guard made.noteID == (try OracleJSON.string(target, "noteID")) else {
            throw OracleReplayError.malformedFixture("note id \(made.noteID) differs from the id Actual saves under")
        }
        return made
    }

    private static func readNotes(_ database: BudgetDatabase) async throws -> OracleValue {
        let queue = await database.queue
        return try await queue.read { db -> OracleValue in
            .array(try Row.fetchAll(db, sql: "SELECT id, note FROM notes ORDER BY id").map { row in
                .object([
                    "id": OracleValue.databaseValue(row["id"]),
                    "note": OracleValue.databaseValue(row["note"]),
                ])
            })
        }
    }
}
