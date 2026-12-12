import Foundation
import GRDB

/// The one definition of which History rows take part in the strict-LIFO undo
/// order. `HistoryViewModel` picks the undoable row with `undoCandidate(in:)`; the
/// commit-time check counts newer rows with `participatingRowsFilter`. Both derive
/// from the same two facts: rows that recorded an undo, and sources that are user
/// gestures.
enum BudgetActionUndoOrder {
    /// The only row that can be undone now: the newest applied one that takes part.
    /// `records` are newest first.
    static func undoCandidate(in records: [BudgetActionRecord]) -> BudgetActionRecord? {
        records.first { $0.status == .applied && participates($0) }
    }

    static func participates(_ record: BudgetActionRecord) -> Bool {
        takesSlot(record) && record.source != .automatic
    }

    /// SQL for `participates(_:)` over `actualist_action_log` rows.
    static var participatingRowsFilter: (sql: String, arguments: [String]) {
        let slots = slotRowsFilter
        return ("\(slots.sql) AND source <> ?", slots.arguments + [BudgetActionSource.automatic.rawValue])
    }

    /// Whether the row recorded what its undo needs, and so counts toward
    /// retention: every money-flow row, and a payee or category-learning row with
    /// `changes`.
    static func takesSlot(_ record: BudgetActionRecord) -> Bool {
        switch record.inverse {
        case .payee(let payee): payee.changes != nil
        case .learningPref(let learning): learning.changes != nil
        default: record.kind.isMoneyFlow
        }
    }

    /// SQL for `takesSlot(_:)`.
    static var slotRowsFilter: (sql: String, arguments: [String]) {
        let moneyFlow = BudgetActionKind.moneyFlowRawValues
        let placeholders = moneyFlow.map { _ in "?" }.joined(separator: ", ")
        return (
            """
            (kind IN (\(placeholders))
             OR (kind IN (?, ?)
                 AND CASE WHEN json_valid(inverse_json)
                          THEN json_extract(inverse_json, '$.payload.payload.changes') IS NOT NULL
                          ELSE 0 END))
            """,
            moneyFlow + [BudgetActionKind.payee.rawValue, BudgetActionKind.learningPref.rawValue]
        )
    }
}
