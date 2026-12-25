import Foundation

struct WatchStateBuilder {
    private let fileID: String?
    private let currency: BudgetCurrency

    static func make(
        snapshot: WidgetSnapshot?, fileID: String? = nil, source: WatchBudgetSource?, appearance: ActualistAppearance,
        now: Date = Date()
    ) -> WatchBudgetState {
        let theme = SystemThemePair.seeded(from: appearance.option(for: .dark)).dark
        guard let snapshot, let overview = snapshot.overview, let summary = overview.displayedSummary else {
            return WatchBudgetState(sentAt: now, theme: theme, budget: nil)
        }
        let builder = WatchStateBuilder(fileID: fileID, currency: source?.currency ?? .catalog(code: snapshot.currencyCode ?? ""))
        let budget = builder.budget(snapshot: snapshot, source: source, overview: overview, summary: summary, now: now)
        return WatchBudgetState(sentAt: snapshot.updatedAt, theme: theme, budget: budget)
    }

    private func amount(_ value: WidgetMoney) -> WatchAmount {
        WatchAmount(text: value.formatted, compact: currency.compactFormatted(value.minorUnits), tone: value.tone)
    }

    private func budget(
        snapshot: WidgetSnapshot, source: WatchBudgetSource?, overview: WidgetMonthOverviewSnapshot,
        summary: WidgetSummaryMetric, now: Date
    ) -> WatchBudget {
        let progress = WidgetMonthProgress(
            spent: overview.spent.minorUnits, budgeted: overview.budgeted.minorUnits,
            income: overview.income.minorUnits, now: now, calendar: WidgetMonthID.gregorianCalendar()
        )
        let budgeted = progress?.base == .budgeted
        return WatchBudget(
            id: snapshot.budgetID, fileID: fileID, name: snapshot.budgetName, month: snapshot.month,
            usesSampleValues: snapshot.privacyEnabled,
            overview: WatchOverview(
                headlineTitle: summary.kind.title, headline: amount(summary.amount), spent: amount(overview.spent),
                budgeted: amount(overview.budgeted), income: amount(overview.income),
                spentFraction: progress?.spending.share, baseTitle: budgeted ? "Budgeted" : "Income",
                base: amount(budgeted ? overview.budgeted : overview.income),
                overspentCount: snapshot.attention?.overspentCategoryIDs.count ?? 0,
                uncategorizedCount: snapshot.attention?.uncategorizedCount ?? 0
            ),
            spending: source.flatMap { trend($0, snapshot: snapshot, spent: overview.spent.minorUnits) },
            categoryGroups: categoryGroups(snapshot.categories),
            accounts: accounts(snapshot.accounts ?? [], orderedIDs: source?.accountIDs ?? []),
            netWorth: snapshot.netWorth.map { report in
                WatchNetWorth(
                    balance: amount(report.balance), change: amount(
                        WidgetMoney(minorUnits: report.change.minorUnits, formatted: report.changeText)
                    ),
                    period: report.period, points: report.points.map {
                        currency.displayUnits(fromMinorUnits: $0.amount.minorUnits)
                    }
                )
            },
            transactions: (snapshot.recentTransactions ?? []).map {
                WatchTransaction(
                    id: $0.id, payee: $0.payee, day: $0.date, amount: $0.amount.map(amount),
                    accountName: $0.accountName, categoryName: $0.categoryName
                )
            },
            entry: snapshot.privacyEnabled ? nil : source?.entry
        )
    }

    private func categoryGroups(_ categories: [WidgetCategorySnapshot]) -> [WatchCategoryGroup] {
        var order: [(id: String, name: String)] = []
        var groups = [String: [WatchCategory]]()
        for row in categories where !row.isHidden {
            guard let spending = row.spending else { continue }
            let id = row.groupID ?? row.group
            if groups[id] == nil {
                order.append((id, row.group))
            }
            groups[id, default: []].append(WatchCategory(
                id: row.id, name: row.displayName,
                available: WatchAmount(
                    text: row.formattedAvailable, compact: currency.compactFormatted(row.availableMinorUnits),
                    tone: row.balanceTone
                ),
                spent: amount(spending.spent), total: amount(spending.total), spentFraction: spending.share?.share
            ))
        }
        return order.map { WatchCategoryGroup(id: $0.id, name: $0.name, categories: groups[$0.id] ?? []) }
    }

    private func accounts(_ rows: [WidgetAccountSnapshot], orderedIDs: [String]) -> [WatchAccount] {
        let rank = Dictionary(uniqueKeysWithValues: orderedIDs.enumerated().map { ($1, $0) })
        return rows.filter { !$0.isClosed }.map {
            WatchAccount(
                id: $0.id, name: $0.name, isOffBudget: $0.offBudget,
                balance: $0.balance.map(amount)
            )
        }.sorted {
            if $0.isOffBudget != $1.isOffBudget { return !$0.isOffBudget }
            return rank[$0.id, default: .max] < rank[$1.id, default: .max]
        }
    }

    private func trend(_ source: WatchBudgetSource, snapshot: WidgetSnapshot, spent: Int) -> WatchSpendingTrend? {
        func money(_ value: Int) -> WatchAmount {
            WatchAmount(text: currency.formatted(value), compact: currency.compactFormatted(value), tone: AmountTone(signOf: value))
        }
        func running(_ days: [Int], month: String, target: Int? = nil) throws -> [Int] {
            var totals = [Int]()
            for (index, value) in days.enumerated() {
                let day = snapshot.privacyEnabled
                    ? PrivacyDisplay.amount(nil, seed: "watch-\(month)-\(index)", currency: currency)
                    : value
                totals.append(try BudgetTemplateEngine.checkedAdd(totals.last ?? 0, day))
            }
            guard snapshot.privacyEnabled, let target, let end = totals.last, end > 0 else { return totals }
            return totals.map { Int((Double($0) / Double(end) * Double(target)).rounded()) }
        }
        guard let current = try? running(source.spending.thisMonth, month: snapshot.month, target: spent),
              let previous = try? running(source.spending.lastMonth, month: YearMonth.shiftedID(snapshot.month, by: -1)),
              let total = current.last else { return nil }
        let comparison = previous.prefix(current.count).last ?? 0
        let delta = total.subtractingReportingOverflow(comparison)
        let today = total.subtractingReportingOverflow(current.dropLast().last ?? 0)
        guard !delta.overflow, delta.partialValue != Int.min, !today.overflow else { return nil }
        return WatchSpendingTrend(
            thisMonth: current.map(currency.displayUnits(fromMinorUnits:)),
            lastMonth: previous.map(currency.displayUnits(fromMinorUnits:)),
            total: money(total), today: money(today.partialValue),
            difference: previous.contains(where: { $0 != 0 }) ? money(abs(delta.partialValue)) : nil,
            isBelowLastMonth: total < comparison
        )
    }
}
