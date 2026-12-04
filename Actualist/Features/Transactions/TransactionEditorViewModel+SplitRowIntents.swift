import Foundation

/// Row-level split edits. The split view calls these instead of mutating
/// `splitState` itself.
extension TransactionEditorViewModel {
    var canRemoveSplitRow: Bool { splitState.canRemoveSplitRow }

    func addSplit() {
        splitState.addChild()
    }

    func toggleSplitSign(rowID: String) {
        splitState.toggleAmountSign(id: rowID)
    }

    func splitAmountDigits(rowID: String) -> String {
        splitState.row(id: rowID)?.amountFieldDigits(currency: currency) ?? ""
    }

    func splitNotes(rowID: String) -> String {
        splitState.row(id: rowID)?.displayNotes ?? ""
    }

    func setSplitNotes(rowID: String, notes: String) {
        splitState.setNotes(id: rowID, notes: notes)
    }

    func setSplitCustomPayee(rowID: String, name: String) {
        splitState.setPayee(id: rowID, payeeID: nil, name: name, isTransfer: false)
    }

    func setSplitCategory(rowID: String, categoryID: String?, name: String?) {
        // An off-budget split's lines carry no category.
        guard !isCategoryReadOnly else { return }
        splitState.setCategory(id: rowID, categoryID: categoryID, name: name)
    }
}
