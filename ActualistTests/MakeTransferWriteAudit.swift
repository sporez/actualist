import Foundation

/// Compares the messages Actualist sends for a Make Transfer case, or for its undo, with Actual's raw
/// ones. Actual sends both whole rows and Actualist only the cells that change, so every other cell is
/// checked too: Actual sends each once, with the value it already holds or, for a flag stored as text,
/// exactly the one in `coerced`. Nothing is masked, `sort_order` included, and a repeated write counts.
struct MakeTransferWriteAudit {
    typealias Write = UndoReconcileOracleReplay.Write

    /// The columns of Actual's whole-row update.
    private static let columns = [
        "acct", "amount", "category", "cleared", "date", "description", "error", "financial_id",
        "imported_description", "isChild", "isParent", "notes", "parent_id", "raw_synced_data", "reconciled",
        "schedule", "sort_order", "starting_balance_flag", "tombstone", "transferred_id",
    ]

    /// The two linked rows.
    let rows: [String]
    /// The cells that change, as `row.column`.
    let changed: Set<String>
    /// Flags stored as text, as `row.column`, with the value Actual writes over them. Its query reads any
    /// text as false, so the link writes 0, and its undo puts the text back. Actualist leaves them alone.
    let coerced: [String: OracleValue]
    /// Every cell of the rows before the messages, by `dataset.row.column`.
    let stored: [String: OracleValue]
    var actual: [Write]
    var ours: [Write]

    var problems: [String] {
        let changedCells = Set(changed.map { "transactions.\($0)" })
        let coercedCells = Dictionary(uniqueKeysWithValues: coerced.map { ("transactions.\($0.key)", $0.value) })
        let allCells = Set(rows.flatMap { row in Self.columns.map { "transactions.\(row).\($0)" } })
        var problems: [String] = []
        func requireOnce(_ cells: Set<String>, in writes: [Write], _ name: String) {
            let counts = Dictionary(grouping: writes, by: \.cell).mapValues(\.count)
            for cell in cells.union(counts.keys).sorted() where counts[cell] ?? 0 != (cells.contains(cell) ? 1 : 0) {
                problems.append("\(name) sends \(cell) \(counts[cell] ?? 0) times")
            }
        }
        requireOnce(allCells, in: actual, "Actual")
        requireOnce(changedCells, in: ours, "Actualist")
        for write in actual {
            guard let value = stored[write.cell] else {
                problems.append("\(write.cell) has no stored value")
                continue
            }
            let isExpected = if let coercedValue = coercedCells[write.cell] {
                write.value == coercedValue && write.value != value
            } else {
                (write.value != value) == changedCells.contains(write.cell)
            }
            if !isExpected { problems.append("Actual writes \(write) over \(value.canonical)") }
        }
        for write in ours where !actual.contains(write) {
            problems.append("Actualist writes \(write), which Actual does not")
        }
        return problems
    }
}
