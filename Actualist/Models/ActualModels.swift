import Foundation

struct ActualBudget: Codable, Identifiable, Hashable, Sendable {
    let budgetID: String?
    let cloudFileId: String?
    let groupId: String?
    let name: String
    let state: String?

    var id: String {
        syncID
    }

    var syncID: String {
        groupId ?? cloudFileId ?? budgetID ?? name
    }

    enum CodingKeys: String, CodingKey {
        case budgetID = "id"
        case cloudFileId, groupId, name, state
    }
}

struct ActualAccount: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let offbudget: Bool
    let closed: Bool
    let bankSyncLinked: Bool
    let bankSyncStatus: String?
    let accountGroupId: String?

    init(
        id: String,
        name: String,
        offbudget: Bool,
        closed: Bool,
        bankSyncLinked: Bool = false,
        bankSyncStatus: String? = nil,
        accountGroupId: String? = nil
    ) {
        self.id = id
        self.name = name
        self.offbudget = offbudget
        self.closed = closed
        self.bankSyncLinked = bankSyncLinked
        self.bankSyncStatus = bankSyncStatus
        self.accountGroupId = accountGroupId
    }

    var bankSyncState: ActualBankSyncState? {
        guard bankSyncLinked else {
            return nil
        }

        return ActualBankSyncState(durableStatus: bankSyncStatus)
    }
}

enum ActualBankSyncState: Hashable, Sendable {
    case healthy
    case pending
    case failed

    /// The state of a linked account's stored status.
    init(durableStatus: String?) {
        switch durableStatus {
        case "pending", "sync-requested":
            self = .pending
        case nil, "ok":
            self = .healthy
        default:
            // Unknown durable statuses are failures too.
            self = .failed
        }
    }
}

struct ActualAccountGroup: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let sortOrder: Double
}

struct AccountDisplay: Identifiable, Hashable, Sendable {
    let account: ActualAccount
    let balance: Int?
    let hasUserNote: Bool

    init(account: ActualAccount, balance: Int?, hasUserNote: Bool = false) {
        self.account = account
        self.balance = balance
        self.hasUserNote = hasUserNote
    }

    var id: String { account.id }
}

struct BudgetMonth: Codable, Hashable, Sendable {
    let month: String
    let incomeAvailable: Int
    let lastMonthOverspent: Int
    let forNextMonth: Int
    let totalBudgeted: Int
    let toBudget: Int
    let fromLastMonth: Int
    let totalIncome: Int
    let totalSpent: Int
    let totalBalance: Int
    let categoryGroups: [BudgetMonthCategoryGroup]
    let trackingSummary: TrackingBudgetSummary?
    let hasUserNote: Bool

    init(
        month: String,
        incomeAvailable: Int,
        lastMonthOverspent: Int,
        forNextMonth: Int,
        totalBudgeted: Int,
        toBudget: Int,
        fromLastMonth: Int,
        totalIncome: Int,
        totalSpent: Int,
        totalBalance: Int,
        categoryGroups: [BudgetMonthCategoryGroup],
        hasUserNote: Bool = false,
        trackingSummary: TrackingBudgetSummary? = nil
    ) {
        self.month = month
        self.incomeAvailable = incomeAvailable
        self.lastMonthOverspent = lastMonthOverspent
        self.forNextMonth = forNextMonth
        self.totalBudgeted = totalBudgeted
        self.toBudget = toBudget
        self.fromLastMonth = fromLastMonth
        self.totalIncome = totalIncome
        self.totalSpent = totalSpent
        self.totalBalance = totalBalance
        self.categoryGroups = categoryGroups
        self.hasUserNote = hasUserNote
        self.trackingSummary = trackingSummary
    }

