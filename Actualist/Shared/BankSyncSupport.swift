import Foundation

/// One authoritative gate for mutations owned by the SimpleFIN Bank Sync
/// surface (link, unlink, lifecycle). Other Actual-supported provider links
/// remain visible but read-only there; which links can download is
/// `BankSyncProviderKind(syncSource:)`.
enum BankSyncLinkEligibility {
    static let simpleFINSource = "simpleFin"
    static let enableBankingSource = "enableBanking"

    static func isSimpleFIN(syncSource: String?) -> Bool {
        syncSource == simpleFINSource
    }
}

/// Durable `accounts.bank_sync_status` vocabulary that the local database and
/// the Accounts status dot already understand. Unknown codes render as
/// failures, matching `ActualAccount.bankSyncState`.
enum ActualBankSyncDurableStatus: String, Sendable {
    case ok
    case attentionRequired = "attention-required"
    case reauthRequired = "reauth-required"
    case rateLimitExceeded = "rate-limit-exceeded"
    case timedOut = "timed-out"
    case accountMissing = "account-missing"
    case notConfigured = "not-configured"
    case failed

    /// Maps a download's error code onto the durable vocabulary. A nil code
    /// is a successful download. Codes come from the server's bank-sync
    /// error envelope (`TIMED_OUT`, `ACCOUNT_MISSING`,
    /// `RATE_LIMIT_EXCEEDED`, auth failures, provider-specific codes).
    /// Enable Banking sends an expired consent as `ITEM_LOGIN_REQUIRED` and
    /// missing server credentials as `NOT_CONFIGURED`, which loot-core's
    /// `getBankSyncStatusFromError` stores as `reauth-required` and
    /// `not-configured`.
    static func from(errorCode: String?) -> ActualBankSyncDurableStatus {
        guard let errorCode else {
            return .ok
        }
        switch errorCode.uppercased() {
        case "TIMED_OUT":
            return .timedOut
        case "ACCOUNT_MISSING":
            return .accountMissing
        case "ACCOUNT_NEEDS_ATTENTION":
            return .attentionRequired
        case "RATE_LIMIT_EXCEEDED":
            return .rateLimitExceeded
        case "INVALID_ACCESS_TOKEN", "UNAUTHORIZED", "INVALID_CREDENTIALS", "ITEM_LOGIN_REQUIRED":
            return .reauthRequired
        case "NOT_CONFIGURED":
            return .notConfigured
        default:
            return .failed
        }
    }
}

/// Currency-safe conversions for bank-sync downloads. Amount scaling always
/// goes through the budget's `BudgetCurrency` scale — never `* 100`.
enum BankSyncAmounts {
    /// Canonical ISO-style code when the provider supplied one. Missing or
    /// mismatched currency is a blocking normalization problem because amount
    /// units cannot otherwise be interpreted safely.
    static func normalizedCurrencyCode(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let code = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return code.isEmpty ? nil : code
    }

    /// Parses a raw decimal string from the SimpleFIN bridge into integer
    /// minor units using the budget currency's scale. Returns `nil` for junk
    /// rather than guessing: only an optional sign, digits, and at most one
    /// `.` separator are accepted.
    static func minorUnits(fromDecimal raw: String?, currency: BudgetCurrency) -> Int? {
        guard let raw else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else {
            return nil
        }

        var body = Substring(trimmed)
        var sign = 1
        if body.first == "-" {
            sign = -1
            body = body.dropFirst()
        } else if body.first == "+" {
            body = body.dropFirst()
        }

        guard !body.isEmpty else {
            return nil
        }

        var seenSeparator = false
        for character in body {
            if character == "." {
                if seenSeparator {
                    return nil
                }
                seenSeparator = true
            } else if !character.isNumber {
                return nil
            }
        }
        // Require at least one digit, and reject a leading lone separator
        // (".50") so junk is never guessed into an amount.
        guard body.contains(where: \.isNumber), body.first != "." else {
            return nil
        }

        guard let decimal = Decimal(string: String(body), locale: Locale(identifier: "en_US_POSIX")) else {
            return nil
        }
        guard let minorUnits = currency.minorUnits(fromDisplay: decimal) else {
            return nil
        }
        return sign * minorUnits
    }

