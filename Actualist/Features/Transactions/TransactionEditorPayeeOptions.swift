import Foundation

struct TransactionEditorPayeeOption: Identifiable, Hashable {
    let payee: ActualPayee
    let transferAccountName: String?

    var id: String {
        payee.id ?? payee.name
    }

    var title: String {
        transferAccountName ?? payee.name
    }

    var isTransfer: Bool {
        payee.transferAccount != nil
    }
}

struct TransactionEditorPayeeSection: Identifiable, Hashable {
    enum Kind: String {
        case payees
        case transfers
    }

    let kind: Kind
    let options: [TransactionEditorPayeeOption]

    var id: Kind {
        kind
    }
}

struct TransactionEditorPayeeOptions {
    let accounts: [ActualAccount]
    let payees: [ActualPayee]

    var sections: [TransactionEditorPayeeSection] {
        let options = payees.compactMap(option(for:))
        return [
            TransactionEditorPayeeSection(
                kind: .payees,
                options: options.filter { !$0.isTransfer }
            ),
            TransactionEditorPayeeSection(
                kind: .transfers,
                options: options.filter(\.isTransfer)
            )
        ]
        .filter { !$0.options.isEmpty }
    }

    var pickerItems: [PayeePickerItem] {
        sections.flatMap { section in
            section.options.map { option in
                PayeePickerItem(
                    id: option.id, title: option.title, isTransfer: option.isTransfer,
                    searchAliases: [option.payee.name, option.transferAccountName].compactMap { $0 }
                )
            }
        }
    }

    /// Empty for a transfer whose account is not among `accounts`.
    func displayName(for payee: ActualPayee) -> String {
        resolvedName(for: payee) ?? ""
    }

    private func option(for payee: ActualPayee) -> TransactionEditorPayeeOption? {
        guard let title = resolvedName(for: payee),
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }

        return TransactionEditorPayeeOption(
            payee: payee,
            transferAccountName: payee.transferAccount == nil ? nil : title
        )
    }

    private func resolvedName(for payee: ActualPayee) -> String? {
        PayeeDisplayName.resolve(
            storedName: payee.name,
            isTransfer: payee.transferAccount != nil,
            liveAccountName: payee.transferAccount.flatMap { id in accounts.first { $0.id == id }?.name }
        )
    }
}
