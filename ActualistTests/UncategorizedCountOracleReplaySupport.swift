import Foundation
import GRDB
@testable import Actualist

/// Replays the UncategorizedCount oracle contract: the world Actual's handlers left (accounts, payees,
/// categories and their mappings, transactions) is seeded into a starter-schema budget, and the
/// production reads answer what Actual's title-bar count and Uncategorized list queries answered.
/// `scripts/uncategorized-count-parity/README.md` lists what is compared.
@MainActor
enum UncategorizedCountOracleReplay {
    static let domain = "UncategorizedCount"
    static let fileName = "uncategorized-count-contract.json"
    private static let month = "2026-09"
    private static let seededTables = [
        "accounts", "payees", "payee_mapping", "category_groups", "categories", "category_mapping", "transactions",
    ]

    /// What Actual recorded for the case, in comparison form.
    static func expected(_ entry: [String: Any]) throws -> OracleValue {
        switch try OracleJSON.string(entry, "kind") {
        case "transaction":
            return .object([
                "counted": try OracleValue(json: entry["counted"] ?? NSNull()),
                "listedMobile": try OracleValue(json: entry["listedMobile"] ?? NSNull()),
            ])
        case "total":
            let lists = try OracleJSON.object(entry["lists"], "lists")
            return .object([
                "value": try OracleValue(json: entry["value"] ?? NSNull()),
                "listedMobile": try OracleValue(json: lists["mobile"] ?? NSNull()),
            ])
        default:
            throw OracleReplayError.malformedFixture("unknown case kind")
        }
    }

    /// What the production reads answer for the case: the Uncategorized sheet's list
    /// (`TransactionWorkflows.uncategorizedTransactions`) and the Budget screen's count
    /// (`TransactionReadSQL.fetchUncategorizedTransactionCount`).
    static func replay(entry: [String: Any], world: [String: Any]) async throws -> OracleValue {
        let permit = await OracleReplayGate.shared.acquire()
        defer { permit.release() }
        let harness = try await OracleWorldStore(world: world, tables: seededTables)
        defer { harness.remove() }
        let listed = try await harness.store.transactions
            .uncategorizedTransactions(budgetID: OracleWorldStore.budgetID, month: month)
            .transactions.compactMap(\.id)
        switch try OracleJSON.string(entry, "kind") {
        case "transaction":
            let input = try OracleJSON.object(entry["input"], "input")
            let id = try OracleJSON.string(try OracleJSON.object(input["row"], "row"), "id")
            let member: OracleValue = .number(listed.contains(id) ? 1 : 0)
            return .object(["counted": member, "listedMobile": member])
        case "total":
            let count = try await TransactionReadSQL.fetchUncategorizedTransactionCount(in: harness.database)
            return .object([
                "value": .number(Double(count)),
                "listedMobile": .array(listed.sorted().map(OracleValue.string)),
            ])
        default:
            throw OracleReplayError.malformedFixture("unknown case kind")
        }
    }
}
