import Foundation

/// Actual 26.12.0's schedule templates (loot-core budget/schedule-template.ts):
/// one category's budget from a 60-month forecast of its schedules and rows.
/// `TemplateScheduleInputSQL` reads the inputs.
struct TemplateScheduleForecast: Equatable, Sendable {
    enum DateRule: Equatable, Sendable {
        case once(String)
        case repeating(ActualScheduleRecurrence)
    }

    /// What a template's schedule stores, before the template's adjustment.
    struct Schedule: Equatable, Sendable {
        let id: String
        let amount: Double
        let date: DateRule
        let storedNextDate: String?
        let completed: Bool
    }

    /// A live on-budget row in the category, or linked to one of its schedules.
    struct Posting: Equatable, Sendable {
        let dayID: String
        let amount: Int
        let scheduleID: String?
        let isInCategory: Bool
    }

    struct Budget: Equatable, Sendable {
        let amount: Int
        /// Each template's monthly share, in the order the templates were given.
        let shares: [Int]
    }

    private static let forecastMonths = 60
    /// Months either side of a range searched for the occurrence nearest a
    /// linked payment, and how far back the rows have to be read.
    static let linkedSearchMonths = 25

    /// Keyed by `BudgetTemplateEntry.scheduleLookupKey`.
    let schedules: [String: Schedule]
    var postings: [Posting] = []
    let today: String
    var isTracking = false

    /// `balance` is what the category carried in plus what earlier templates
    /// of the same priority already budgeted.
    func budget(
        for entries: [BudgetTemplateEntry],
        monthValue: Int,
        balance: Int,
        isIncome: Bool
    ) throws -> Budget {
        let window = try Window(monthValue: monthValue, sign: isIncome ? 1 : -1)
        let targets = try entries.enumerated().map { position, entry in
            try target(entry, position: position, window: window)
        }
        // A tracking budget carries nothing forward, so every schedule is
        // budgeted in full in the month it is due.
        let full = targets.filter {
            (isTracking || $0.full) && $0.monthsUntil >= 0 && !$0.schedule.completed
        }
        let smooth = isTracking ? [] : targets.filter { !$0.full || $0.schedule.completed }

        var shares = Array(repeating: 0, count: entries.count)
        var fullAmount = 0
        for target in full {
            let due = target.monthsUntil == 0 ? target.dueAmount : 0
            shares[target.position] = due
            fullAmount = try BudgetTemplateEngine.checkedAdd(fullAmount, due)
        }
        guard !smooth.isEmpty else { return Budget(amount: fullAmount, shares: shares) }

        let occurrences = try occurrenceLists(smooth + full, window: window)
        let outflow = try monthlyOutflow(smooth: smooth, full: full, occurrences: occurrences, window: window)
        let rates = try smooth.reduce(0.0) { try $0 + monthlyRate($1) }
        let steadyRate = max(0, try BudgetTemplateEngine.actualRound(rates.rounded(.up)))
        let solved = try Self.solve(balance: balance, outflow: outflow, steadyRate: steadyRate)

        // Past-due and completed schedules have no rate going forward, so they
        // only take a share when nothing else is left to.
        let upcoming = smooth.filter { $0.monthsUntil >= 0 && !$0.schedule.completed }
        let split = upcoming.isEmpty ? smooth : upcoming
        let weights = try split.map(monthlyRate)
        let totalWeight = weights.reduce(0, +)
        // A catch-up above the steady rate goes to the schedules that are behind.
        let catchUp = Double(solved.contribution) - totalWeight
        let catchUpMonths = solved.catchUpEnd + 1
        let catchUpEndDay = try Self.firstDay(window.monthValue, shiftedBy: catchUpMonths)
        let shortfalls = try split.enumerated().map { index, target -> Double in
            guard catchUp > 0 else { return 0 }
            let due = try Self.dates(target.schedule.date, from: window.start, to: catchUpEndDay).count
            return max(0, Double(due) * Double(target.perOccurrence) - weights[index] * Double(catchUpMonths))
        }
        let totalShortfall = shortfalls.reduce(0, +)
        for (index, target) in split.enumerated() {
            let share: Double
            if totalShortfall > 0 {
                share = weights[index] + catchUp * shortfalls[index] / totalShortfall
            } else if totalWeight == 0 {
                share = Double(solved.contribution) / Double(split.count)
            } else {
                share = weights[index] / totalWeight * Double(solved.contribution)
            }
            shares[target.position] = try BudgetTemplateEngine.checkedAdd(
                shares[target.position], try BudgetTemplateEngine.actualRound(share)
            )
        }
        return Budget(amount: try BudgetTemplateEngine.checkedAdd(fullAmount, solved.contribution), shares: shares)
    }