    enum CodingKeys: String, CodingKey {
        case month, incomeAvailable, lastMonthOverspent, forNextMonth
        case totalBudgeted, toBudget, fromLastMonth, totalIncome, totalSpent
        case totalBalance, categoryGroups, hasUserNote, trackingSummary
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        month = try container.decode(String.self, forKey: .month)
        incomeAvailable = try container.decode(Int.self, forKey: .incomeAvailable)
        lastMonthOverspent = try container.decode(Int.self, forKey: .lastMonthOverspent)
        forNextMonth = try container.decode(Int.self, forKey: .forNextMonth)
        totalBudgeted = try container.decode(Int.self, forKey: .totalBudgeted)
        toBudget = try container.decode(Int.self, forKey: .toBudget)
        fromLastMonth = try container.decode(Int.self, forKey: .fromLastMonth)
        totalIncome = try container.decode(Int.self, forKey: .totalIncome)
        totalSpent = try container.decode(Int.self, forKey: .totalSpent)
        totalBalance = try container.decode(Int.self, forKey: .totalBalance)
        categoryGroups = try container.decode([BudgetMonthCategoryGroup].self, forKey: .categoryGroups)
        trackingSummary = try container.decodeIfPresent(TrackingBudgetSummary.self, forKey: .trackingSummary)
        hasUserNote = try container.decodeIfPresent(Bool.self, forKey: .hasUserNote) ?? false
    }
}

struct BudgetMonthAlert: Codable, Hashable, Sendable {
    let kind: String
    let severity: String
    let title: String
    let amount: Int?
    let count: Int?
    let actionTitle: String?
}

struct BudgetMonthCategoryGroup: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let isIncome: Bool
    let hidden: Bool?
    let budgeted: Int
    let spent: Int
    let balance: Int
    let categories: [BudgetMonthCategory]
    let hasUserNote: Bool

    enum CodingKeys: String, CodingKey {
        case id, name, hidden, budgeted, spent, balance, categories, hasUserNote
        case isIncome = "is_income"
    }

    init(
        id: String,
        name: String,
        isIncome: Bool,
        hidden: Bool?,
        budgeted: Int,
        spent: Int,
        balance: Int,
        categories: [BudgetMonthCategory],
        hasUserNote: Bool = false
    ) {
        self.id = id
        self.name = name
        self.isIncome = isIncome
        self.hidden = hidden
        self.budgeted = budgeted
        self.spent = spent
        self.balance = balance
        self.categories = categories
        self.hasUserNote = hasUserNote
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        isIncome = try container.decode(Bool.self, forKey: .isIncome)
        hidden = try container.decodeIfPresent(Bool.self, forKey: .hidden)
        budgeted = try container.decodeIfPresent(Int.self, forKey: .budgeted) ?? 0
        spent = try container.decodeIfPresent(Int.self, forKey: .spent) ?? 0
        balance = try container.decodeIfPresent(Int.self, forKey: .balance) ?? 0
        categories = try container.decodeIfPresent([BudgetMonthCategory].self, forKey: .categories) ?? []
        hasUserNote = try container.decodeIfPresent(Bool.self, forKey: .hasUserNote) ?? false
    }
}

struct BudgetMonthCategory: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let isIncome: Bool
    let hidden: Bool?
    let groupID: String
    let budgeted: Int
    let spent: Int
    let balance: Int
    let carryover: Bool
    let hasTemplateDefinition: Bool
    let hasUserNote: Bool
    /// The goal Apply Templates stored for this month, nil when none is.
    let goal: BudgetCategoryGoal?

    enum CodingKeys: String, CodingKey {
        case id, name, hidden, budgeted, spent, balance, carryover, hasTemplateDefinition, hasUserNote, goal
        case isIncome = "is_income"
        case groupID = "group_id"
    }

    init(
        id: String,
        name: String,
        isIncome: Bool,
        hidden: Bool?,
        groupID: String,
        budgeted: Int,
        spent: Int,
        balance: Int,
        carryover: Bool,
        hasTemplateDefinition: Bool = false,
        hasUserNote: Bool = false,
        goal: BudgetCategoryGoal? = nil
    ) {
        self.id = id
        self.name = name
        self.isIncome = isIncome
        self.hidden = hidden
        self.groupID = groupID
        self.budgeted = budgeted
        self.spent = spent
        self.balance = balance
        self.carryover = carryover
        self.hasTemplateDefinition = hasTemplateDefinition
        self.hasUserNote = hasUserNote
        self.goal = goal
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        isIncome = try container.decode(Bool.self, forKey: .isIncome)
        hidden = try container.decodeIfPresent(Bool.self, forKey: .hidden)
        groupID = try container.decode(String.self, forKey: .groupID)
        budgeted = try container.decodeIfPresent(Int.self, forKey: .budgeted) ?? 0
        spent = try container.decodeIfPresent(Int.self, forKey: .spent) ?? 0
        balance = try container.decodeIfPresent(Int.self, forKey: .balance) ?? 0
        carryover = try container.decodeIfPresent(Bool.self, forKey: .carryover) ?? false
        hasTemplateDefinition = try container.decodeIfPresent(Bool.self, forKey: .hasTemplateDefinition) ?? false
        hasUserNote = try container.decodeIfPresent(Bool.self, forKey: .hasUserNote) ?? false
        goal = try container.decodeIfPresent(BudgetCategoryGoal.self, forKey: .goal)
    }
}

