import Foundation

/// One stored cell a payee action can write: a `payees` column, or the row's
/// `payee_mapping` target.
struct PayeeActionCell: Codable, Hashable, Sendable {
    enum Column: String, Codable, Sendable {
        case name
        case favorite
        case learnCategories
        case tombstone
        case mappingTarget
    }

    var payeeID: String
    var column: Column
}

enum PayeeCellValue: Codable, Equatable, Sendable {
    /// The row did not exist.
    case absent
    case null
    case flag(Bool)
    case text(String)

    var text: String? {
        if case .text(let text) = self { text } else { nil }
    }
}

/// A cell a payee action is about to write, before the live value is read.
struct PayeeCellWrite: Equatable, Sendable {
    var cell: PayeeActionCell
    var value: PayeeCellValue

    init(_ payeeID: String, _ column: PayeeActionCell.Column, _ value: PayeeCellValue) {
        cell = PayeeActionCell(payeeID: payeeID, column: column)
        self.value = value
    }
}

/// A `PayeeCellWrite` with the live value it replaced. A created payee's
/// tombstone counts as set before, because Actual undoes a create by
/// tombstoning the row.
struct PayeeCellChange: Codable, Equatable, Sendable {
    var cell: PayeeActionCell
    var change: BudgetCellChange<PayeeCellValue>
}

/// What the undo of a payee or category-learning action compares with the
/// recorded values. A cell with no entry has no row.
struct PayeeActionLiveCells: Equatable, Sendable {
    var cells: [PayeeActionCell: PayeeCellValue] = [:]
    /// The stored `learn-categories` preference; nil when there is none.
    var learningPreference: String?
}