    // MARK: - Targets

    private struct Window {
        let monthValue: Int
        let sign: Int
        let start: String
        let monthEnd: String
        let end: String

        init(monthValue: Int, sign: Int) throws {
            self.monthValue = monthValue
            self.sign = sign
            start = try TemplateScheduleForecast.firstDay(monthValue)
            monthEnd = try TemplateScheduleForecast.firstDay(monthValue, shiftedBy: 1)
            end = try TemplateScheduleForecast.firstDay(monthValue, shiftedBy: TemplateScheduleForecast.forecastMonths)
        }
    }

    private struct Target {
        let position: Int
        let schedule: Schedule
        let full: Bool
        /// Signed so that money the category needs is positive.
        let perOccurrence: Int
        let nextDate: String
        let monthsUntil: Int
        /// One occurrence, or every occurrence through the next one's month.
        let dueAmount: Int
    }

    private func target(_ entry: BudgetTemplateEntry, position: Int, window: Window) throws -> Target {
        guard let key = entry.scheduleLookupKey, let schedule = schedules[key] else {
            throw entry.missingScheduleError
        }
        var amount = schedule.amount
        if let adjustment = entry.adjustment, let adjustmentType = entry.adjustmentType {
            switch adjustmentType {
            case "percent":
                amount = (1 + adjustment / 100) * amount
            case "fixed":
                let delta = Double(try BudgetTemplateEngine().amountToMinorUnits(adjustment))
                amount += (amount < 0 ? -1 : 1) * delta
            default:
                break
            }
        }
        let rounded = try BudgetTemplateEngine.actualRound(amount)
        let perOccurrence = try BudgetTemplateEngine.checkedMultiply(window.sign, rounded)

        let nextDate: String
        switch schedule.date {
        case .once(let day):
            nextDate = day
        case .repeating(let recurrence):
            // An ended recurrence falls back to its last occurrence.
            guard let next = try recurrence.nextOccurrence(onOrAfter: window.start)
                ?? recurrence.lastOccurrence() else {
                throw LocalFirstError.unsupportedTemplate("schedule")
            }
            nextDate = next
        }
        let monthsUntil = try BudgetTemplateCalendar.monthDistance(
            from: window.monthValue, to: try Self.month(of: nextDate)
        )
        var dueAmount = perOccurrence
        if !schedule.completed, monthsUntil >= 0, case .repeating(let recurrence) = schedule.date {
            let count = try Self.occurrenceCount(
                recurrence,
                from: window.start,
                before: try Self.firstDay(window.monthValue, shiftedBy: monthsUntil + 1)
            )
            dueAmount = try BudgetTemplateEngine.checkedMultiply(perOccurrence, count)
        }
        return Target(
            position: position,
            schedule: schedule,
            full: entry.full ?? false,
            perOccurrence: perOccurrence,
            nextDate: nextDate,
            monthsUntil: monthsUntil,
            dueAmount: dueAmount
        )
    }

    /// What the schedule costs a month in the long run. Monthly and yearly ones
    /// count occurrences over twelve intervals of whole months.
    private func monthlyRate(_ target: Target) throws -> Double {
        guard case .repeating(let recurrence) = target.schedule.date, !target.schedule.completed else {
            return 0
        }
        let amount = Double(target.perOccurrence)
        let interval = Double(recurrence.interval)
        switch recurrence.frequencyValue {
        case .daily:
            return amount * 365.25 / 12 / interval
        case .weekly:
            return amount * 365.25 / 7 / 12 / interval
        case .monthly, .yearly:
            let months = try BudgetTemplateEngine.checkedMultiply(12, recurrence.interval)
            let from = try BudgetTemplateCalendar.shiftedMonth(try Self.month(of: target.nextDate), by: 1)
            let count = try Self.dates(
                target.schedule.date,
                from: try Self.firstDay(from),
                to: try Self.firstDay(from, shiftedBy: months)
            ).count
            return amount * Double(count) / Double(months)
        }
    }

