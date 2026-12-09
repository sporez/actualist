import Foundation

/// Account downloads from the Actual server's bank-sync routes, shared by every
/// provider: `/simplefin/transactions` (`ActualServerSimpleFINClient`) and
/// `/enablebanking/transactions` (`ActualServerEnableBankingClient`). The
/// planner turns them into plans through `BankSyncDownloadPreparation`.

/// Whether the connected Actual server can sync through a bank-sync provider
/// (`/simplefin/status`, `/enablebanking/status`).
enum BankSyncServerSupport: Equatable, Sendable {
    /// The server answered and has that provider's credentials.
    case configured
    /// The server answered and has no credentials for that provider.
    case notConfigured
    /// 404 / 405 / 501: this server does not host that provider's routes.
    case unsupported
}

/// One normalized transaction row inside an account download. For SimpleFIN
/// the server forwards bridge values: `posted`/`transacted_at` are UNIX
/// seconds and `amount` is a decimal string in the account's currency.
/// Enable Banking's client converts its booking day to UNIX seconds.
struct BankSyncRemoteTransaction: Equatable, Sendable {
    let id: String?
    /// UNIX seconds, UTC-interpreted by the caller.
    let dateUnixSeconds: Int64?
    /// Raw decimal string; converted with `BankSyncAmounts`.
    let amount: String?
    /// Currency attached to the normalized transaction, when supplied. Decoded
    /// as the server sends it; the import never reads it.
    let currency: String?
    let payeeName: String?
    let notes: String?
    /// Booked (posted) vs pending. `nil` when the bridge did not say.
    let booked: Bool?
    /// SimpleFIN-side account id, when present on the row.
    let accountID: String?
    /// All top-level provider fields (plus flattened `extra`) so custom
    /// mappings can resolve keys that never became canonical columns.
    let rawFields: BankSyncRawFields

    init(
        id: String?,
        dateUnixSeconds: Int64?,
        amount: String?,
        currency: String? = nil,
        payeeName: String?,
        notes: String?,
        booked: Bool?,
        accountID: String?,
        rawFields: BankSyncRawFields = BankSyncRawFields()
    ) {
        self.id = id
        self.dateUnixSeconds = dateUnixSeconds
        self.amount = amount
        self.currency = currency
        self.payeeName = payeeName
        self.notes = notes
        self.booked = booked
        self.accountID = accountID
        self.rawFields = rawFields
    }
}

/// Current balance evidence returned with an account download: the provider's
/// decimal string, and its currency as decoded, which the import never reads.
struct BankSyncDecimalBalance: Equatable, Sendable {
    let amount: String
    let currency: String?
}

/// A balance the server already scaled to minor units with Actual's fixed
/// `Math.round(amount * 100)`, whatever the currency (Enable Banking's
/// `startingBalance`), with the currency of the balance it came from.
struct BankSyncMinorUnitBalance: Equatable, Sendable {
    let amount: Int
    let currency: String?
}

/// Per-account download from `/simplefin/transactions` or
/// `/enablebanking/transactions`.
struct BankSyncAccountDownload: Equatable, Sendable {
    let transactions: [BankSyncRemoteTransaction]
    let currentBalance: BankSyncDecimalBalance?
    /// Server-computed opening balance in minor units (Actual's `amountToInteger`).
    /// Prefer `currentBalance` when available.
    let startingBalance: Int?
    /// Enable Banking's balance evidence. Never a decimal string, so it never
    /// goes through the SimpleFIN decimal parser.
    let minorUnitBalance: BankSyncMinorUnitBalance?
    let errorType: String?
    let errorCode: String?

    init(
        transactions: [BankSyncRemoteTransaction],
        currentBalance: BankSyncDecimalBalance? = nil,
        startingBalance: Int?,
        minorUnitBalance: BankSyncMinorUnitBalance? = nil,
        errorType: String?,
        errorCode: String?
    ) {
        self.transactions = transactions
        self.currentBalance = currentBalance
        self.startingBalance = startingBalance
        self.minorUnitBalance = minorUnitBalance
        self.errorType = errorType
        self.errorCode = errorCode?.isEmpty == false ? errorCode : nil
    }

    var hasError: Bool { errorCode != nil }

    var durableStatus: ActualBankSyncDurableStatus {
        guard let errorCode else { return .ok }
        return .providerFailure(type: errorType, code: errorCode)
    }
}
