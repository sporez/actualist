import Foundation

/// What the Bank Sync screen shows while Sample Values is on. Every name and
/// amount goes through `PrivacyDisplay`, keyed so an account, payee or
/// transaction reads the same here as on the screens that list it.
struct BankSyncPrivacyProjection {
    let isEnabled: Bool
    let currency: BudgetCurrency

    func accountName(_ name: String, id: String) -> String {
        PrivacyDisplay.name(name, enabled: isEnabled, kind: .account, id: id)
    }

    func payeeName(_ name: String) -> String {
        PrivacyDisplay.name(name, enabled: isEnabled, kind: .payee, id: name)
    }

    func transactionAmount(_ minorUnits: Int, transactionID: String) -> String {
        PrivacyDisplay.text(
            minorUnits, enabled: isEnabled, seed: "transaction-amount-\(transactionID)",
            currency: currency, maximumDollars: 275
        )
    }

    func openingBalance(_ minorUnits: Int, accountID: String) -> String {
        PrivacyDisplay.text(
            minorUnits, enabled: isEnabled, seed: "opening-balance-\(accountID)",
            currency: currency, maximumDollars: 15_000
        )
    }

    /// A matched row's change with the payee, category and notes it names
    /// replaced. Dates, cleared state and counts carry no name.
    func change(_ change: BankSyncReview.MatchChange, transactionID: String) -> BankSyncReview.MatchChange {
        guard isEnabled else { return change }
        func named(_ value: String?, kind: PrivacyDisplayKind) -> String? {
            guard let value, !value.isEmpty else { return value }
            return PrivacyDisplay.sampleName(for: kind, id: value)
        }
        switch change.field {
        case .payee, .newPayee, .bankPayee:
            return .init(field: change.field, oldValue: named(change.oldValue, kind: .payee),
                         newValue: named(change.newValue, kind: .payee))
        case .category:
            return .init(field: change.field, oldValue: named(change.oldValue, kind: .category),
                         newValue: named(change.newValue, kind: .category))
        case .notes:
            return .init(
                field: change.field,
                oldValue: change.oldValue.flatMap { $0.isEmpty ? $0 : PrivacyDisplay.sampleNote(transactionID: "\(transactionID)-before") },
                newValue: change.newValue.flatMap { $0.isEmpty ? $0 : PrivacyDisplay.sampleNote(transactionID: transactionID) }
            )
        case .bankIDAttached, .bankIDReplaced, .bankIDRemoved, .date, .cleared, .splitChildrenCleared:
            return change
        }
    }

    /// A saved account result predates any rename or deletion. Parse from the
    /// provider end because account names can contain the separator too.
    func accountSummary(_ text: String, names: [String: String]) -> String {
        guard isEnabled else { return text }
        let separator = " · "
        let providers = ["SimpleFIN", "Enable Banking", "Apple Wallet"]
        let parts = text.components(separatedBy: separator)
        guard let index = parts.indices.last(where: { $0 > 0 && providers.contains(parts[$0]) }) else {
            // A failed Wallet-only run can lack its provider prefix.
            return parts.count > 1 ? parts.last ?? "" : UserFacingErrorText.genericFailure
        }
        let result = parts[index...].joined(separator: separator)
        let name = parts[..<index].joined(separator: separator)
        guard let id = names.first(where: { $0.value == name })?.key else { return result }
        return accountName(name, id: id) + separator + result
    }

    func institution(_ remote: SimpleFINRemoteAccount) -> String? {
        guard let name = (remote.institution ?? remote.orgName)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else { return nil }
        return PrivacyDisplay.name(name, enabled: isEnabled, kind: .payee, id: name)
    }
}
