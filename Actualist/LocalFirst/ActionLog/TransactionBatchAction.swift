import Foundation

enum TransactionBatchActionKind: String, Codable, Sendable {
    case clear
    case categorize
    case delete
    case makeTransfer
}

struct TransactionBatchBudgetAction: Codable, Equatable, Sendable {
    let operation: TransactionBatchActionKind
    let selectedCount: Int
    let changedCount: Int
    let clearTarget: Bool?
    let categoryID: String?
}

/// Full physical row state needed to refuse a stale undo and restore a batch.
/// `columns` distinguishes a schema-absent cell from a stored SQL NULL.
struct TransactionBatchTransactionSnapshot: Codable, Equatable, Sendable {
    let id: String
    let columns: [String]
    let accountID: String?
    let dateValue: Int?
    let amount: Int?
    let payeeID: String?
    var categoryID: String?
    let notes: String?
    let cleared: Bool?
    let reconciled: Bool?
    let tombstone: Bool?
    let isParent: Bool?
    let isChild: Bool?
    let parentID: String?
    let transferID: String?
    let sortOrder: Double?
    let splitError: String?
    let startingBalance: Bool?
    let scheduleID: String?
    let importedID: String?
    let importedPayee: String?
    let importedDescription: String?

    /// An Actual budget stores the imported payee in `imported_description`;
    /// `imported_payee` is the other spelling some schemas use.
    var effectiveImportedPayee: String? { importedPayee ?? importedDescription }

    /// `categoryID` keeps the stored cell so Undo restores it exactly. Actual's
    /// batch edit stores '' for no category, which means the same as null.
    var assignedCategoryID: String? { categoryID.flatMap { $0.isEmpty ? nil : $0 } }

    func matches(_ other: TransactionBatchTransactionSnapshot) -> Bool {
        self == other
    }
}

struct TransactionBatchActionDescriptor: Equatable, Sendable {
    let operation: TransactionBatchActionKind
    let selectedTransactionIDs: [String]
    let snapshotTransactionIDs: [String]
    let affectedTransactionIDs: [String]
    let categoryID: String?
    let clearTarget: Bool?
}

struct TransactionBatchTransactionInverse: Codable, Equatable, Sendable {
    let operation: TransactionBatchActionKind
    let selectedTransactionIDs: [String]
    var beforeSnapshots: [TransactionBatchTransactionSnapshot]
    var afterSnapshots: [TransactionBatchTransactionSnapshot]
    var learning: BudgetActionLearningSideEffect
    /// Categories the before rows named that were already deleted at the action. Undo may put these
    /// back; one deleted since still blocks it. Only Make Transfer records them.
    var obsoleteCategoryIDs: [String]? = nil
}
