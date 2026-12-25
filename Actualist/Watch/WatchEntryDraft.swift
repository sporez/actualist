import Foundation

/// The transaction being typed on the watch.
struct WatchEntryDraft: Equatable, Sendable {
    /// Keeps a typed amount inside `Int` on every watch, where it can be 32 bits.
    static let maximumMinorUnits = 999_999_999

    let currency: BudgetCurrency
    var direction: WatchTransactionRequest.Direction = .expense {
        didSet { if direction != oldValue { categoryID = nil; choseCategory = false; suggestCategory() } }
    }
    var accountID: String?
    /// Stored minor units; typed digits shift in from the right, as on the phone's number pad.
    private(set) var minorUnits = 0
    private(set) var payee: Payee?
    private(set) var categoryID: String?
    /// A category picked by hand survives a later payee change; a suggested one follows it.
    private var choseCategory = false

    enum Payee: Equatable, Sendable {
        case saved(WatchEntryOptions.Payee)
        case named(String)

        var name: String {
            switch self {
            case .saved(let payee): payee.name
            case .named(let name): name
            }
        }
    }

    init(options: WatchEntryOptions, categoryID: String? = nil) {
        currency = options.currency
        accountID = options.defaultAccountID
        if let categoryID { chooseCategory(categoryID) }
    }

    var amountText: String { currency.formatted(minorUnits) }
    var hasAmount: Bool { minorUnits > 0 }

    /// Ignores a digit that would pass the limit.
    mutating func append(digit: Int) {
        let unit = currency.minorUnitsPerTypedDigit
        guard (0...9).contains(digit), minorUnits <= (Self.maximumMinorUnits - digit * unit) / 10 else { return }
        minorUnits = minorUnits * 10 + digit * unit
    }

    mutating func deleteLastDigit() {
        let unit = currency.minorUnitsPerTypedDigit
        minorUnits = minorUnits / unit / 10 * unit
    }

    mutating func clearAmount() {
        minorUnits = 0
    }

    mutating func choosePayee(_ payee: WatchEntryOptions.Payee) {
        self.payee = .saved(payee)
        suggestCategory()
    }

    /// A dictated or typed name. Blank text means no payee.
    mutating func namePayee(_ text: String, options: WatchEntryOptions) {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            clearPayee()
            return
        }
        if let match = options.payees.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            choosePayee(match)
        } else {
            payee = .named(name)
            suggestCategory()
        }
    }

    mutating func clearPayee() {
        payee = nil
        suggestCategory()
    }

    /// Nil leaves the category to the budget's rules.
    mutating func chooseCategory(_ id: String?) {
        categoryID = id
        choseCategory = id != nil
    }

    private mutating func suggestCategory() {
        guard !choseCategory else { return }
        categoryID = if direction == .expense, case .saved(let payee) = payee { payee.categoryID } else { nil }
    }

    /// Nil without an amount. An off-budget account has no categories.
    func request(
        id: UUID = UUID(), budget: WatchBudget, now: Date = Date(), timeZone: TimeZone = .autoupdatingCurrent
    ) -> WatchTransactionRequest? {
        guard hasAmount else { return nil }
        let isOffBudget = budget.accounts.contains { $0.id == accountID && $0.isOffBudget }
        var payeeID: String?
        if case .saved(let saved) = payee { payeeID = saved.id }
        return WatchTransactionRequest(
            id: id, budgetID: budget.id, budgetFileID: budget.fileID, direction: direction, amountMinorUnits: minorUnits,
            accountID: accountID, payeeID: payeeID, payeeName: payee?.name,
            categoryID: isOffBudget ? nil : categoryID,
            createdAt: now, timeZoneIdentifier: timeZone.identifier
        )
    }
}