    // MARK: - Outflow

    /// Each schedule's dates over every range the forecast asks for, by ID.
    private func occurrenceLists(_ targets: [Target], window: Window) throws -> [String: [String]] {
        let earliestMonth = min(window.monthValue, try Self.month(of: today))
        let start = try Self.firstDay(earliestMonth, shiftedBy: -Self.linkedSearchMonths)
        var lists: [String: [String]] = [:]
        for target in targets where lists[target.schedule.id] == nil {
            lists[target.schedule.id] = try Self.dates(target.schedule.date, from: start, to: window.end)
        }
        return lists
    }

    private func monthlyOutflow(
        smooth: [Target],
        full: [Target],
        occurrences: [String: [String]],
        window: Window
    ) throws -> [Int] {
        var outflow = Array(repeating: 0, count: Self.forecastMonths)
        func add(_ amount: Int, to index: Int) throws {
            guard outflow.indices.contains(index) else { return }
            outflow[index] = try BudgetTemplateEngine.checkedAdd(outflow[index], amount)
        }
        func dates(_ target: Target, from start: String, to end: String) -> [String] {
            (occurrences[target.schedule.id] ?? []).filter { $0 >= start && $0 < end }
        }

        let currentMonthStart = try Self.firstDay(try Self.month(of: today))
        let isBudgetingAhead = window.start > currentMonthStart

        // A completed schedule's dates count only up to its stored next date, or
        // its last payment in this category when that is later.
        var cutoffs: [String: String] = [:]
        for target in smooth where target.schedule.completed {
            let paid = postings
                .filter { $0.isInCategory && $0.scheduleID == target.schedule.id }
                .map(\.dayID)
                .max()
            cutoffs[target.schedule.id] = max(target.schedule.storedNextDate ?? "", paid ?? "")
        }
        func withinCutoff(_ target: Target, _ dates: [String]) -> [String] {
            guard let cutoff = cutoffs[target.schedule.id] else { return dates }
            return dates.filter { $0 <= cutoff }
        }

        let reserved = smooth + full
        let reservedIDs = Set(reserved.map(\.schedule.id))
        let searchStart = try Self.firstDay(window.monthValue, shiftedBy: -Self.linkedSearchMonths)
        let linkedAnywhereBefore = postings.filter {
            $0.scheduleID.map(reservedIDs.contains) == true && $0.dayID >= searchStart && $0.dayID < window.start
        }
        let linkedBefore = linkedAnywhereBefore.filter(\.isInCategory)

        guard let tomorrow = ActualDateOnly.shiftedDayID(today, byDays: 1) else {
            throw LocalFirstError.unsupportedTemplate("schedule")
        }
        let postedEnd = min(tomorrow, window.monthEnd)
        let posted = isBudgetingAhead ? [] : postings.filter {
            $0.isInCategory && $0.dayID >= window.start && $0.dayID < postedEnd
        }

        // Budgeting ahead, the carried-over balance still holds money for what
        // is due between now and the budget month and has not left this
        // category: everything from the stored next date on, and anything
        // before it that was paid from somewhere else.
        if isBudgetingAhead {
            for target in reserved {
                let paidAnywhere = try settled(
                    target, by: linkedAnywhereBefore, from: currentMonthStart, to: window.start, occurrences: occurrences
                )
                let settledHere = try settled(
                    target, by: linkedBefore, from: currentMonthStart, to: window.start, occurrences: occurrences
                )
                let pending = withinCutoff(target, dates(target, from: currentMonthStart, to: window.start)).filter { day in
                    guard !settledHere.contains(day) else { return false }
                    return target.schedule.storedNextDate.map { day >= $0 } == true || paidAnywhere.contains(day)
                }
                try add(try BudgetTemplateEngine.checkedMultiply(pending.count, target.perOccurrence), to: 0)
            }
        }

        var dueByToday = 0
        for target in smooth {
            let settledEarly = try settled(
                target, by: linkedBefore, from: window.start, to: window.monthEnd, occurrences: occurrences
            )
            let paidThisMonth = try settled(
                target, by: posted, from: window.start, to: window.monthEnd, occurrences: occurrences
            ).subtracting(settledEarly).count
            var indexInBudgetMonth = 0
            for day in withinCutoff(target, dates(target, from: window.start, to: window.end))
            where !settledEarly.contains(day) {
                let index = try BudgetTemplateCalendar.monthDistance(
                    from: window.monthValue, to: try Self.month(of: day)
                )
                // This month's occurrences have elapsed when due by today, or
                // when a payment already posted covers them.
                let isElapsed = !isBudgetingAhead && index == 0
                    && (day < postedEnd || indexInBudgetMonth < paidThisMonth)
                if index == 0 { indexInBudgetMonth += 1 }
                if isElapsed {
                    dueByToday = try BudgetTemplateEngine.checkedAdd(dueByToday, target.perOccurrence)
                } else {
                    try add(target.perOccurrence, to: index)
                }
            }
        }

        // The elapsed part of the month needs whichever is larger: what was due
        // or what was spent. Full schedules are paid from their own amount.
        if !isBudgetingAhead {
            let fullIDs = Set(full.map(\.schedule.id))
            var spent = 0
            for posting in posted where posting.scheduleID.map(fullIDs.contains) != true {
                spent = try BudgetTemplateEngine.checkedAdd(
                    spent, try BudgetTemplateEngine.checkedMultiply(window.sign, posting.amount)
                )
            }
            try add(max(dueByToday, spent), to: 0)
        }

        let unlinkedStart = isBudgetingAhead ? window.start : tomorrow
        for posting in postings
        where posting.isInCategory && posting.scheduleID == nil
            && posting.dayID >= unlinkedStart && posting.dayID < window.end {
            let index = try BudgetTemplateCalendar.monthDistance(
                from: window.monthValue, to: try Self.month(of: posting.dayID)
            )
            try add(try BudgetTemplateEngine.checkedMultiply(window.sign, posting.amount), to: index)
        }
        return outflow
    }

