import Foundation
import GRDB
@testable import Actualist

/// Replays the CleanupGroups oracle contract's orphan cases: each case's categories, category groups
/// and cleanup groups are seeded into a starter-schema budget, a template is applied to one category
/// (the apply is where Actualist tombstones orphaned cleanup groups), and the cleanup group rows are
/// compared with what Actual's `tombstoneOrphanCleanupGroups` left, along with whether the step failed.
/// `scripts/cleanup-groups-parity/README.md` lists what is compared.
@MainActor
enum CleanupGroupsOracleReplay {
    static let domain = "CleanupGroups"
    static let fileName = "cleanup-groups-contract.json"
    private static let seededTables = ["category_groups", "categories", "category_mapping", "cleanup_groups"]
    /// The one stored template the replay applies, so the apply has a category to plan for.
    private static let template = #"[{"directive":"template","type":"simple","monthly":10,"priority":0}]"#

    static func expected(_ entry: [String: Any]) throws -> OracleValue {
        let after = try OracleJSON.object(entry["after"], "after")
        var fields: [String: OracleValue] = [
            "cleanupGroups": try OracleValue(json: after["cleanup_groups"] ?? NSNull()).sortedByID,
            "failed": .number(entry["error"] == nil ? 0 : 1),
        ]
        // Actualist's apply is atomic, even when the cleanup query refuses it.
        if entry["error"] != nil { fields["queuedWritesAfterFailure"] = .number(0) }
        return .object(fields)
    }

    static func replay(entry: [String: Any]) async throws -> OracleValue {
        let permit = await TestFixtureGate.shared.acquire()
        defer { permit.release() }
        var world = try OracleJSON.object(entry["before"], "before")
        world["categories"] = try OracleJSON.objects(world["categories"], "categories").map { row in
            var row = row
            if row["id"] as? String == "cat-a" {
                row["goal_def"] = template
                row["template_settings"] = #"{"source":"ui"}"#
            }
            return row
        }
        let harness = try await OracleWorldStore(world: world, tables: seededTables)
        defer { harness.remove() }
        var failed = false
        do {
            _ = try await harness.store.budget.applyBudgetTemplateAndRefresh(
                command: .category("cat-a"),
                budgetID: OracleWorldStore.budgetID,
                month: "2026-07",
                didApply: {}
            )
        } catch LocalFirstError.refusedChange {
            failed = true
        }
        let queue = await harness.database.queue
        let rows = try await queue.read { db -> OracleValue in
            .array(try Row.fetchAll(db, sql: "SELECT id, name, tombstone FROM cleanup_groups ORDER BY id").map { row in
                .object(Dictionary(uniqueKeysWithValues: ["id", "name", "tombstone"].map { ($0, OracleValue.databaseValue(row[$0])) }))
            })
        }
        var fields: [String: OracleValue] = ["cleanupGroups": rows, "failed": .number(failed ? 1 : 0)]
        if failed {
            let queued = try await harness.database.pendingLocalSyncMessages(limit: 1)
            fields["queuedWritesAfterFailure"] = .number(Double(queued.count))
        }
        return .object(fields)
    }
}
