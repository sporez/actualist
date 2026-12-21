import Foundation

/// One account line on the screen, pre-formatted for display.
struct BankSyncAccountLine: Identifiable, Equatable {
    let id: String
    var name: String
    let isLinked: Bool
    /// The provider the link downloads through; nil when unlinked or
    /// linked to a provider Actualist cannot sync (GoCardless and others).
    let provider: BankSyncProviderKind?
    /// Provider-side account id when linked.
    let remoteAccountID: String?
    let lastSync: Date?
    var lastSyncAge: String {
        lastSync.map { CompactAgeText.text(since: $0, now: Date()) } ?? "Never"
    }
    var lastSyncText: String {
        guard isLinked else { return "Not linked" }
        return lastSync == nil ? "Never synced" : "Synced " + lastSyncAge
    }
    let statusText: String?
    /// A line under the account, e.g. where to reconnect a failing link.
    let statusHintText: String?
    let statusColorKind: StatusColorKind
    /// The account sheet's footer for a linked account.
    let linkedFooterText: String

    var walletRow: WalletImportCoordinator.Row?

    private var providerName: String? {
        if walletRow != nil { return "Apple Wallet" }
        switch provider {
        case .simpleFIN: return "SimpleFIN"
        case .enableBanking: return "Enable Banking"
        case nil: return nil
        }
    }

    var subtitle: String {
        providerName.map { "\($0) · \(lastSyncText)" } ?? lastSyncText
    }

    /// Wallet runs already name their provider in the summary. For a server
    /// run, the selected account supplies the provider even if the run failed.
    func scopedResult(_ run: BankSyncLastRun) -> BankSyncLastRun {
        let summary = [name, providerName, run.summary].compactMap { $0 }.joined(separator: " · ")
        return BankSyncLastRun(finishedAt: run.finishedAt, trigger: run.trigger, summary: summary, failure: run.failure)
    }

    static func walletID(_ linkID: UUID) -> String { "wallet-\(linkID)" }

    /// Local Wallet links can survive a destination closing or gaining a
    /// server feed. Keep those links reachable for unlinking.
    static func displayed(accounts: [Self], wallet: [WalletImportCoordinator.Row]) -> [Self] {
        guard !wallet.isEmpty else { return accounts }
        let occupied = Set(wallet.map { $0.link.accountID })
        let local = wallet.map { row in
            Self(
                id: walletID(row.id), name: row.name, isLinked: true, provider: nil, remoteAccountID: nil,
                lastSync: row.link.lastSync,
                statusText: row.needsAttention ? "Needs attention" : nil, statusHintText: nil,
                statusColorKind: StatusColorKind(row.state),
                linkedFooterText: "Unlinking stops imports on this device and keeps existing transactions.",
                walletRow: row
            )
        }
        return local + accounts.filter { $0.isLinked || !occupied.contains($0.id) }
    }

    /// Server feed eligibility. Wallet checks consent separately.
    var isSyncable: Bool { provider != nil }
    /// Enable Banking links belong to the Actual web app.
    var canUnlink: Bool { walletRow != nil || provider == .simpleFIN }

    enum StatusColorKind {
        case none, healthy, pending, failed

        init(_ state: ActualBankSyncState) {
            switch state {
            case .healthy: self = .healthy
            case .pending: self = .pending
            case .failed: self = .failed
            }
        }
    }
}

extension BankSyncAccountStatusRow {
    func toLine(lastRunFailure: BankSyncWholeRequestFailure?) -> BankSyncAccountLine {
        let provider = isLinked ? BankSyncProviderKind(syncSource: syncSource) : nil
        return BankSyncAccountLine(
            id: id,
            name: name,
            isLinked: isLinked,
            provider: provider,
            remoteAccountID: remoteAccountID,
            lastSync: lastSyncEpochMilliseconds.map { Date(timeIntervalSince1970: TimeInterval($0) / 1_000) },
            statusText: BankSyncCopy.statusText(
                durableStatus: durableStatus,
                lastRunFailure: lastRunFailure,
                provider: provider
            ),
            statusHintText: BankSyncCopy.failedHint(durableStatus: durableStatus, provider: provider),
            statusColorKind: BankSyncCopy.statusColorKind(
                durableStatus: durableStatus,
                isLinked: isLinked
            ),
            linkedFooterText: BankSyncCopy.linkedFooter(provider: provider, durableStatus: durableStatus)
        )
    }
}
