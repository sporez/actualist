import Foundation

/// Which sync datasets may write local tables.
///
/// Upstream `applyMessages` (`packages/loot-core/src/server/sync/index.ts`)
/// applies every dataset except `prefs` to the budget database and has no
/// denylist, because only trusted peers of the same budget write messages. This
/// client also keeps its own tables (identity, action log, outbox, checkpoint)
/// in the budget file, and several upstream bookkeeping tables have no `id`
/// column, so a hostile or buggy message naming them would corrupt local state
/// or fail every later sync. Such datasets are stored in `messages_crdt` for
/// timestamp and merkle bookkeeping but never applied.
enum ActualSyncDatasetPolicy {
    /// Prefix of every table, index, and trigger this client adds to a budget
    /// file. Sanitising a portable or downloaded file strips by this prefix.
    static let localTablePrefix = "actualist_"

    private static let reservedPrefixes = [
        "sqlite_", localTablePrefix, "messages_", "kvcache", "__", "db_version"
    ]

    /// Every synced table of the pinned Actual schema.
    static let knownTables: Set<String> = [
        "account_groups", "accounts", "banks", "categories", "category_groups", "category_mapping",
        "cleanup_groups", "created_budgets", "custom_reports", "dashboard", "dashboard_pages", "notes",
        "payee_locations", "payee_mapping", "payees", "pending_transactions", "preferences",
        "reflect_budgets", "rules", "schedules", "schedules_json_paths", "schedules_next_date", "tags",
        "transaction_filters", "transactions", "zero_budget_months", "zero_budgets"
    ]

    /// Stored but never applied, as upstream does: it has no table.
    static let unappliedDataset = "prefs"

    /// A table a newer Actual may have added. What it feeds is not known here.
    static func isUnknown(_ dataset: String) -> Bool {
        let name = dataset.lowercased()
        return name != unappliedDataset && !knownTables.contains(name) && !isReserved(name)
    }

    /// SQLite table names are case-insensitive, so match case-insensitively.
    static func isReserved(_ dataset: String) -> Bool {
        let name = dataset.lowercased()
        return reservedPrefixes.contains { name.hasPrefix($0) }
    }
}
