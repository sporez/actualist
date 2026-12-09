import Foundation
import Testing
@testable import Actualist

/// Replays the BudgetAmountText oracle contract: each case's headline amount becomes a loaded budget month
/// in the case's number format and Hide decimal places setting, and the production month header
/// (`BudgetGridPresentation.Month.summary`) is compared with the label and amount text Actual's mobile
/// budget header printed. `scripts/budget-amount-text-parity/README.md` lists what is compared.
@MainActor
enum BudgetAmountTextOracleReplay {
    static let domain = "BudgetAmountText"
    static let fileName = "budget-amount-text-contract.json"

    static func expected(_ entry: [String: Any]) throws -> OracleValue {
        let input = try OracleJSON.object(entry["input"], "input")
        return try comparisonValue(
            label: OracleJSON.string(entry, "label"), amountText: OracleJSON.string(entry, "amountText"),
            entry: entry, input: input
        )
    }

    static func replay(entry: [String: Any]) throws -> OracleValue {
        let input = try OracleJSON.object(entry["input"], "input")
        let monthID = try OracleJSON.string(entry, "month")
        let currentMonth = try OracleJSON.string(entry, "currentMonth")
        let isTracking = try OracleJSON.string(input, "budgetType") == "tracking"
        let amount = OracleJSON.int(isTracking ? input["amount"] : input["toBudget"]) ?? 0
        let currency = BudgetCurrency.catalog(
            code: input["currencyCode"] as? String ?? "",
            hideFraction: input["hideFraction"] as? Bool ?? false,
            numberFormat: ActualNumberFormat(preference: try OracleJSON.string(input, "numberFormat"))
        )
        let month = BudgetMonth(
            month: monthID, incomeAvailable: 0, lastMonthOverspent: 0, forNextMonth: 0, totalBudgeted: 0,
            toBudget: isTracking ? 0 : amount, fromLastMonth: 0, totalIncome: 0, totalSpent: 0, totalBalance: 0,
            categoryGroups: [],
            trackingSummary: isTracking
                ? TrackingBudgetSummary(
                    budgetedIncome: 0, budgetedExpenses: 0, receivedIncome: 0, expenseActivity: 0,
                    plannedSavings: amount, actualSavings: amount
                )
                : nil
        )
        let loaded = LoadedBudgetMonth(
            availableMonths: [monthID], selectedMonth: monthID, month: month, alerts: [],
            currency: currency, isTrackingBudget: isTracking
        )
        let grid = BudgetGridPresentation(
            visibleMonths: [monthID], snapshots: [monthID: loaded], privacyEnabled: false, showHidden: false,
            showTotalAssigned: false, includeCarryover: false, currentMonth: currentMonth
        )
        let summary = grid.months[0].summary
        if !isTracking, amount != 0 {
            let compact = BudgetMonthSummaryPresentation.alerts(
                from: [], month: month, showTotalAssigned: false, includeCarryoverInOverspent: false, currency: currency
            ).first { $0.kind == .toBudget }
            #expect(compact?.valueText == summary.text)
        }
        return try comparisonValue(label: summary.title, amountText: summary.text, entry: entry, input: input)
    }

    private static func comparisonValue(
        label: String, amountText: String, entry: [String: Any], input: [String: Any]
    ) throws -> OracleValue {
        var fields: [String: OracleValue] = [:]
        if try OracleJSON.string(entry, "label") != "Projected savings" {
            fields["label"] = .string(label)
        }
        // Currency affixes are native in Actualist. The oracle compares the numeric text.
        fields["amountText"] = .string(input["currencyCode"] == nil
            ? amountText
            : amountText.filter { "0123456789-.,’\u{202F}".contains($0) })
        return .object(fields)
    }
}