/// A budget row's stored `goal` and `long_goal` cells for one month, as Apply
/// Templates wrote them. Nil is an empty cell. Actual's cleanup stores
/// `long_goal = 0`, which compares like a template goal.
struct BudgetGoalCells: Codable, Hashable, Sendable {
    var goal: Int?
    var longGoal: Int?

    static let empty = BudgetGoalCells(goal: nil, longGoal: nil)

    var categoryGoal: BudgetCategoryGoal? {
        goal.map { BudgetCategoryGoal(amount: $0, isLongGoal: longGoal == 1) }
    }
}

/// The goal a budget row is compared with, from Actual's `goal-<id>` and
/// `long-goal-<id>` sheet cells. A long goal (`long_goal == 1`) is compared
/// with the balance; any other goal with this month's budgeted amount.
struct BudgetCategoryGoal: Codable, Hashable, Sendable {
    let amount: Int
    let isLongGoal: Bool
}

struct ActualPayee: Identifiable, Hashable, Sendable {
    let id: String?
    let name: String
    let category: String?
    let transferAccount: String?
}

struct ActualCategory: Identifiable, Hashable, Sendable {
    let id: String?
    let name: String
    let isIncome: Bool?
    let hidden: Bool?
    let groupID: String?
}

extension Sequence where Element == ActualCategory {
    /// Display names keyed by category id; rows without an id have no entry.
    var namesByID: [String: String] {
        Dictionary(uniqueKeysWithValues: compactMap { category in
            category.id.map { ($0, category.name) }
        })
    }
}

struct ActualTransaction: Identifiable, Hashable, Sendable {
    let id: String?
    let account: String
    let date: String
    let amount: Int?
    let payee: String?
    let payeeName: String?
    let importedPayee: String?
    let category: String?
    let notes: String?
    let cleared: Bool?
    let reconciled: Bool
    let subtransactions: [ActualTransaction]
    let isParent: Bool
    let isChild: Bool
    let parentID: String?
    let schedule: String?
    let error: SplitTransactionError?
    /// A split line's stored `sort_order`; local reads leave it nil on other rows.
    let sortOrder: Double?
    /// The other side of a linked transfer. A row can name a transfer payee without one.
    let transferID: String?

    init(
        id: String?,
        account: String,
        date: String,
        amount: Int?,
        payee: String?,
        payeeName: String?,
        importedPayee: String?,
        category: String?,
        notes: String?,
        cleared: Bool?,
        reconciled: Bool = false,
        subtransactions: [ActualTransaction] = [],
        isParent: Bool = false,
        isChild: Bool = false,
        parentID: String? = nil,
        schedule: String? = nil,
        error: SplitTransactionError? = nil,
        sortOrder: Double? = nil,
        transferID: String? = nil
    ) {
        self.id = id
        self.account = account
        self.date = date
        self.amount = amount
        self.payee = payee
        self.payeeName = payeeName
        self.importedPayee = importedPayee
        self.category = category
        self.notes = notes
        self.cleared = cleared
        self.reconciled = reconciled
        self.subtransactions = subtransactions
        self.isParent = isParent
        self.isChild = isChild
        self.parentID = parentID
        self.schedule = schedule
        self.error = error
        self.sortOrder = sortOrder
        self.transferID = transferID
    }
}
