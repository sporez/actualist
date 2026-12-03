import Foundation

/// The provider-side mapping of one account's download into reconcile
/// candidates: the import-pending filter, the ID, currency, amount, date and
/// payee checks, custom field mappings and note escaping (loot-core
/// `normalizeBankSyncTransactions`). Pure; the planner runs it for every
/// account and the Enable Banking oracle replay runs it on Actual's own
/// server output.
enum BankSyncDownloadPreparation {
    struct Prepared {
        let download: BankSyncAccountDownload
        var candidates: [BankSyncReconciliation.Candidate] = []
        var ruleDrafts: [TransactionDraft] = []
        var projectedCandidates: [BankSyncReconciliation.Candidate] = []
        var problems: [BankSyncReview.Problem] = []

        init(download: BankSyncAccountDownload) {
            self.download = download
        }
    }

    /// Non-transfer payees by lowercased name, the first in `payees` order
    /// winning: the payee a downloaded name resolves to before rules run.
    static func payeeIDsByName(_ payees: [ActualPayee]) -> [String: String] {
        payees.reduce(into: [String: String]()) { result, payee in
            guard payee.transferAccount == nil, let id = payee.id else { return }
            let key = payee.name.lowercased()
            if result[key] == nil {
                result[key] = id
            }
        }
    }

    static func prepare(
        _ download: BankSyncAccountDownload,
        provider: BankSyncProviderKind,
        accountID: String,
        currency: BudgetCurrency,
        payeeIDsByName: [String: String],
        preferences: BankSyncLinkSQL.BankSyncImportPreferences
    ) throws -> Prepared {
        var prepared = Prepared(download: download)
        let mappings: BankSyncFieldMapping.Mappings
        if let json = preferences.customMappingsJSON {
            do {
                mappings = try BankSyncFieldMapping.parse(json)
            } catch {
                prepared.problems.append(.invalidCustomMapping)
                return prepared
            }
        } else {
            mappings = .defaults
        }
        // Actual's sync server labels every SimpleFIN row USD whatever the account's currency, and
        // loot-core never reads a row's currency. A SimpleFIN row therefore imports when the budget
        // accepts either the row's label or the account's own currency, which rides with its balance.
        // Enable Banking rows carry their real currency and are checked on it alone.
        let accountCurrency = provider == .simpleFIN
            ? BankSyncAmounts.normalizedCurrencyCode(download.currentBalance?.currency)
            : nil
        let accountCurrencyIsAccepted = accountCurrency.map(currency.accepts) ?? false
        for transaction in download.transactions {
            try Task.checkCancellation()
            // Actual skips uncleared downloads when import-pending is false,
            // before rules, matching, payee creation, or opening-balance math.
            if !preferences.importPending && transaction.booked != true {
                continue
            }
            let financialID = transaction.id.flatMap { id in
                id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : id
            }
            // Enable Banking sends an empty `transactionId` when the bank gives
            // neither an entry reference nor a transaction ID. Actual imports
            // the row without an imported ID and relies on fuzzy matching.
            // A SimpleFIN row always has an ID, so a missing one is unreadable.
            if financialID == nil, provider == .simpleFIN {
                prepared.problems.append(.init(
                    remoteTransactionID: nil,
                    message: "Missing transaction ID"
                ))
                continue
            }
            let problemID = financialID
            guard let transactionCurrency = BankSyncAmounts.normalizedCurrencyCode(
                transaction.currency
            ) else {
                prepared.problems.append(.init(
                    remoteTransactionID: problemID,
                    message: "Missing transaction currency"
                ))
                continue
            }
            guard currency.accepts(transactionCurrency) || accountCurrencyIsAccepted else {
                let budgetLabel = currency.code.isEmpty ? "none" : currency.code.uppercased()
                prepared.problems.append(.init(
                    remoteTransactionID: problemID,
                    message: "Currency mismatch (\(accountCurrency ?? transactionCurrency) bank transaction, \(budgetLabel) budget)"
                ))
                continue
            }
            guard let amount = BankSyncAmounts.minorUnits(
                fromDecimal: transaction.amount,
                currency: currency
            ) else {
                prepared.problems.append(.init(
                    remoteTransactionID: problemID,
                    message: "Unreadable amount"
                ))
                continue
            }
            guard let mapped = BankSyncFieldMapping.resolve(
                transaction: transaction,
                amountMinorUnits: amount,
                mappings: mappings,
                importNotes: preferences.importNotes
            ) else {
                prepared.problems.append(.missingMappingSide(
                    remoteTransactionID: problemID,
                    isPayment: amount <= 0
                ))
                continue
            }
            guard let dayID = mapped.dateUnixSeconds.map(BankSyncAmounts.dayID(fromUnixSeconds:)) else {
                prepared.problems.append(.init(
                    remoteTransactionID: problemID,
                    message: "Unreadable date"
                ))
                continue
            }
            let payeeName = mapped.payeeName?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // Enable Banking sends `payeeName: ''` when the bank names no
            // counterparty and no remittance line; Actual imports that row
            // without a payee and with an empty imported payee. A SimpleFIN
            // row always names one, so a missing name is unreadable there.
            let importsWithoutPayee = provider == .enableBanking && payeeName?.isEmpty == true
            guard payeeName?.isEmpty == false || importsWithoutPayee else {
                prepared.problems.append(.init(
                    remoteTransactionID: problemID,
                    message: "Missing payee"
                ))
                continue
            }
            let candidate = BankSyncReconciliation.Candidate(
                financialID: financialID,
                dayID: dayID,
                amountMinorUnits: amount,
                payeeID: importsWithoutPayee ? nil : payeeName.flatMap { payeeIDsByName[$0.lowercased()] },
                payeeName: importsWithoutPayee ? nil : payeeName,
                notes: mapped.notes,
                categoryID: nil,
                // Actual core uses `Boolean(trans.booked)`: an absent or
                // unreadable posted state must remain pending, not be asserted
                // as cleared.
                cleared: transaction.booked == true,
                importedPayee: payeeName
            )
            prepared.candidates.append(candidate)
            prepared.ruleDrafts.append(ImportReconcileProjection.previewDraft(
                for: candidate,
                accountID: accountID
            ))
        }
        return prepared
    }
}
