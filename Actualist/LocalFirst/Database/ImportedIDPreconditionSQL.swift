import Foundation
import GRDB

/// `imported_id` values an import is about to insert on one account.
/// The commit transaction re-checks them, because a remote row can land
/// between the import's read and its write.
struct ImportedIDAbsence: Sendable {
    let accountID: String
    let importedIDs: Set<String>

    init(accountID: String, importedIDs: some Sequence<String>) {
        self.accountID = accountID
        self.importedIDs = Set(importedIDs.compactMap(ImportedIDPreconditionSQL.normalizedImportedID))
    }
}

/// Concurrency 5.2c (audit CA-12): the matched rows an import will update,
/// exactly as the review saw them. The commit transaction re-reads them, so
/// an edit (local or synced) made after the review is not overwritten.
struct MatchedRowsUnchanged: Sendable {
    let accountID: String
    let reviewed: [BankSyncReconciliation.Existing]
}

enum ImportedIDPreconditionSQL {
    /// Ids compare exactly, as upstream's `imported_id = ?` does (sync.ts ~850):
    /// whitespace is trimmed and nothing else changes, so `A1` and `a1` are
    /// different ids for every importer.
    static func normalizedImportedID(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Live imported ids on an account, trimmed (see `normalizedImportedID`).
    static func existingImportedIDs(accountID: String, in database: isolated BudgetDatabase, db: Database) throws -> Set<String> {
        var result: Set<String> = []
        try visitImportedIDs(accountID: accountID, in: database, db: db) { id, _ in result.insert(id) }
        return result
    }

    /// An explicit second copy may share a statement ID with a reviewed row.
    /// Include the local IDs so a third copy appearing during review still conflicts.
    static func owners(
        of ids: Set<String>, accountID: String, in database: isolated BudgetDatabase, db: Database
    ) throws -> [String: Set<String>] {
        guard !ids.isEmpty else { return [:] }
        var owners: [String: Set<String>] = [:]
        try visitImportedIDs(accountID: accountID, in: database, db: db) { id, owner in
            if ids.contains(id) { owners[id, default: []].insert(owner) }
        }
        return owners
    }

    private static func visitImportedIDs(
        accountID: String, in database: isolated BudgetDatabase, db: Database, visit: (String, String) -> Void
    ) throws {
        guard try database.tableExists("transactions", db: db) else {
            return
        }
        let columns = try database.columnSet(for: "transactions", db: db)
        guard let importedIDColumn = TransactionRowColumns.importedID(in: columns),
              let accountColumn = TransactionRowColumns.account(in: columns) else {
            return
        }
        let cursor = try Row.fetchCursor(
            db,
            sql: """
                SELECT id, \(importedIDColumn)
                FROM transactions
                WHERE \(accountColumn) = ?
                  AND \(importedIDColumn) IS NOT NULL
                  AND \(database.predicateForLiveRows(columns: columns))
                """,
            arguments: [accountID]
        )
        while let row = try cursor.next() {
            guard let rawID: String = row[1], let id = normalizedImportedID(rawID),
                  let owner: String = row[0] else { continue }
            visit(id, owner)
        }
    }

    static func validateImportedIDsAbsent(_ expected: ImportedIDAbsence?, in database: isolated BudgetDatabase, db: Database) throws {
        guard let expected, !expected.importedIDs.isEmpty else { return }
        let existing = try existingImportedIDs(accountID: expected.accountID, in: database, db: db)
        guard existing.isDisjoint(with: expected.importedIDs) else {
            throw LocalFirstError.importedTransactionConflict
        }
    }

    static func validateMatchedRowsUnchanged(
        _ expected: MatchedRowsUnchanged?, in database: isolated BudgetDatabase, db: Database,
        conflict: (Int) -> any Error = { _ in LocalFirstError.importedTransactionConflict }
    ) throws {
        guard let expected, !expected.reviewed.isEmpty else { return }
        let ids = expected.reviewed.map(\.id)
        var current: [String: BankSyncReconciliation.Existing] = [:]
        for start in stride(from: 0, to: ids.count, by: 500) {
            let chunk = Array(ids[start..<min(start + 500, ids.count)])
            for row in try BankSyncMatchSQL.bankSyncExistingRows(
                accountID: expected.accountID,
                window: 0...99_999_999,
                idChunk: chunk,
                importedIDChunk: [],
                in: database,
                db: db
            ) {
                current[row.id] = row
            }
        }
        for (index, reviewed) in expected.reviewed.enumerated() where current[reviewed.id] != reviewed {
            throw conflict(index)
        }
    }
}
