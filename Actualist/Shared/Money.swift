import Foundation

struct Money: Hashable, Sendable {
    var minorUnits: Int

    init(minorUnits: Int) {
        self.minorUnits = minorUnits
    }
}

extension Int {
    var actualMoney: Money {
        Money(minorUnits: self)
    }
}

extension Money {
    /// Largest absolute amount (Actual minor units) a user gesture or a write
    /// restoring one may create. Shared by the move-money workflow and the
    /// History undo conflict check.
    static let maximumUserAmountMinorUnits = 9_000_000_000_000_000
}

enum PrivacyDisplayKind {
    case account
    case budget
    case category
    case categoryGroup
    case payee
}

enum PrivacyDisplay {
    /// Resolve against the full server list so a filtered picker shows the
    /// same sample names as the picker that shows every entry.
    struct BudgetNames {
        private let enabled: Bool
        private let collisionNames: [String: String]

        init(budgets: [ActualBudget], enabled: Bool) {
            self.enabled = enabled
            guard enabled else {
                collisionNames = [:]
                return
            }
            let idsByName = Dictionary(grouping: Set(budgets.map(\.syncID))) {
                PrivacyDisplay.sampleName(for: .budget, id: $0)
            }
            var names: [String: String] = [:]
            for (name, ids) in idsByName where ids.count > 1 {
                for (index, id) in ids.sorted().enumerated() {
                    names[id] = "\(name) (\(index + 1))"
                }
            }
            collisionNames = names
        }

        subscript(budget: ActualBudget) -> String {
            collisionNames[budget.syncID]
                ?? PrivacyDisplay.name(budget.name, enabled: enabled, kind: .budget, id: budget.syncID)
        }
    }

    /// Resolves the displayed name of the currently selected budget, applying
    /// the sample-values privacy toggle when enabled.
    static func selectedBudgetName(
        name: String?,
        id: String?,
        fileID: String?,
        budgets: [ActualBudget],
        randomized: Bool
    ) -> String {
        guard let name else {
            return "None"
        }
        guard randomized else {
            return name
        }
        if let fileID, let budget = budgets.first(where: { $0.localFirstFileID == fileID }) {
            return BudgetNames(budgets: budgets, enabled: true)[budget]
        }
        return sampleName(for: .budget, id: id ?? name)
    }

    /// The name an entity shows: its real name, or, with Sample Values on, the
    /// one sample name its kind and ID give it. Every screen uses this, so an
    /// account, payee, category or budget reads the same everywhere. An entity
    /// with no ID (typed payee text) passes its text as the ID.
    static func name(_ realName: String, enabled: Bool, kind: PrivacyDisplayKind, id: String) -> String {
        enabled ? sampleName(for: kind, id: id) : realName
    }

    /// A sample note for a transaction. A note belongs to no entity, so it is
    /// keyed by its transaction.
    static func sampleNote(transactionID: String) -> String {
        sampleName(for: .payee, id: "notes-\(transactionID)")
    }

    /// The sample name alone, for a site that has already decided to mask.
    static func sampleName(for kind: PrivacyDisplayKind, id: String) -> String {
        let value = stableHash(id)
        let index = Int(value % UInt64(names(for: kind).count))
        let suffix = Int((value / 17) % 90) + 10

        switch kind {
        case .budget:
            return "Sample Budget \(suffix)"
        case .account:
            return "\(names(for: kind)[index]) \(suffix)"
        case .category, .categoryGroup, .payee:
            return names(for: kind)[index]
        }
    }

    static func amount(
        _ original: Int?,
        seed: String,
        currency: BudgetCurrency = .usd,
        minimumDollars: Int = 4,
        maximumDollars: Int = 900
    ) -> Int {
        let value = stableHash(seed)
        let unitSpan = max(maximumDollars - minimumDollars, 1)
        let units = minimumDollars + Int(value % UInt64(unitSpan + 1))
        let scale = BudgetCurrency.storageScale
        // A zero-decimal currency shows whole units, so a sample amount carries no fraction.
        let fraction = currency.displayDecimalPlaces == 0
            ? 0
            : Int((value / 97) % UInt64(scale))
        let sign = (original ?? 0) < 0 ? -1 : 1
        return sign * ((units * scale) + fraction)
    }

    static func money(
        _ original: Int?,
        seed: String,
        currency: BudgetCurrency = .usd,
        minimumDollars: Int = 4,
        maximumDollars: Int = 900
    ) -> String {
        amount(
            original,
            seed: seed,
            currency: currency,
            minimumDollars: minimumDollars,
            maximumDollars: maximumDollars
        ).actualMoney.formatted(using: currency)
    }

    /// The one privacy-or-plain money text. With `enabled`, a sample value from
    /// `money`; otherwise the real amount through `currency.formatted`. A nil
    /// `amount` shows `nilText` when given, else is treated as zero.
    static func text(
        _ amount: Int?,
        enabled: Bool,
        seed: String,
        currency: BudgetCurrency,
        maximumDollars: Int = 900,
        nilText: String? = nil
    ) -> String {
        if amount == nil, let nilText { return nilText }
        guard enabled else { return currency.formatted(amount ?? 0) }
        return money(amount, seed: seed, currency: currency, maximumDollars: maximumDollars)
    }

    static func stableHash(_ value: String) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in value.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        return hash
    }

    private static func names(for kind: PrivacyDisplayKind) -> [String] {
        switch kind {
        case .account:
            ["Checking", "Savings", "Reserve", "Credit Card", "Cash", "Travel Card", "Brokerage", "Rewards Card"]
        case .budget:
            ["Sample Budget"]
        case .category:
            ["Groceries", "Dining", "Transport", "Utilities", "Subscriptions", "Home", "Health", "Travel", "Gifts", "Shopping", "Fuel", "Savings"]
        case .categoryGroup:
            ["Essentials", "Everyday", "Lifestyle", "Goals", "Bills", "Flex", "Long Term"]
        case .payee:
            ["Market", "Cafe", "Pharmacy", "Hardware", "Transit", "Bookstore", "Store", "Service", "Clinic", "Vendor", "Online Shop"]
        }
    }
}
