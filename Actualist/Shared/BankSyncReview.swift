import Foundation

/// Persisted ownership captured before requesting a bank download.
struct BankSyncLinkIdentity: Equatable, Sendable {
    let storageID: String
    let accountID: String
    let remoteAccountID: String
    let syncSource: String
}

/// Immutable download plans and apply outcomes. The store validates each plan
/// before writing; the feature renders saved effects and blocked accounts.
enum BankSyncReview {
    /// Exact account-balance effect of applying a download. A successful
    /// download either replaces or clears stale bank evidence; a failed
    /// download leaves the prior value untouched.
    enum BalanceDisposition: Equatable, Sendable {
        case set(Int)
        case clear
        case preserve
    }

    /// A downloaded row that could not be normalized (junk amount, missing
    /// date). Never silently dropped: surfaced as a problem row.
    struct Problem: Equatable, Sendable {
        let remoteTransactionID: String?
        let message: String

        static let invalidCustomMapping = Problem(
            remoteTransactionID: nil,
            message: "Custom bank field mapping is invalid. This download was not imported."
        )

        static func unsupportedAccountMove(remoteTransactionID: String?) -> Problem {
            Problem(
                remoteTransactionID: remoteTransactionID,
                message: "A rule moves this transaction to another account. Actualist cannot apply that safely."
            )
        }

        static func missingMappingSide(
            remoteTransactionID: String?,
            isPayment: Bool
        ) -> Problem {
            Problem(
                remoteTransactionID: remoteTransactionID,
                message: isPayment
                    ? "Custom field mapping is missing the payment fields."
                    : "Custom field mapping is missing the deposit fields."
            )
        }
    }

    /// Exact user-visible effects of one matched transaction. This snapshot
    /// is assembled from the same `MatchedUpdate` the store applies, so
    /// result details never guess from aggregate counts.
    struct MatchDetail: Equatable, Sendable {
        let transactionID: String
        let dayID: String
        let amountMinorUnits: Int
        let currentPayeeName: String?
        let changes: [MatchChange]
    }

    struct MatchChange: Equatable, Sendable {
        enum Field: Equatable, Sendable {
            case bankIDAttached
            case bankIDReplaced
            /// The download had no ID, so the writer clears the stored one.
            case bankIDRemoved
            case payee
            case newPayee
            case date
            case category
            case bankPayee
            case notes
            case cleared
            case splitChildrenCleared
        }

        let field: Field
        let oldValue: String?
        let newValue: String?
    }

    /// One linked account's planned writes, including its opening balance.
    struct AccountPlan: Equatable, Sendable {
        let link: BankSyncLinkIdentity
        let durableStatus: ActualBankSyncDurableStatus
        let inserts: [BankSyncReconciliation.Candidate]
        let updates: [BankSyncReconciliation.MatchedUpdate]
        let matchDetails: [MatchDetail]
        let unchangedCount: Int
        let problems: [Problem]
        let openingBalance: BankSyncReconciliation.OpeningBalance?
        let balanceDisposition: BalanceDisposition

        /// Unique token captured before this download starts. A stale
        /// plan (a newer download happened since) is refused at apply time.
        let generation: UUID

        /// The matched rows (and cascade children) as the review saw them.
        /// Apply refuses the plan when any of them changed since (5.2c).
        var reviewedRows: [BankSyncReconciliation.Existing] = []

        /// Where each insert stands in the account's download. Matching the same download again keeps
        /// these positions, so they tell rows apart that share an ID, or have none.
        var insertSources: [Int] = []

        /// Set on every plan of a run whose whole request failed. The durable
        /// status above is still written per account, as Actual clients do.
        var wholeRequestFailure: BankSyncWholeRequestFailure?
        /// Where the failed download came from; only meaningful with `wholeRequestFailure`.
        var wholeRequestRoute: BankSyncWholeRequestFailure.Route = .server
        var skippedUnsupportedRule = false
    }

    struct ApplyResult: Equatable, Sendable {
        let insertedCount: Int
        let updatedCount: Int
        let openingBalanceMinorUnits: Int?
        var openingBalanceInserted: Bool { openingBalanceMinorUnits != nil }
        let insertedTransactionIDsByAccount: [String: [String]]
        let skippedUnsupportedRule: Bool

        var insertedTransactionIDs: [String] {
            insertedTransactionIDsByAccount.keys.sorted().flatMap {
                insertedTransactionIDsByAccount[$0] ?? []
            }
        }

        init(
            insertedCount: Int,
            updatedCount: Int,
            openingBalanceMinorUnits: Int?,
            insertedTransactionIDsByAccount: [String: [String]],
            skippedUnsupportedRule: Bool = false
        ) {
            self.insertedCount = insertedCount
            self.updatedCount = updatedCount
            self.openingBalanceMinorUnits = openingBalanceMinorUnits
            self.insertedTransactionIDsByAccount = insertedTransactionIDsByAccount
            self.skippedUnsupportedRule = skippedUnsupportedRule
        }
    }
}

/// The account committed atomically, but its local display refresh failed.
/// Carries the actual outcome so a stopped run retains its saved counts.
struct BankSyncCommittedRefreshError: LocalizedError {
    let result: BankSyncReview.ApplyResult
    let underlyingError: any Error

    var errorDescription: String? {
        "Your changes were saved on this device, but the screen could not update. Sync again to refresh."
    }
}

/// Outcome of the Phase 6 background bank-sync step: how many linked
/// accounts were applied and which transactions were inserted, keyed by
/// local account. Pure value passed to the background workflow.
struct BankSyncBackgroundApplyResult: Equatable, Sendable {
    let accountCount: Int
    let insertedTransactionIDsByAccount: [String: [String]]
}

struct BankSyncBackgroundApplyRequest: Equatable, Sendable {
    let budgetID: String
    /// Nil when alerts are disabled. Foreground imports never use this request.
    let notificationID: String?
    /// What is left of the background run when the bank step starts.
    var timeLimit: Duration? = nil
}
