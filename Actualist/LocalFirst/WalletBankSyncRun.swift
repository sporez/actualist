import Foundation

/// The same selection and per-link write for foreground and background.
struct WalletBankSyncRun {
    struct Outcome {
        let linkID: UUID
        let accountID: String
        let result: Result<BankSyncReview.ApplyResult, WalletAccessError>
    }

    private var tally = BankSyncRunTally()
    private var stoppedSummary: String?
    private(set) var outcomes: [Outcome] = []
    private(set) var failure: WalletAccessError?
    private(set) var inserted: [String: [String]] = [:]

    var count: Int { tally.completedCount }

    func summary(alongside remote: String?) -> String? {
        var parts: [String] = []
        if let remote {
            let partial = count > 0 && remote == BankSyncRunTally.nothingSavedSummary
            parts.append(partial ? BankSyncRunTally.unfinishedSummary : remote)
        }
        if count > 0 {
            parts.append("Apple Wallet · " + (stoppedSummary ?? tally.walletSummary))
        }
        if failure != nil { parts.append("Some Wallet accounts couldn’t sync.") }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    @MainActor
    static func apply(
        _ links: [WalletLink], repository: any WalletImportRepositoryProtocol, budgetID: String,
        foreground: Bool = false, notificationID: String? = nil, deadline: ContinuousClock.Instant? = nil
    ) async throws -> Self {
        let generation = repository.generation
        let server = repository.server
        var run = Self()
        for link in links {
            let result: Result<BankSyncReview.ApplyResult, WalletAccessError>
            do {
                try Task.checkCancellation()
                if let deadline, ContinuousClock.now >= deadline { break }
                guard repository.generation == generation, repository.server == server else { throw CancellationError() }
                let applied = try await repository.sync(link, budgetID: budgetID, notificationID: notificationID)
                result = .success(applied)
                run.tally.record(applied, skipped: false)
                run.inserted.merge(applied.insertedTransactionIDsByAccount, uniquingKeysWith: +)
            } catch {
                if foreground && (error.isCancellation || error as? WalletAccessError == .cancelled) {
                    run.stoppedSummary = run.tally.stoppedSummary(totalCount: links.count)
                    break
                }
                if error.isCancellation { throw CancellationError() }
                let failure = error as? WalletAccessError ?? .failed
                run.failure = failure
                result = .failure(failure)
            }
            if foreground {
                run.outcomes.append(Outcome(linkID: link.id, accountID: link.accountID, result: result))
            }
        }
        return run
    }
}
