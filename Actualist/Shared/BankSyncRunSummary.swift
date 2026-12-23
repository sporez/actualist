import Foundation

/// The most recent finished Bank Sync run on this device. Stored in the open
/// budget's local database so the Bank Sync screen can show it again later.
struct BankSyncLastRun: Equatable, Sendable {
    enum Trigger: String, Sendable {
        case manual
        case account
        case background
    }

    let finishedAt: Date
    let trigger: Trigger
    let summary: String
    /// Set when the whole request failed, so the screen and the diagnostic
    /// report name one cause for the run instead of one per account.
    var failure: BankSyncWholeRequestFailure?
}

/// Running totals for one Bank Sync run. Sync All and background bank sync
/// share it so both record the same summary wording.
struct BankSyncRunTally: Equatable, Sendable {
    static let unfinishedSummary = "Sync did not finish."
    static let nothingSavedSummary = unfinishedSummary + " Nothing was saved."
    static let noChangesSummary = "Everything already matches."

    private(set) var completedCount = 0
    private(set) var skippedCount = 0
    private(set) var insertedCount = 0
    private(set) var updatedCount = 0
    private(set) var openingBalanceCount = 0
    private var skippedUnsupportedRule = false

    /// A provider error or an unreadable plan contributes no transactions.
    mutating func recordSkipped() {
        completedCount += 1
        skippedCount += 1
    }

    mutating func record(_ result: BankSyncReview.ApplyResult, skipped: Bool) {
        if skipped { return recordSkipped() }
        insertedCount += result.insertedCount
        updatedCount += result.updatedCount
        openingBalanceCount += result.openingBalanceInserted ? 1 : 0
        completedCount += 1
        skippedUnsupportedRule = skippedUnsupportedRule || result.skippedUnsupportedRule
    }

    /// Summary after every planned account was processed.
    func completedSummary(plannedCount: Int) -> String {
        if skippedCount == plannedCount {
            return "No accounts synced. \(skippedCount) skipped."
        }
        return (skippedCount > 0 ? "Synced \(completedCount - skippedCount) of \(plannedCount) accounts. " : "")
            + changesText
            + skippedSuffix
    }

    /// Summary and stored cause once every plan of a run is processed. A
    /// SimpleFIN whole-request failure names its cause; beside other accounts
    /// that synced, it follows their result instead of replacing it. A
    /// thrown SimpleFIN failure left its accounts without plans.
    func completedOutcome(
        plans: [BankSyncReview.AccountPlan],
        simpleFINFailed: Bool
    ) -> (summary: String, failure: BankSyncWholeRequestFailure?) {
        let failedPlan = plans.first { $0.wholeRequestFailure != nil }
        let failure = failedPlan?.wholeRequestFailure
        let route = failedPlan?.wholeRequestRoute ?? .server
        if let failure, plans.allSatisfy({ $0.wholeRequestFailure != nil }) {
            return (failure.summary(on: route), failure)
        }
        var summary = completedSummary(plannedCount: plans.count)
        if let failure {
            summary += " \(failure.otherAccountsNote(on: route))"
        }
        if simpleFINFailed {
            summary += " \(Self.simpleFINNotSyncedNote)"
        }
        return (withSkippedRuleNotice(summary), failure)
    }

    /// Follows the summary when the SimpleFIN part of a mixed run failed.
    static let simpleFINNotSyncedNote = "SimpleFIN accounts were not synced."

    /// The record of a run that left SimpleFIN out to pace it. Such a run
    /// learns nothing new about SimpleFIN, so a failure the `previous` record
    /// reported for it stays, with its cause.
    static func keepingSimpleFINFailure(
        of previous: BankSyncLastRun?,
        in summary: String
    ) -> (summary: String, failure: BankSyncWholeRequestFailure?) {
        // A whole-request failure stores its cause; a thrown one beside other
        // accounts left only the note in the summary.
        let noteStem = String(simpleFINNotSyncedNote.dropLast())
        guard let previous, previous.failure != nil || previous.summary.contains(noteStem) else {
            return (summary, nil)
        }
        return ("\(summary) \(simpleFINNotSyncedNote)", previous.failure)
    }

    /// Summary for a run that stopped early; nil when no account committed.
    func stoppedSummary(totalCount: Int) -> String? {
        guard completedCount > 0 else {
            return nil
        }
        let summary = "Sync stopped after \(completedCount) of \(totalCount) accounts. "
            + (completedCount == skippedCount ? "No transactions imported." : changesText)
            + skippedSuffix
        return withSkippedRuleNotice(summary)
    }

    var walletSummary: String {
        withSkippedRuleNotice(completedSummary(plannedCount: completedCount))
    }

    private func withSkippedRuleNotice(_ summary: String) -> String {
        skippedUnsupportedRule ? SkippedRuleNotice.appending(to: summary) : summary
    }

    private var changesText: String {
        var parts: [String] = []
        if insertedCount > 0 {
            parts.append("Added \(CountedNoun.text(insertedCount, "transaction"))")
        }
        if updatedCount > 0 {
            parts.append("Updated \(CountedNoun.text(updatedCount, "match", plural: "matches"))")
        }
        if openingBalanceCount > 0 {
            parts.append("Added \(CountedNoun.text(openingBalanceCount, "opening balance"))")
        }
        return parts.isEmpty ? Self.noChangesSummary : parts.joined(separator: " · ")
    }

    private var skippedSuffix: String {
        switch skippedCount {
        case 0: ""
        case 1: " · 1 account skipped"
        default: " · \(skippedCount) accounts skipped"
        }
    }
}
