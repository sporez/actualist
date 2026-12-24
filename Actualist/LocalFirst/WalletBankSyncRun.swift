import Foundation

/// The same selection and per-link write for foreground and background.
struct WalletBankSyncRun {
    struct Outcome {
        let linkID: UUID
        let accountID: String
        let result: Result<BankSyncReview.ApplyResult, WalletAccessError>
    }

    private(set) var tally = BankSyncRunTally()
    private(set) var outcomes: [Outcome] = []
    private(set) var failure: WalletAccessError?
    private(set) var inserted: [String: [String]] = [:]

    var count: Int { tally.syncedCount }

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
                    run.tally = run.tally.stopped(total: links.count, cancelled: true) ?? run.tally
                    break
                }
                if error.isCancellation { throw CancellationError() }
                let failure = error as? WalletAccessError ?? .failed
                run.tally.recordSkipped()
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