    /// The occurrences in `[start, end)` that linked payments settle: each
    /// payment settles its schedule's nearest one, the later one on a tie.
    private func settled(
        _ target: Target,
        by payments: [Posting],
        from start: String,
        to end: String,
        occurrences: [String: [String]]
    ) throws -> Set<String> {
        let linked = payments.filter { $0.scheduleID == target.schedule.id }
        guard !linked.isEmpty else { return [] }
        let searchStart = try Self.firstDay(try Self.month(of: start), shiftedBy: -Self.linkedSearchMonths)
        let searchEnd = try Self.firstDay(try Self.month(of: end), shiftedBy: Self.linkedSearchMonths)
        let nearby = (occurrences[target.schedule.id] ?? []).filter { $0 >= searchStart && $0 < searchEnd }
        var result: Set<String> = []
        for payment in linked {
            let later = nearby.first { $0 >= payment.dayID }
            let earlier = nearby.last { $0 < payment.dayID }
            let nearest: String?
            if let earlier, let later,
               let before = ActualDateOnly.dayDistance(from: earlier, to: payment.dayID),
               let after = ActualDateOnly.dayDistance(from: payment.dayID, to: later) {
                nearest = before < after ? earlier : later
            } else {
                nearest = later ?? earlier
            }
            if let nearest, nearest >= start, nearest < end {
                result.insert(nearest)
            }
        }
        return result
    }

    // MARK: - Solving

