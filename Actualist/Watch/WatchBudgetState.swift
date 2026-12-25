import Foundation

/// Everything the watch shows. The phone replaces it as a whole.
///
/// Amounts arrive as display text with a tone, never as minor units: `Int` is 32 bits on
/// Apple Watch Series 8 and older, so a stored amount could fail to decode there and no
/// simulator would show it. The phone does the money math; the watch draws.
struct WatchBudgetState: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let order: WatchStateOrder
    /// How old the numbers are, for display only. Nothing is ordered by a clock.
    let sentAt: Date
    /// Always a dark theme; the watch has no light appearance.
    let theme: ActualistThemeOption
    /// Nil while no budget is open on the phone.
    let budget: WatchBudget?

    init(order: WatchStateOrder, sentAt: Date, theme: ActualistThemeOption, budget: WatchBudget?) {
        schemaVersion = Self.currentSchemaVersion
        self.order = order
        self.sentAt = sentAt
        self.theme = theme
        self.budget = budget
    }

    func hasSameContent(as other: WatchBudgetState) -> Bool {
        schemaVersion == other.schemaVersion && theme == other.theme && budget == other.budget
    }
}

/// The phone's own count of the states it made. Channels deliver them in any order.
struct WatchStateOrder: Codable, Equatable, Sendable {
    let issuer: UUID
    let number: Int

    func isLater(than other: WatchStateOrder) -> Bool {
        issuer == other.issuer && number > other.number
    }
}

struct WatchAmount: Codable, Equatable, Sendable {
    let text: String
    /// For the smallest spaces, such as "$2.4K".
    let compact: String
    let tone: AmountTone
}

struct WatchBudget: Codable, Equatable, Sendable {
    let id: String
    let name: String
    /// `yyyy-MM`, the month the numbers belong to.
    let month: String
    /// Sample Values is on: every name and amount here is made up.
    let usesSampleValues: Bool
    let overview: WatchOverview
    let spending: WatchSpendingTrend?
    let categoryGroups: [WatchCategoryGroup]
    let accounts: [WatchAccount]
    let netWorth: WatchNetWorth?
    let transactions: [WatchTransaction]
    /// Nil when the watch may not log, as with Sample Values on.
    let entry: WatchEntryOptions?
}

struct WatchOverview: Codable, Equatable, Sendable {
    /// "To Budget", or a tracking budget's savings title.
    let headlineTitle: String
    let headline: WatchAmount
    let spent: WatchAmount
    let budgeted: WatchAmount
    let income: WatchAmount
    /// Spending against what was budgeted, or income without a budget. Above 1 when over;
    /// nil when neither gives the spending a scale.
    let spentFraction: Double?
    /// "Budgeted" or "income", naming what `spentFraction` is a share of.
    let baseTitle: String
    let base: WatchAmount
    let overspentCount: Int
    let uncategorizedCount: Int
}

/// This month's running total of expense spending beside last month's.
struct WatchSpendingTrend: Codable, Equatable, Sendable {
    /// Display units, one value per day from the 1st through today.
    let thisMonth: [Double]
    /// Display units, one value for every day of last month.
    let lastMonth: [Double]
    /// Expense spending through today, excluding later dates in the month.
    let total: WatchAmount
    let today: WatchAmount
    /// How this month compares with last month at the same day, without a sign. Nil with no
    /// spending last month.
    let difference: WatchAmount?
    let isBelowLastMonth: Bool
}

struct WatchCategoryGroup: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let categories: [WatchCategory]
}

struct WatchCategory: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let available: WatchAmount
    let spent: WatchAmount
    /// Spent plus what is still available.
    let total: WatchAmount
    let spentFraction: Double?
}

struct WatchAccount: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let name: String
    let isOffBudget: Bool
    let balance: WatchAmount?
}

struct WatchNetWorth: Codable, Equatable, Sendable {
    let balance: WatchAmount
    /// Signed text, such as "+$1,204.00".
    let change: WatchAmount
    let period: String
    let points: [Double]
}

struct WatchTransaction: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let payee: String
    /// `yyyy-MM-dd`.
    let day: String
    let amount: WatchAmount?
    let accountName: String
    let categoryName: String?
}

/// What the log screen offers. Expense categories and accounts come from the budget itself.
struct WatchEntryOptions: Codable, Equatable, Sendable {
    struct Payee: Codable, Equatable, Identifiable, Sendable {
        let id: String
        let name: String
        /// The category of the payee's latest categorized transaction.
        let categoryID: String?
    }

    struct Category: Codable, Equatable, Identifiable, Sendable {
        let id: String
        let name: String
    }

    let currencyCode: String
    let defaultAccountID: String?
    /// Most useful first: favorites, then the payees used most lately.
    let payees: [Payee]
    let incomeCategories: [Category]

    /// Ignores Hide decimal places, so every typed digit shows.
    var currency: BudgetCurrency { .catalog(code: currencyCode) }
}
