import Foundation

/// Kept on this device, per budget. Older builds read and write only the plain summary and failure.
struct BankSyncLastRun: Equatable, Sendable {
    enum Trigger: String, Sendable {
        case manual
        case account
        case background
    }

    let finishedAt: Date
    let trigger: Trigger
    let summary: String
    var failure: BankSyncWholeRequestFailure?
    var tally: BankSyncRunTally?
}

/// The plain alert and the individually styled lines on the Bank Sync screen.
struct BankSyncRunSummary: Equatable {
    var headline: String?
    var detail: String?
    var attention: String?
    var notice: String?

    var text: String {
        let changes = [detail, attention].compactMap { $0 }.joined(separator: " · ")
        return [headline, changes.isEmpty ? nil : changes, notice].compactMap { $0 }.joined(separator: "\n")
    }
}

/// One tally for remote plans and Wallet links. Only committed changes count.
struct BankSyncRunTally: Codable, Equatable, Sendable {
    static let simpleFINNotSyncedNote = "SimpleFIN accounts were not synced."

    private enum Issue: Codable, Equatable, Sendable {
        case whole(BankSyncWholeRequestFailure, BankSyncWholeRequestFailure.Route, accounts: Int)
        case simpleFIN
        case paced(BankSyncWholeRequestFailure?)
        case unfinished(simpleFIN: Bool)
        case download
    }

    struct Account: Codable, Equatable, Sendable {
        let id: String
        let name: String
        let provider: String
        let cause: String?
    }

    private(set) var syncedCount = 0
    private var skippedCount = 0
    private var insertedCount = 0
    private var updatedCount = 0
    private var openingBalanceCount = 0
    private var skippedUnsupportedRule = false
    private var stoppedTotal: Int?
    private var issue: Issue?
    var account: Account?

    private var processed: Int { syncedCount + skippedCount }

    /// Bound every stored counter before adding any of them. Live runs are unaffected.
    func hasValidCounts(for trigger: BankSyncLastRun.Trigger) -> Bool {
        let range = 0...10_000_000
        guard [syncedCount, skippedCount, insertedCount, updatedCount, openingBalanceCount].allSatisfy(range.contains),
              range.contains(processed), openingBalanceCount <= syncedCount,
              syncedCount > 0 || (insertedCount == 0 && updatedCount == 0 && !skippedUnsupportedRule),
              (trigger == .account) == (account != nil) else { return false }
        let attempted = stoppedTotal ?? processed
        guard range.contains(attempted), processed <= attempted,
              stoppedTotal == nil || processed > 0,
              account == nil || attempted <= 1 else { return false }
        if case .whole(_, _, let accounts) = issue {
            // Stopped runs can include failed plans still waiting for their status write.
            return accounts > 0 && accounts <= attempted - syncedCount
        }
        return true
    }

    mutating func recordSkipped() { skippedCount += 1 }

    mutating func record(_ result: BankSyncReview.ApplyResult, skipped: Bool) {
        if skipped { return recordSkipped() }
        insertedCount += result.insertedCount
        updatedCount += result.updatedCount
        openingBalanceCount += result.openingBalanceInserted ? 1 : 0
        syncedCount += 1
        skippedUnsupportedRule = skippedUnsupportedRule || result.skippedUnsupportedRule
    }

    mutating func recordFailures(in run: BankSyncDownloadRun) {
        if let plan = run.plans.first(where: { $0.wholeRequestFailure != nil }),
           let failure = plan.wholeRequestFailure {
            issue = .whole(failure, plan.wholeRequestRoute, accounts: run.plans.count { $0.wholeRequestFailure != nil })
        } else if run.simpleFINFailure != nil {
            issue = .simpleFIN
        }
    }

    func stopped(total: Int, cancelled: Bool, simpleFIN: Bool = false) -> Self? {
        var result = self
        if processed > 0 {
            result.stoppedTotal = total
        } else if cancelled {
            return nil
        } else if issue == nil {
            result.issue = .unfinished(simpleFIN: simpleFIN)
        }
        return result
    }

