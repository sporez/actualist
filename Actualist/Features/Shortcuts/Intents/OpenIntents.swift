import AppIntents
import Foundation

protocol ActualistForegroundIntent: AppIntent {}

/// Open actions bring the app forward before `perform()`, like the
/// `openAppWhenRun = true` they replaced. With `.dynamic`, Siri on iOS 27.1
/// ran them without foregrounding the app, so the route never showed.
extension ActualistForegroundIntent {
    nonisolated static var supportedModes: IntentModes { .foreground(.immediate) }
}

struct OpenBudgetIntent: ActualistForegroundIntent {
    static let title: LocalizedStringResource = "Open Budget"
    static let description = IntentDescription(
        "Opens the Budget tab.",
        categoryName: "Budget"
    )

    @Dependency
    var session: ShortcutsBudgetSession

    func perform() async throws -> some IntentResult {
        try await session.enqueueRoute(.tab(.budget))
        return .result()
    }
}

struct OpenAccountsIntent: ActualistForegroundIntent {
    static let title: LocalizedStringResource = "Open Accounts"
    static let description = IntentDescription(
        "Opens the Accounts tab.",
        categoryName: "Accounts"
    )

    @Dependency
    var session: ShortcutsBudgetSession

    func perform() async throws -> some IntentResult {
        try await session.enqueueRoute(.tab(.accounts))
        return .result()
    }
}

struct OpenSpendingIntent: ActualistForegroundIntent {
    static let title: LocalizedStringResource = "Open Spending"
    static let description = IntentDescription(
        "Opens the Spending tab.",
        categoryName: "Transactions"
    )

    @Dependency
    var session: ShortcutsBudgetSession

    func perform() async throws -> some IntentResult {
        try await session.enqueueRoute(.tab(.spending))
        return .result()
    }
}

struct OpenReportsIntent: ActualistForegroundIntent {
    static let title: LocalizedStringResource = "Open Reports"
    static let description = IntentDescription(
        "Opens the Reports tab.",
        categoryName: "Reports"
    )

    @Dependency
    var session: ShortcutsBudgetSession

    func perform() async throws -> some IntentResult {
        try await session.enqueueRoute(.tab(.reports))
        return .result()
    }
}

struct OpenAccountIntent: ActualistForegroundIntent {
    static let title: LocalizedStringResource = "Open Account"
    static let description = IntentDescription(
        "Opens one account in Actualist.",
        categoryName: "Accounts"
    )
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    @Parameter(title: "Account")
    var account: AccountEntity

    @Dependency
    var session: ShortcutsBudgetSession

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$account)")
    }

    func perform() async throws -> some IntentResult {
        let prepared = try await session.prepare()
        try await session.enqueueRoute(.account(id: account.id), in: prepared)
        return .result()
    }
}

struct OpenCategoryIntent: ActualistForegroundIntent {
    static let title: LocalizedStringResource = "Open Category"
    static let description = IntentDescription(
        "Opens one category's month details.",
        categoryName: "Budget"
    )
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    @Parameter(title: "Category")
    var category: CategoryEntity

    @Parameter(title: "Month")
    var month: BudgetMonthEntity?

    @Dependency
    var session: ShortcutsBudgetSession

    static var parameterSummary: some ParameterSummary {
        Summary("Open \(\.$category)") {
            \.$month
        }
    }

    func perform() async throws -> some IntentResult {
        let prepared = try await session.prepare()
        let loaded = try await prepared.loadedMonth(preferred: month?.id)
        try await session.enqueueRoute(.category(id: category.id, month: loaded.selectedMonth), in: prepared)
        return .result()
    }
}

struct OpenUncategorizedIntent: ActualistForegroundIntent {
    static let title: LocalizedStringResource = "Open Uncategorized"
    static let description = IntentDescription(
        "Opens uncategorized transactions for a month.",
        categoryName: "Budget"
    )
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    @Parameter(title: "Month")
    var month: BudgetMonthEntity?

    @Dependency
    var session: ShortcutsBudgetSession

    static var parameterSummary: some ParameterSummary {
        Summary("Open Uncategorized") {
            \.$month
        }
    }

    func perform() async throws -> some IntentResult {
        let prepared = try await session.prepare()
        let loaded = try await prepared.loadedMonth(preferred: month?.id)
        try await session.enqueueRoute(.uncategorized(month: loaded.selectedMonth), in: prepared)
        return .result()
    }
}

struct OpenNewTransactionIntent: ActualistForegroundIntent {
    static let title: LocalizedStringResource = "Open New Transaction"
    static let description = IntentDescription(
        "Opens a new transaction with any details you provide filled in. Nothing is saved until you save it.",
        categoryName: "Transactions"
    )
    static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }

    @Parameter(title: "Account")
    var account: AccountEntity?

    @Parameter(title: "Amount")
    var amount: IntentCurrencyAmount?

    @Parameter(title: "Payee")
    var payee: PayeeEntity?

    @Parameter(title: "Payee Name")
    var payeeName: String?

    @Parameter(title: "Category")
    var category: CategoryEntity?

    @Parameter(title: "Notes")
    var notes: String?

    @Parameter(title: "Direction", default: ShortcutTransactionDirectionAppEnum.spend)
    var direction: ShortcutTransactionDirectionAppEnum

    @Dependency
    var session: ShortcutsBudgetSession

    static var parameterSummary: some ParameterSummary {
        Summary("Open New Transaction") {
            \.$account
            \.$amount
            \.$payee
            \.$payeeName
            \.$category
            \.$notes
            \.$direction
        }
    }

    func perform() async throws -> some IntentResult {
        let prepared = try await session.prepare()
        try await session.enqueueRoute(
            .newTransaction(
                ShortcutEditorPrefill(
                    accountID: account?.id,
                    amountMinorUnits: try amount.map { try ShortcutMoney.minorUnits(from: $0, currency: prepared.currency) },
                    payeeID: payee?.id,
                    payeeName: payeeName ?? payee?.name,
                    categoryID: category?.id,
                    categoryName: category?.name,
                    notes: notes,
                    direction: direction.commandDirection == .inflow ? .inflow : .spend
                )
            ), in: prepared
        )
        return .result()
    }
}
