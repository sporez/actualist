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
    let unchangedCount: Int
    let problemCount: Int
    let problemSummary: String?
    let statusText: String?
    let statusHintText: String?
    let openingBalanceMinorUnits: Int?

    func line(_ privacy: BankSyncPrivacyProjection) -> BankSyncViewModel.ResultLine {
        BankSyncViewModel.ResultLine(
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
            unchangedCount: unchangedCount,
            problemCount: problemCount,
            problemSummary: problemSummary,
            statusText: statusText,
            statusHintText: statusHintText,
            openingBalanceText: openingBalanceMinorUnits.map { privacy.openingBalance($0, accountID: accountID) }
        )
    }
}

extension WalletBankSyncRun.Outcome {
    func resultSource(accountNames: [String: String]) -> BankSyncResultSource {
        let added, matched, unchanged: Int
        let status, hint: String?
        switch result {
        case .success(let applied):
            added = applied.insertedCount + (applied.openingBalanceInserted ? 1 : 0)
            matched = applied.updatedCount
            unchanged = applied.unchangedCount
            status = nil
            hint = nil
        case .failure(let error):
            added = 0
            matched = 0
            unchanged = 0
            status = "Skipped · Needs attention"
            hint = error.userFacingMessage
        }
        return BankSyncResultSource(
            id: BankSyncAccountLine.walletID(linkID), accountID: accountID,
            accountName: accountNames[accountID] ?? "Account",
            addedCount: added, updatedCount: matched, matches: [], unchangedCount: unchanged,
            problemCount: 0, problemSummary: nil, statusText: status, statusHintText: hint,
            openingBalanceMinorUnits: nil
        )
    }
}

extension BankSyncReview.AccountPlan {
    func resultSource(accountNames: [String: String], applied: Bool) -> BankSyncResultSource {
        let provider = BankSyncProviderKind(syncSource: link.syncSource)
        return BankSyncResultSource(
            id: link.accountID,
            accountID: link.accountID,
            accountName: accountNames[link.accountID] ?? "Account",
            addedCount: applied ? inserts.count + (openingBalance != nil ? 1 : 0) : 0,
            updatedCount: applied ? updates.count : 0,
            matches: (applied ? matchDetails : []).map {
                BankSyncResultSource.Match(
                    transactionID: $0.transactionID, payeeName: $0.currentPayeeName, dayID: $0.dayID,
                    amountMinorUnits: $0.amountMinorUnits, changes: $0.changes
                )
            },
            unchangedCount: applied ? unchangedCount : 0,
            problemCount: problems.count,
            problemSummary: BankSyncCopy.problemSummary(problems),
            statusText: durableStatus == .ok
                ? (applied ? nil : "Not saved")
                : "Skipped · \(BankSyncCopy.statusText(durableStatus: durableStatus.rawValue, provider: provider) ?? "Failed")",
            statusHintText: BankSyncCopy.failedHint(durableStatus: durableStatus.rawValue, provider: provider),
            openingBalanceMinorUnits: (applied ? openingBalance : nil)?.amountMinorUnits
        )
    }
}
