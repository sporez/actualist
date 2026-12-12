import Foundation
import GRDB

/// The History facts of a Payees screen gesture and the cells its undo reads
/// and writes. The pure conflict rule is `BudgetActionUndo`.
enum PayeeActionLogSQL {
    /// Pairs the cells the action is about to write with their live values,
    /// inside the write transaction.
    static func captureFacts(
        _ payee: PayeeActionDescriptor,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> ActionLogSQL.ActionLogFacts {
        let summary = PayeeBudgetAction(operation: payee.operation, names: payee.names)
        var inverse = summary
        inverse.changes = try changes(for: payee.writes, in: database, db: db)
        return ActionLogSQL.ActionLogFacts(
            kind: .payee,
            month: "",
            summary: .payee(summary),
            inverse: .payee(inverse),
            affectedCategoryIDs: []
        )
    }

    static func captureFacts(
        _ learning: LearningPrefActionDescriptor,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> ActionLogSQL.ActionLogFacts {
        let summary = LearningPrefBudgetAction(after: learning.after)
        let change = BudgetCellChange<String?>(
            before: try SyncedPreferences.value(.learnCategories, in: database, db: db),
            after: learning.after ? "true" : "false"
        )
        var inverse = summary
        inverse.changes = change.before == change.after ? nil : change
        return ActionLogSQL.ActionLogFacts(
            kind: .learningPref,
            month: "",
            summary: .learningPref(summary),
            inverse: .learningPref(inverse),
            affectedCategoryIDs: []
        )
    }

    static func liveCellsForUndo(
        record: BudgetActionRecord,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> PayeeActionLiveCells {
        switch record.inverse {
        case .payee(let payee):
            PayeeActionLiveCells(cells: try storedCells((payee.changes ?? []).map(\.cell), in: database, db: db))
        case .learningPref:
            PayeeActionLiveCells(
                learningPreference: try SyncedPreferences.value(.learnCategories, in: database, db: db)
            )
        default:
            PayeeActionLiveCells()
        }
    }

    /// What the undo review lists. Names are the live ones; a deleted payee keeps its name.
    static func undoPreviewLines(
        record: BudgetActionRecord,
        plan: BudgetActionUndoPlan,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> [BudgetActionUndoPreview.PayeeLine] {
        switch (record.inverse, plan) {
        case (.payee(let payee), .restorePayeeCells(let changes)):
            let names = try EntityNameMapSQL.names(table: "payees", liveOnly: false, in: database, db: db)
            return changes.compactMap { change in
                undoEffect(change, operation: payee.operation).map {
                    BudgetActionUndoPreview.PayeeLine(
                        payeeID: change.cell.payeeID, payeeName: names[change.cell.payeeID], effect: $0
                    )
                }
            }
        case (_, .restoreLearningPreference(let value)):
            return [BudgetActionUndoPreview.PayeeLine(
                payeeID: "", payeeName: nil, effect: .globalLearning(proposed: value != "false")
            )]
        default:
            return []
        }
    }

    /// Nil for a cell the review does not list: a merge's mapping targets, and the
    /// name of a payee the undo removes.
    private static func undoEffect(
        _ change: PayeeCellChange,
        operation: PayeeBudgetOperation
    ) -> BudgetActionUndoPreview.PayeeLine.Effect? {
        let before = change.change.before
        switch change.cell.column {
        case .mappingTarget:
            return nil
        case .name:
            return before == .absent ? nil : .rename(current: change.change.after.text, proposed: before.text)
        case .tombstone:
            if before == .flag(true) { return .remove }
            return operation == .merge ? .unmerge : .restore
        case .favorite:
            return .favorite(proposed: before == .flag(true))
        case .learnCategories:
            // A payee with no stored value learns.
            return .learnCategories(proposed: before != .flag(false))
        }
    }

    /// Each cell back to its value before, as Actual's undo writes it.
    static func undoMessages(
        _ changes: [PayeeCellChange],
        builder: inout LocalFirstSyncMessageBuilder,
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> [ActualSyncDecodedMessage] {
        var messages: [ActualSyncDecodedMessage] = []
        for change in changes {
            let payeeID = change.cell.payeeID
            let before = change.change.before
            switch change.cell.column {
            case .tombstone:
                messages.append(before == .flag(true)
                    ? try builder.tombstone(dataset: "payees", row: payeeID)
                    : try builder.revive(dataset: "payees", row: payeeID))
            case .mappingTarget:
                guard let mapping = try PayeeSQL.usablePayeeMappingColumns(in: database, db: db) else {
                    throw LocalFirstError.refusedChange("This budget does not support merging payees.")
                }
                // A payee without a mapping row resolves to itself.
                messages.append(try builder.makeMessage(
                    dataset: "payee_mapping", row: payeeID, column: mapping.target,
                    value: before == .absent ? .string(payeeID) : syncValue(before)
                ))
            case .name, .favorite, .learnCategories:
                guard before != .absent, let column = payeesColumn(change.cell.column) else { continue }
                messages.append(try builder.makeMessage(
                    dataset: "payees", row: payeeID, column: column, value: syncValue(before)
                ))
            }
        }
        return messages
    }

    /// The preference back to its stored value before, or to Actual's default
    /// (on) when nothing was stored.
    static func undoMessages(
        learningPreference: String?,
        builder: inout LocalFirstSyncMessageBuilder
    ) throws -> [ActualSyncDecodedMessage] {
        [try SyncedPreferences.valueMessage(.learnCategories, learningPreference ?? "true", builder: &builder)]
    }

    /// Nil when nothing changes, or when a created payee could not be
    /// tombstoned again; the row is then display-only.
    private static func changes(
        for writes: [PayeeCellWrite],
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> [PayeeCellChange]? {
        let stored = try storedCells(writes.map(\.cell), in: database, db: db)
        var changes: [PayeeCellChange] = []
        for write in writes {
            var before = stored[write.cell] ?? .absent
            if write.cell.column == .tombstone, before == .absent {
                guard try database.columnSet(for: "payees", db: db).contains("tombstone") else { return nil }
                before = .flag(true)
            }
            if before != write.value {
                changes.append(PayeeCellChange(cell: write.cell, change: BudgetCellChange(before: before, after: write.value)))
            }
        }
        return changes.isEmpty ? nil : changes
    }

    private static func storedCells(
        _ cells: [PayeeActionCell],
        in database: isolated BudgetDatabase,
        db: Database
    ) throws -> [PayeeActionCell: PayeeCellValue] {
        var stored: [PayeeActionCell: PayeeCellValue] = [:]
        if cells.contains(where: { $0.column == .mappingTarget }) {
            let targets = try PayeeSQL.payeeMappingTargets(in: database, db: db)
            for cell in cells where cell.column == .mappingTarget {
                stored[cell] = targets[cell.payeeID].map(PayeeCellValue.text)
            }
        }
        let payeeCells = Dictionary(grouping: cells.filter { $0.column != .mappingTarget }, by: \.payeeID)
        guard !payeeCells.isEmpty else { return stored }
        let columns = try database.columnSet(for: "payees", db: db)
        for (payeeID, cells) in payeeCells {
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM payees WHERE id = ?", arguments: [payeeID]) else {
                continue
            }
            for cell in cells {
                guard let column = payeesColumn(cell.column), columns.contains(column) else { continue }
                stored[cell] = cellValue(row[column], column: cell.column)
            }
        }
        return stored
    }

    private static func cellValue(_ value: DatabaseValueConvertible?, column: PayeeActionCell.Column) -> PayeeCellValue {
        switch column {
        case .name, .mappingTarget:
            SQLiteValueCoercion.lenientString(value).map(PayeeCellValue.text) ?? .null
        case .tombstone:
            .flag(SQLiteValueCoercion.lenientBool(value))
        case .favorite, .learnCategories:
            value == nil ? .null : .flag(SQLiteValueCoercion.lenientBool(value))
        }
    }

    /// Nil for a mapping target, which `payee_mapping` stores.
    private static func payeesColumn(_ column: PayeeActionCell.Column) -> String? {
        switch column {
        case .name: "name"
        case .favorite: "favorite"
        case .learnCategories: "learn_categories"
        case .tombstone: "tombstone"
        case .mappingTarget: nil
        }
    }

    private static func syncValue(_ value: PayeeCellValue) -> LocalFirstSyncValue {
        switch value {
        case .absent, .null: .null
        case .flag(let flag): .bool(flag)
        case .text(let text): .string(text)
        }
    }
}
