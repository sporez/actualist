import Foundation

/// The same selection and per-link write for foreground and background.
struct WalletBankSyncRun {
    private var tally = BankSyncRunTally()
    private(set) var failure: WalletAccessError?
    private(set) var inserted: [String: [String]] = [:]

    var count: Int { tally.completedCount }

    func summary(alongside remote: String?) -> String? {
        var parts: [String] = []
        if let remote { parts.append(remote) }
        if count > 0 {
            parts.append("Apple Wallet · " + tally.walletSummary)
        }
        if failure != nil { parts.append("Some Wallet accounts couldn’t sync.") }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }

    @MainActor
    static func apply(
        _ links: [WalletLink], repository: any WalletImportRepositoryProtocol, budgetID: String,
        notificationID: String? = nil, deadline: ContinuousClock.Instant? = nil
    ) async throws -> Self {
        let generation = repository.generation
        let server = repository.server
        var run = Self()
        for link in links {
            try Task.checkCancellation()
            if let deadline, ContinuousClock.now >= deadline { break }
            guard repository.generation == generation, repository.server == server else { throw CancellationError() }
            do {
                let applied = try await repository.sync(link, budgetID: budgetID, notificationID: notificationID)
                run.tally.record(applied, skipped: false)
                run.inserted.merge(applied.insertedTransactionIDsByAccount, uniquingKeysWith: +)
            } catch {
                if error.isCancellation { throw CancellationError() }
                run.failure = error as? WalletAccessError ?? .failed
            }
        }
        return run
    }
}
