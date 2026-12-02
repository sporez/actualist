import Foundation
import GRDB

/// `id → name` for a table with `id` and `name` columns (accounts, payees,
/// category groups). Empty when the table or either column is missing. A
/// NULL name reads as "", a row without an id is skipped, and a repeated id
/// keeps the last row.
enum EntityNameMapSQL {
    static func names(
        table: String,
        liveOnly: Bool,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> [String: String] {
        guard try database.tableExists(table, db: db) else { return [:] }
        let columns = try database.columnSet(for: table, db: db)
        guard columns.contains("id"), columns.contains("name") else { return [:] }
        let filter = liveOnly ? " WHERE \(database.predicateForLiveRows(columns: columns))" : ""
        return Dictionary(
            try Row.fetchAll(db, sql: "SELECT id, name FROM \(table)\(filter)").compactMap { row -> (String, String)? in
                guard let id = row["id"] as String? else { return nil }
                return (id, row["name"] as String? ?? "")
            },
            uniquingKeysWith: { _, latest in latest }
        )
    }
}
