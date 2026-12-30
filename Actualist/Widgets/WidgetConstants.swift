import Foundation

enum WidgetAppGroup {
    static let identifier = AppInstallationIdentity.current.appGroupIdentifier
}

enum WidgetKind {
    static let accountBalances = "AccountBalancesWidget"
    static let needsAttention = "NeedsAttentionWidget"
    static let monthOverview = "MonthOverviewWidget"
    static let recentTransactions = "RecentTransactionsWidget"
    static let netWorth = "NetWorthWidget"
    static let quickActions = "QuickActionsWidget"
    static let categoryBalance = "CategoryBalanceWidget"
}
