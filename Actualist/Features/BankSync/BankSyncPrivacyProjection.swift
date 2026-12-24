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

    func summary(_ run: BankSyncLastRun) -> BankSyncRunSummary? {
        if let tally = run.tally {
            return tally.presentation(accountName: tally.account.map { accountName($0.name, id: $0.id) })
        }
        // A legacy account name cannot be safely separated from its free-text result.
        guard !isEnabled || run.trigger != .account else { return nil }
        return run.failure == nil ? BankSyncRunSummary(detail: run.summary) : BankSyncRunSummary(attention: run.summary)
    }

    func institution(_ remote: SimpleFINRemoteAccount) -> String? {
        guard let name = (remote.institution ?? remote.orgName)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else { return nil }
        return PrivacyDisplay.name(name, enabled: isEnabled, kind: .payee, id: name)
    }
}
