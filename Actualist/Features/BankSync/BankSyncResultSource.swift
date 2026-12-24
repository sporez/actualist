import Foundation

/// What a run reported for one account, kept as the real names and amounts so
/// the result rows follow Sample Values being switched on or off afterwards.
struct BankSyncResultSource: Equatable {
    struct Match: Equatable {
        let transactionID: String
        let payeeName: String?
        let dayID: String
        let amountMinorUnits: Int
        let changes: [BankSyncReview.MatchChange]
    }

    let id: String
    let accountID: String
    let accountName: String
    let addedCount: Int
    let updatedCount: Int
    let matches: [Match]
    let problemCount: Int
    let problemSummary: String?
    enum Status: Equatable {
        case notSaved
        case skipped(String)

        var text: String {
            switch self {
            case .notSaved: "Not saved"
            case .skipped(let reason): reason
            }
        }
    }

    let status: Status?
    let statusHintText: String?
    let openingBalanceMinorUnits: Int?

    var cause: String? { problemSummary ?? statusHintText ?? status?.text }

    /// A skipped account needs a second row only if Accounts cannot explain the same failure.
    func line(_ privacy: BankSyncPrivacyProjection, accounts: [BankSyncAccountLine]) -> BankSyncViewModel.ResultLine? {
        if addedCount == 0, updatedCount == 0, openingBalanceMinorUnits == nil, problemCount == 0 {
            guard let status else { return nil }
            if case .skipped(let statusText) = status, accounts.contains(where: {
                $0.id == id && $0.statusText == statusText && $0.statusHintText == statusHintText
            }) { return nil }
        }
        return BankSyncViewModel.ResultLine(
            id: id,
            accountName: privacy.accountName(accountName, id: accountID),
            addedCount: addedCount,
            updatedCount: updatedCount,
            matchLines: matches.map { match in
                BankSyncViewModel.ReviewMatchLine(
                    id: match.transactionID,
                    title: match.payeeName.map(privacy.payeeName) ?? "Transaction",
                    dateText: BankSyncCopy.dayText(match.dayID),
                    amountText: privacy.transactionAmount(match.amountMinorUnits, transactionID: match.transactionID),
                    changes: match.changes.map {
                        BankSyncCopy.matchChangeText(privacy.change($0, transactionID: match.transactionID))
                    }
                )
            },
            problemCount: problemCount,
            problemSummary: problemSummary,
            statusText: status.map {
                if case .skipped(let reason) = $0 { return "Skipped · \(reason)" }
                return $0.text
            },
            statusHintText: statusHintText,
            openingBalanceText: openingBalanceMinorUnits.map { privacy.openingBalance($0, accountID: accountID) }
        )
    }
}

extension WalletBankSyncRun.Outcome {
    func resultSource(accountNames: [String: String]) -> BankSyncResultSource {
        let saved = try? result.get()
        let failure: WalletAccessError?
        if case .failure(let error) = result { failure = error } else { failure = nil }
        return BankSyncResultSource(
            id: BankSyncAccountLine.walletID(linkID), accountID: accountID,
            accountName: accountNames[accountID] ?? "Account",
            addedCount: saved?.insertedCount ?? 0, updatedCount: saved?.updatedCount ?? 0, matches: [],
            problemCount: 0, problemSummary: nil, status: failure == nil ? nil : .skipped("Needs attention"),
            statusHintText: failure?.userFacingMessage, openingBalanceMinorUnits: saved?.openingBalanceMinorUnits
        )
    }
}

extension BankSyncReview.AccountPlan {
    func resultSource(accountNames: [String: String], applied: BankSyncReview.ApplyResult?) -> BankSyncResultSource {
        let provider = BankSyncProviderKind(syncSource: link.syncSource)
        let saved = durableStatus == .ok ? applied : nil
        return BankSyncResultSource(
            id: link.accountID,
            accountID: link.accountID,
            accountName: accountNames[link.accountID] ?? "Account",
            addedCount: saved?.insertedCount ?? 0,
            updatedCount: saved?.updatedCount ?? 0,
            matches: (saved != nil ? matchDetails : []).map {
                BankSyncResultSource.Match(
                    transactionID: $0.transactionID, payeeName: $0.currentPayeeName, dayID: $0.dayID,
                    amountMinorUnits: $0.amountMinorUnits, changes: $0.changes
                )
            },
            problemCount: problems.count,
            problemSummary: BankSyncCopy.problemSummary(problems),
            status: durableStatus == .ok
                ? (applied == nil ? .notSaved : nil)
                : .skipped(BankSyncCopy.statusText(durableStatus: durableStatus.rawValue, provider: provider) ?? "Failed"),
            statusHintText: BankSyncCopy.failedHint(durableStatus: durableStatus.rawValue, provider: provider),
            openingBalanceMinorUnits: saved?.openingBalanceMinorUnits
        )
    }
}
