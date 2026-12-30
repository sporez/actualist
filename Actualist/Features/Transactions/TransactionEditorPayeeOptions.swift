import Foundation

struct TransactionEditorPayeeOptions {
    let accounts: [ActualAccount]
    let payees: [ActualPayee]

    var pickerItems: [PayeePickerItem] {
        payees.compactMap { payee in
            guard let title = resolvedName(for: payee),
                  !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            let transferAccountName = payee.transferAccount == nil ? nil : title
            return PayeePickerItem(
                id: payee.id ?? payee.name,
                title: transferAccountName ?? payee.name,
                isTransfer: payee.transferAccount != nil,
                searchAliases: [payee.name, transferAccountName].compactMap { $0 }
            )
        }
    }

    /// Empty for a transfer whose account is not among `accounts`.
    func displayName(for payee: ActualPayee) -> String {
        resolvedName(for: payee) ?? ""
    }

    func isOffBudget(accountID: String?) -> Bool {
        accounts.first { $0.id == accountID }?.offbudget ?? false
    }

    /// Whether a transfer payee moves money into or out of the budget from `accountID`; nil for any
    /// other payee or when the transfer's destination is no longer live.
    func transferCrossesBudget(payeeID: String?, from accountID: String?) -> Bool? {
        guard let payeeID, let destination = payees.first(where: { $0.id == payeeID })?.transferAccount,
              let destinationAccount = accounts.first(where: { $0.id == destination }) else {
            return nil
        }
        return isOffBudget(accountID: accountID) != destinationAccount.offbudget
    }

    /// The label that takes a split line's category, which is then read-only, as on Actual's mobile page.
    func splitLineCategoryLabel(payeeID: String?, accountID: String?) -> BuiltInCategoryLabel? {
        if isOffBudget(accountID: accountID) { return .offBudget }
        return transferCrossesBudget(payeeID: payeeID, from: accountID) == false ? .accountTransfer : nil
    }

    private func resolvedName(for payee: ActualPayee) -> String? {
        PayeeDisplayName.resolve(
            storedName: payee.name,
            isTransfer: payee.transferAccount != nil,
            liveAccountName: payee.transferAccount.flatMap { id in accounts.first { $0.id == id }?.name }
        )
    }
}