    /// UTC calendar day (`YYYYMMDD`) from UNIX seconds, matching the server's
    /// `toISOString().split('T')[0]` interpretation of bridge timestamps.
    static func dayID(fromUnixSeconds seconds: Int64) -> String {
        PackedDate.compact(ActualDateOnly.dayID(from: Date(timeIntervalSince1970: TimeInterval(seconds)), timeZone: ActualDateOnly.utc))
    }

    /// Inverse of the draft date convention: local noon on the given calendar
    /// day (`TransactionDraft.date`'s local day is the transaction day). Pass
    /// `ActualDateOnly.utc` only to pair with `dayID(fromUnixSeconds:)`.
    static func date(fromDayID dayID: String, timeZone: TimeZone = .autoupdatingCurrent) -> Date? {
        let characters = Array(dayID)
        guard characters.count == 8, characters.allSatisfy(\.isNumber) else {
            return nil
        }
        return ActualDateOnly.date(
            from: "\(dayID.prefix(4))-\(dayID.dropFirst(4).prefix(2))-\(dayID.suffix(2))",
            timeZone: timeZone
        )
    }

    /// Today as a compact `YYYYMMDD` day in `timeZone` (the device zone by
    /// default). Actual's `monthUtils.currentDay()` is the local date, and it
    /// bounds the sync window and dates a starting balance
    /// (loot-core `server/accounts/sync.ts`).
    static func todayDayID(now: Date = Date(), timeZone: TimeZone = .autoupdatingCurrent) -> String {
        PackedDate.compact(ActualDateOnly.today(now: now, timeZone: timeZone))
    }

    /// Sync lookback start in `YYYY-MM-DD`: `max(today − 89 days, oldest live
    /// transaction date)` — the full 90-day window for an empty account
    /// (loot-core `getAccountSyncStartDate`). Today is the local day.
    static func lookbackStartDate(
        oldestLiveTransactionDayID: String?,
        now: Date = Date(),
        timeZone: TimeZone = .autoupdatingCurrent
    ) -> String {
        let today = ActualDateOnly.today(now: now, timeZone: timeZone)
        let earliestAllowed = ActualDateOnly.shiftedDayID(today, byDays: -89) ?? today
        // Only a compact `YYYYMMDD` oldest day counts; anything else is ignored.
        guard let oldestLiveTransactionDayID,
              let oldestDate = date(fromDayID: oldestLiveTransactionDayID, timeZone: ActualDateOnly.utc) else {
            return earliestAllowed
        }
        let oldest = ActualDateOnly.dayID(from: oldestDate, timeZone: ActualDateOnly.utc)
        return oldest > earliestAllowed ? oldest : earliestAllowed
    }
}

/// Pure conversion from provider evidence to the explicit account-balance
/// effect carried by a Bank Sync review plan.
enum BankSyncBalancePlanning {
    static func disposition(
        download: BankSyncAccountDownload,
        fallbackRemote: SimpleFINRemoteAccount?,
        currency: BudgetCurrency
    ) -> BankSyncReview.BalanceDisposition {
        guard !download.hasError else { return .preserve }

        // Already in minor units at Actual's fixed ×100, so it is right only
        // for a two-decimal budget, and only in the budget's currency.
        if let balance = download.minorUnitBalance {
            guard currency.displayDecimalPlaces == 2,
                  let code = BankSyncAmounts.normalizedCurrencyCode(balance.currency),
                  currency.accepts(code) else {
                return .clear
            }
            return .set(balance.amount)
        }

        let evidence = download.currentBalance ?? fallbackRemote?.balance.map {
            BankSyncDecimalBalance(amount: $0, currency: fallbackRemote?.currency)
        }
        if let evidence {
            guard let balanceCurrency = BankSyncAmounts.normalizedCurrencyCode(
                evidence.currency
            ),
            currency.accepts(balanceCurrency),
            let minorUnits = BankSyncAmounts.minorUnits(
                fromDecimal: evidence.amount,
                currency: currency
            ) else {
                return .clear
            }
            return .set(minorUnits)
        }

        if currency.displayDecimalPlaces == 2, let startingBalance = download.startingBalance {
            return .set(startingBalance)
        }
        return .clear
    }
}