    func includingWallet(_ wallet: Self, remoteDownloadFailed: Bool = false) -> Self {
        var result = self
        if stoppedTotal != nil || wallet.stoppedTotal != nil {
            result.stoppedTotal = (stoppedTotal ?? processed) + (wallet.stoppedTotal ?? wallet.processed)
        }
        if case .unfinished(true) = issue { result.issue = .simpleFIN }
        if remoteDownloadFailed && issue == nil { result.issue = .download }
        result.syncedCount += wallet.syncedCount
        result.skippedCount += wallet.skippedCount
        result.insertedCount += wallet.insertedCount
        result.updatedCount += wallet.updatedCount
        result.openingBalanceCount += wallet.openingBalanceCount
        result.skippedUnsupportedRule = skippedUnsupportedRule || wallet.skippedUnsupportedRule
        return result
    }

    private var failure: BankSyncWholeRequestFailure? {
        switch issue {
        case .whole(let failure, _, _): failure
        case .paced(let failure): failure
        default: nil
        }
    }

    /// Before tallies were saved, a thrown SimpleFIN failure left only this note.
    private static func missedSimpleFIN(_ run: BankSyncLastRun) -> Bool {
        if run.failure != nil { return true }
        guard let tally = run.tally else {
            return run.trigger != .account && run.summary.contains(simpleFINNotSyncedNote)
        }
        switch tally.issue {
        case .simpleFIN, .paced: return true
        default: return false
        }
    }

    /// Carry only the earlier failure into a wake that skips SimpleFIN.
    mutating func keepSimpleFINFailure(of previous: BankSyncLastRun?) {
        if let previous, Self.missedSimpleFIN(previous) {
            issue = .paced(previous.failure)
        }
    }

    func lastRun(trigger: BankSyncLastRun.Trigger) -> BankSyncLastRun {
        var parts = presentation()
        let summary: String
        if let account {
            // Older builds display this plain account summary verbatim.
            parts.headline = nil
            summary = [account.name, account.provider, parts.text].joined(separator: " · ")
        } else {
            summary = parts.text
        }
        return BankSyncLastRun(finishedAt: Date(), trigger: trigger, summary: summary, failure: failure, tally: self)
    }

    func presentation(accountName: String? = nil) -> BankSyncRunSummary {
        let headline: String
        if let name = accountName ?? account?.name {
            headline = syncedCount == 0 ? "\(name) didn’t sync" : "\(name) synced"
        } else if processed == 0, issue != nil {
            headline = "Sync did not finish"
        } else if let stoppedTotal {
            headline = "Stopped after \(processed) of \(CountedNoun.text(stoppedTotal, "account"))"
        } else if syncedCount == 0 {
            headline = "No accounts synced"
        } else if skippedCount > 0, totalKnown {
            headline = "\(syncedCount) of \(processed) accounts synced"
        } else {
            headline = "\(CountedNoun.text(syncedCount, "account")) synced"
        }
        return BankSyncRunSummary(
            headline: headline,
            detail: syncedCount > 0 ? changesText : nil,
            attention: attention,
            notice: skippedUnsupportedRule ? SkippedRuleNotice.message : nil
        )
    }

    private var totalKnown: Bool {
        switch issue {
        case .simpleFIN, .unfinished, .download: false
        default: true
        }
    }

    private var attention: String? {
        if let cause = account?.cause { return cause }
        switch issue {
        case .whole(let failure, let route, let accounts):
            return accounts == processed ? failure.summary(on: route) : failure.otherAccountsNote(on: route)
        case .simpleFIN, .paced: return Self.simpleFINNotSyncedNote
        case .unfinished: return processed == 0 ? "Nothing was saved." : "Sync did not finish."
        case .download: return "Bank download failed."
        case nil:
            guard skippedCount > 0 else { return nil }
            return skippedCount == 1 ? "1 needs attention" : "\(skippedCount) need attention"
        }
    }

    static func addedText(_ count: Int) -> String? { count > 0 ? "\(count) added" : nil }
    static func updatedText(_ count: Int) -> String? { count > 0 ? "\(count) updated" : nil }

    private var changesText: String {
        var parts = [Self.addedText(insertedCount), Self.updatedText(updatedCount)].compactMap { $0 }
        if openingBalanceCount > 0 {
            parts.append("\(CountedNoun.text(openingBalanceCount, "opening balance")) added")
        }
        return parts.isEmpty ? "No changes" : parts.joined(separator: " · ")
    }
}
