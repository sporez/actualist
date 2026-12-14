import Foundation

/// Why the server refuses to sync the copy of a budget on this device. The
/// server was reached and the copy stays usable, so a block is not being offline.
enum BudgetSyncBlock: Equatable, Sendable {
    /// Sync was reset, or the encryption key changed, after this copy was
    /// downloaded. Only a new download syncs again.
    case reset
    /// A reset has started and its new file is not on the server yet.
    case needsUpload

    /// Nil when `error` is not a refusal of this copy.
    init?(_ error: any Error) {
        if (error as? LocalFirstError) == .budgetEncryptionChanged {
            self = .reset
            return
        }
        guard case .syncRejected(_, let reason)? = error as? ActualAPIError else { return nil }
        switch reason {
        case .fileHasReset, .fileHasNewKey: self = .reset
        case .fileNeedsUpload: self = .needsUpload
        case .fileOldVersion, .fileKeyMismatch, .clockDrift, .invalidTimestamp: return nil
        }
    }
}
