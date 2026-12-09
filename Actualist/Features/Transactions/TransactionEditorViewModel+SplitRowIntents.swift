import Foundation

/// Row-level split edits. The split view calls these instead of mutating
/// `splitState` itself.
extension TransactionEditorViewModel {
    var canRemoveSplitRow: Bool { splitState.canRemoveSplitRow }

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

    func formattedSplitAmount(rowID: String) -> String {
        splitState.formattedAmount(rowID: rowID, currency: currency)
    }

    func selectSplitPayee(rowID: String, payeeID: String) {
        guard let payee = payees.first(where: { $0.id == payeeID }) else { return }
        splitState.setPayee(id: rowID, payeeID: payee.id,
                            name: payeeOptions.displayName(for: payee), isTransfer: payee.transferAccount != nil,
                            clearsCategory: isTransferWithinBudget(payee.id))
    }

    func setSplitCustomPayee(rowID: String, name: String) {
        splitState.setPayee(id: rowID, payeeID: nil, name: name, isTransfer: false)
    }

    /// A line's account and own payee decide this, whatever the transaction's payee is.
    func splitCategoryLabel(for row: TransactionSplitEditorRow) -> BuiltInCategoryLabel? {
        payeeOptions.splitLineCategoryLabel(payeeID: row.payeeID, accountID: selectedAccountID)
    }

    func setSplitCategory(rowID: String, categoryID: String?, name: String?) {
        guard let row = splitState.row(id: rowID), splitCategoryLabel(for: row) == nil else { return }
        splitState.setCategory(id: rowID, categoryID: categoryID, name: name)
    }
}