/// The provider a linked account downloads through, from its stored
/// `account_sync_source`. SimpleFIN downloads in one batch, Enable Banking
/// one account at a time; GoCardless, Pluggy.ai and Akahu links have none.
/// Also keys the open-path cache, so one provider's capability cannot
/// overwrite another's.
enum BankSyncProviderKind: Hashable, Sendable {
    case simpleFIN
    case enableBanking

    init?(syncSource: String?) {
        switch syncSource {
        case BankSyncLinkEligibility.simpleFINSource: self = .simpleFIN
        case BankSyncLinkEligibility.enableBankingSource: self = .enableBanking
        default: return nil
        }
    }
}

/// In-memory Bank Sync open-path cache, keyed by opened server URL, budget
/// file ID and provider kind. The server can hold SimpleFIN credentials for a
/// single budget, so two budgets on one server may see different support and
/// remotes. Enable Banking credentials are server-wide, but its support uses
/// the same key shape. Optimistic UI only; downloads still resolve the live
/// provider. Cleared on store `reset()`. Changing SimpleFIN support for a key
/// drops that provider's remotes because server and device-claim feeds are
/// not interchangeable.
struct BankSyncSessionCache: Equatable {
    private struct Key: Hashable {
        var serverURL: String
        var fileID: String
        var kind: BankSyncProviderKind
    }

    private var supportByKey: [Key: BankSyncServerSupport] = [:]
    private var simpleFINRemoteAccountsByKey: [Key: [SimpleFINRemoteAccount]] = [:]

    func simpleFINSupport(for serverURL: String, fileID: String) -> BankSyncServerSupport? {
        supportByKey[Key(serverURL: serverURL, fileID: fileID, kind: .simpleFIN)]
    }

    func enableBankingSupport(for serverURL: String, fileID: String) -> BankSyncServerSupport? {
        supportByKey[Key(serverURL: serverURL, fileID: fileID, kind: .enableBanking)]
    }

    mutating func rememberEnableBankingSupport(
        _ support: BankSyncServerSupport,
        for serverURL: String,
        fileID: String
    ) {
        supportByKey[Key(serverURL: serverURL, fileID: fileID, kind: .enableBanking)] = support
    }

    func simpleFINRemoteAccounts(for serverURL: String, fileID: String) -> [SimpleFINRemoteAccount]? {
        simpleFINRemoteAccountsByKey[Key(serverURL: serverURL, fileID: fileID, kind: .simpleFIN)]
    }

    mutating func rememberSimpleFINSupport(
        _ support: BankSyncServerSupport,
        for serverURL: String,
        fileID: String
    ) {
        let key = Key(serverURL: serverURL, fileID: fileID, kind: .simpleFIN)
        if supportByKey[key] != support {
            simpleFINRemoteAccountsByKey[key] = nil
        }
        supportByKey[key] = support
    }

    mutating func rememberSimpleFINRemoteAccounts(
        _ accounts: [SimpleFINRemoteAccount],
        for serverURL: String,
        fileID: String
    ) {
        simpleFINRemoteAccountsByKey[Key(serverURL: serverURL, fileID: fileID, kind: .simpleFIN)] = accounts
    }

    mutating func clearSimpleFINRemoteAccounts() {
        let keys = simpleFINRemoteAccountsByKey.keys.filter { $0.kind == .simpleFIN }
        for key in keys {
            simpleFINRemoteAccountsByKey[key] = nil
        }
    }

    mutating func clear() {
        supportByKey = [:]
        simpleFINRemoteAccountsByKey = [:]
    }
}
