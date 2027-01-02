import Foundation
import GRDB

/// Reads of the live category groups by their own IDs, hidden and income ones included.
enum CategoryGroupSQL {
    static func fetchCategoryGroups(in database: isolated BudgetDatabase) throws -> [CategoryGroupChoice] {
        try database.queue.read { db in
            guard try database.tableExists("category_groups", db: db) else { return [] }
            let columns = try database.columnSet(for: "category_groups", db: db)
            guard columns.contains("id"), columns.contains("name") else { return [] }
            let order = ActualSortOrder.byName(columns: columns)
            return try Row.fetchAll(
                db,
                sql: """
                    SELECT id, name
                    FROM category_groups
                    WHERE \(database.predicateForLiveRows(columns: columns))
                    ORDER BY \(order)
                    """
            ).compactMap { row in
                guard let id = row["id"] as String? else { return nil }
                return CategoryGroupChoice(id: id, name: row["name"] ?? "")
            }
        }
    }

    /// What Actual's category and group pickers offer (`get-categories`): every live group, and the live
    /// categories of those groups.
    static func fetchCategoryChoices(in database: isolated BudgetDatabase) throws -> CategoryChoices {
        let groups = try fetchCategoryGroups(in: database)
        let groupIDs = Set(groups.map(\.id))
        let categories = try CategorySQL.fetchCategories(in: database).filter { category in
            category.groupID.map(groupIDs.contains) ?? false
        }
        return CategoryChoices(groups: groups, categories: categories)
    }
}
