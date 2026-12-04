import Foundation
@testable import Actualist

/// Replays the CommonPayees oracle contract: each case's accounts, payees, payee mapping and
/// transactions are seeded into a starter-schema budget with the transactions dated from the real day by
/// the case's day offsets, and the production payee picker order (`PayeeSQL.fetchPayees`) is compared
/// with Actual's `common-payees-get` followed by the rest of `payees-get`.
/// `scripts/common-payees-parity/README.md` lists what is compared.
@MainActor
enum CommonPayeesOracleReplay {
    static let domain = "CommonPayees"
    static let fileName = "common-payees-contract.json"
    private static let seededTables = ["accounts", "payees", "payee_mapping", "transactions"]

    /// Actual's common payees in its order, then every other listed payee in `payees-get` order.
    static func expected(_ entry: [String: Any]) throws -> OracleValue {
        let common = try OracleJSON.objects(entry["common"], "common").map { try OracleJSON.string($0, "id") }
        let listed = (entry["listed"] as? [String]) ?? []
        let order = common + listed.filter { !common.contains($0) }
        return .object(["order": .array(order.map(OracleValue.string))])
    }

    static func replay(entry: [String: Any]) async throws -> OracleValue {
        let permit = await OracleReplayGate.shared.acquire()
        defer { permit.release() }
        var world = try OracleJSON.object(entry["world"], "world")
        // Actual's own clock is fixed at 2017-01-01 under test; Actualist's window ends on the real day.
        let offsets = (entry["offsets"] as? [String: Int]) ?? [:]
        let today = ActualDateOnly.today(now: Date(), timeZone: .autoupdatingCurrent)
        world["transactions"] = try OracleJSON.objects(world["transactions"], "transactions").map { row in
            var row = row
            if let id = row["id"] as? String, let offset = offsets[id],
               let day = ActualDateOnly.shiftedDayID(today, byDays: offset) {
                row["date"] = PackedDate.packed(fromISO: day)
            }
            return row
        }
        let harness = try await OracleWorldStore(world: world, tables: seededTables)
        defer { harness.remove() }
        let payees = try await PayeeSQL.fetchPayees(in: harness.database)
        return .object(["order": .array(payees.compactMap(\.id).map(OracleValue.string))])
    }
}