    /// The smallest monthly contribution that keeps the forecast balance from
    /// going negative: using up a surplus, or a constant catch-up through a
    /// month whose bills reach the steady rate and the steady rate after it.
    private static func solve(
        balance: Int,
        outflow: [Int],
        steadyRate: Int
    ) throws -> (contribution: Int, catchUpEnd: Int) {
        var total = 0
        var cumulative: [Int] = []
        var ahead: [Int] = []
        for (index, amount) in outflow.enumerated() {
            total = try BudgetTemplateEngine.checkedAdd(total, amount)
            cumulative.append(total)
            let steady = try BudgetTemplateEngine.checkedMultiply(steadyRate, index + 1)
            ahead.append(try BudgetTemplateEngine.checkedSubtract(total, steady))
        }
        let required = max(0, ahead.max() ?? 0)
        let surplus = try BudgetTemplateEngine.checkedSubtract(balance, required)
        var best: (contribution: Int, catchUpEnd: Int)?
        if surplus > 0 {
            best = (max(0, try BudgetTemplateEngine.checkedSubtract(steadyRate, surplus)), 0)
        }

        // What the steady rate needs left over at the end of each month.
        var neededAfter = Array(repeating: 0, count: outflow.count)
        var laterAhead: Int?
        for index in outflow.indices.reversed() {
            if let laterAhead {
                neededAfter[index] = max(0, try BudgetTemplateEngine.checkedSubtract(laterAhead, ahead[index]))
            }
            laterAhead = max(laterAhead ?? ahead[index], ahead[index])
        }

        var fallback: (contribution: Int, catchUpEnd: Int)?
        var coversSoFar = 0
        for index in outflow.indices {
            let shortBy = try BudgetTemplateEngine.checkedSubtract(cumulative[index], balance)
            coversSoFar = max(coversSoFar, ceilingQuotient(shortBy, index + 1))
            let contribution = max(
                coversSoFar,
                ceilingQuotient(try BudgetTemplateEngine.checkedAdd(shortBy, neededAfter[index]), index + 1)
            )
            if outflow[index] >= steadyRate {
                if best.map({ contribution < $0.contribution }) ?? true { best = (contribution, index) }
            } else if fallback.map({ contribution < $0.contribution }) ?? true {
                fallback = (contribution, index)
            }
        }
        return best ?? fallback ?? (0, 0)
    }

    private static func ceilingQuotient(_ value: Int, _ divisor: Int) -> Int {
        value / divisor + (value % divisor > 0 ? 1 : 0)
    }

    // MARK: - Dates

    private static func firstDay(_ monthValue: Int, shiftedBy offset: Int = 0) throws -> String {
        "\(YearMonth.id(packed: try BudgetTemplateCalendar.shiftedMonth(monthValue, by: offset)))-01"
    }

    private static func month(of dayID: String) throws -> Int {
        try BudgetTemplateCalendar.parseMonth(String(dayID.prefix(7)))
    }

    /// Actual's `getOccurrencesBetween`: the dates in `[start, end)` after any
    /// weekend move, which can bring in one from just outside the range.
    private static func dates(_ rule: DateRule, from start: String, to end: String) throws -> [String] {
        guard case .repeating(let recurrence) = rule else {
            if case .once(let day) = rule, day >= start, day < end { return [day] }
            return []
        }
        guard let paddedStart = ActualDateOnly.shiftedDayID(start, byDays: -3),
              let paddedEnd = ActualDateOnly.shiftedDayID(end, byDays: 3) else {
            throw LocalFirstError.unsupportedTemplate("schedule")
        }
        var result: [String] = []
        var natural = try recurrence.nextOccurrence(onOrAfter: paddedStart, applyWeekendAdjustment: false)
        while let day = natural, day < paddedEnd {
            let shown = try displayed(day, recurrence)
            if shown >= start, shown < end { result.append(shown) }
            natural = try ActualDateOnly.shiftedDayID(day, byDays: 1).flatMap {
                try recurrence.nextOccurrence(onOrAfter: $0, applyWeekendAdjustment: false)
            }
        }
        return result
    }

    /// Occurrences from `start` whose shown date is before `end`.
    private static func occurrenceCount(
        _ recurrence: ActualScheduleRecurrence,
        from start: String,
        before end: String
    ) throws -> Int {
        func natural(onOrAfter day: String) throws -> String? {
            try recurrence.nextOccurrence(onOrAfter: day, applyWeekendAdjustment: false)
                ?? recurrence.lastOccurrence(applyWeekendAdjustment: false)
        }
        var count = 0
        var current = try natural(onOrAfter: start)
        while let day = current, try displayed(day, recurrence) < end {
            count += 1
            guard let following = ActualDateOnly.shiftedDayID(day, byDays: 1) else { break }
            let next = try natural(onOrAfter: following)
            // An ended recurrence keeps answering with its last occurrence.
            current = next == day ? nil : next
        }
        return count
    }

    private static func displayed(_ dayID: String, _ recurrence: ActualScheduleRecurrence) throws -> String {
        guard let date = ActualScheduleRecurrence.date(from: dayID) else {
            throw LocalFirstError.unsupportedTemplate("schedule")
        }
        return ActualScheduleRecurrence.dayID(from: try recurrence.skippedWeekend(date))
    }
}
