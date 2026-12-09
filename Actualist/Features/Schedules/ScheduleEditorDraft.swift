import Foundation

enum ScheduleEditorAmountMode: String, CaseIterable, Identifiable, Sendable {
    case exact
    case approximate
    case range

    var id: String { rawValue }
    var title: String {
        switch self {
        case .exact: "Exact"
        case .approximate: "About"
        case .range: "Range"
        }
    }
}

/// The direction of a schedule amount. The field holds positive digits and the
/// draft applies this sign when it builds a command, so the decimal pad needs no
/// minus key.
enum ScheduleEditorAmountSign: String, CaseIterable, Identifiable, Sendable {
    case spend = "Spend"
    case deposit = "Deposit"

    var id: String { rawValue }

    var toggled: ScheduleEditorAmountSign { self == .spend ? .deposit : .spend }

    fileprivate func apply(to magnitude: Int) -> Int {
        self == .spend ? -magnitude : magnitude
    }
}

enum ScheduleEditorDateMode: String, CaseIterable, Identifiable, Sendable {
    case oneTime
    case recurring

    var id: String { rawValue }
    var title: String { self == .oneTime ? "One time" : "Repeating" }
}

enum ScheduleEditorEndingMode: Int, CaseIterable, Identifiable, Sendable {
    case never
    case afterOccurrences
    case onDate

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .never: "Never"
        case .afterOccurrences: "After occurrences"
        case .onDate: "On date"
        }
    }
}

struct ScheduleEditorAccountChoice: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
}

struct ScheduleEditorPayeeChoice: Identifiable, Hashable, Sendable {
    /// Canonical payee ID; Actual creates its self-mapping with this same ID.
    let id: String
    let title: String
    let isTransfer: Bool
}

struct ScheduleEditorChoices: Hashable, Sendable {
    let accounts: [ScheduleEditorAccountChoice]
    let payees: [ScheduleEditorPayeeChoice]

    var payeePickerItems: [PayeePickerItem] {
        payees.map { PayeePickerItem(id: $0.id, title: $0.title, isTransfer: $0.isTransfer) }
    }

    func payeeTitle(for payeeID: String?) -> String {
        guard let payeeID else { return "No payee" }
        return payees.first { $0.id == payeeID }?.title ?? "Current payee (unavailable)"
    }

    static func project(
        _ options: TransactionEditorOptions,
        privacyEnabled: Bool = false
    ) -> ScheduleEditorChoices {
        let accounts = options.accounts
            .filter { !$0.closed }
            .map { account in
                ScheduleEditorAccountChoice(
                    id: account.id,
                    title: privacyEnabled
                        ? PrivacyDisplay.sampleName(for: .account, id: account.id)
                        : account.name
                )
            }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        let payeeNames = TransactionEditorPayeeOptions(accounts: options.accounts, payees: options.payees)
        let payees = options.payees.compactMap { payee -> ScheduleEditorPayeeChoice? in
            guard let id = payee.id, !id.isEmpty else { return nil }
            let rawTitle = payeeNames.displayName(for: payee).trimmingCharacters(in: .whitespacesAndNewlines)
            let title = privacyEnabled
                ? Self.sampleTitle(forPayee: payee, id: id)
                : rawTitle
            guard !title.isEmpty else { return nil }
            return ScheduleEditorPayeeChoice(id: id, title: title, isTransfer: payee.transferAccount != nil)
        }
        .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        return ScheduleEditorChoices(accounts: accounts, payees: payees)
    }

    /// A transfer payee shows its account's name, so it reads as that account.
    private static func sampleTitle(forPayee payee: ActualPayee, id: String) -> String {
        if let accountID = payee.transferAccount {
            return PrivacyDisplay.sampleName(for: .account, id: accountID)
        }
        return PrivacyDisplay.sampleName(for: .payee, id: id)
    }
}

private struct ScheduleEditorOriginalValues: Hashable, Sendable {
    let name: String?
    let accountID: String?
    let payeeID: String?
    let amount: ScheduleAmountDraft?
    let dateRule: ScheduleDateRule
    let postsTransaction: Bool
    let upcomingLength: String?
}

struct ScheduleEditorDraft: Hashable, Sendable {
    private var originalValues: ScheduleEditorOriginalValues? = nil
    var name: String
    var accountID: String?
    var payeeID: String?
    var payeeWasChanged = false
    var amountWasUnsupported = false
    var dateRuleWasUnsupported = false
    var amountMode: ScheduleEditorAmountMode = .exact
    /// New schedules default to Spend; an existing schedule shows its stored sign.
    var amountSign: ScheduleEditorAmountSign = .spend
    var amountText = ""
    var rangeEndText = ""
    var dateMode: ScheduleEditorDateMode = .oneTime
    var oneTimeDayID: String
    var recurrenceStartDayID: String
    var operation = "is"
    var frequency: ActualScheduleFrequency = .monthly
    var intervalText = "1"
    var patterns: [ActualSchedulePattern] = []
    var skipWeekend = false
    var weekendAdjustment: ActualScheduleWeekendAdjustment = .after
    /// The single source of ending state. The count and day below are only the
    /// inputs of their own mode and are reset whenever the mode is left.
    private(set) var endingMode: ScheduleEditorEndingMode = .never
    var endingCountText = Self.defaultEndingCountText
    var endingDayID: String
    var postsTransaction = false
    var upcomingLength: String?

    var accountWasChanged = false
    var amountWasChanged = false
    var amountInputWasEdited = false
    var rangeEndInputWasEdited = false
    var dateWasChanged = false
    var nameWasChanged = false
    var postingWasChanged = false
    var upcomingWasChanged = false

    init(todayDayID: String) {
        name = ""
        accountID = nil
        payeeID = nil
        oneTimeDayID = todayDayID
        recurrenceStartDayID = todayDayID
        endingDayID = todayDayID
    }

    init(
        review: ScheduleMutationReview,
        detail: ScheduleDetail,
        currency: BudgetCurrency
    ) {
        let projection = ScheduleRuleProjection.read(
            scheduleID: review.scheduleID,
            conditionsJSON: review.rule.conditionsJSON,
            actionsJSON: review.rule.actionsJSON
        )
        name = review.schedule.name ?? ""
        accountID = projection.accountID
        // This is display-only. An untouched legacy alias remains `.unchanged`.
        payeeID = detail.payee.id
        switch projection.amount {
        case .exact(let value):
            amountMode = .exact
            amountSign = value < 0 ? .spend : .deposit
            amountText = BudgetMoneyInputFormat.editText(minorUnits: abs(value), currency: currency)
        case .approximate(let value):
            amountMode = .approximate
            amountSign = value < 0 ? .spend : .deposit
            amountText = BudgetMoneyInputFormat.editText(minorUnits: abs(value), currency: currency)
        case .range(let lower, let upper, _):
            amountMode = .range
            if upper <= 0 && lower < 0 {
                amountSign = .spend
                amountText = BudgetMoneyInputFormat.editText(minorUnits: -upper, currency: currency)
                rangeEndText = BudgetMoneyInputFormat.editText(minorUnits: -lower, currency: currency)
            } else if lower >= 0 {
                amountSign = .deposit
                amountText = BudgetMoneyInputFormat.editText(minorUnits: lower, currency: currency)
                rangeEndText = BudgetMoneyInputFormat.editText(minorUnits: upper, currency: currency)
            } else {
                // A range that crosses zero has no single Spend or Deposit sign.
                // It stays unchanged until the user enters a new amount.
                amountWasUnsupported = true
            }
        case .unavailable:
            amountWasUnsupported = true
            amountText = ""
        }
        postsTransaction = review.schedule.postsTransaction
        upcomingLength = review.schedule.customUpcomingLength
        switch projection.dateRule {
        case .oneTime(let dayID, let operation):
            dateMode = .oneTime
            oneTimeDayID = dayID
            recurrenceStartDayID = dayID
            self.operation = operation
            endingDayID = dayID
        case .recurring(let recurrence, let operation):
            self.operation = operation
            oneTimeDayID = recurrence.startDayID
            recurrenceStartDayID = recurrence.startDayID
            endingDayID = recurrence.startDayID
            load(recurrence)
        case .unavailable:
            dateRuleWasUnsupported = true
            dateMode = .oneTime
            oneTimeDayID = detail.effectiveNextDate ?? ""
            recurrenceStartDayID = oneTimeDayID
            endingDayID = oneTimeDayID
        }
        originalValues = ScheduleEditorOriginalValues(
            name: Self.normalizedName(review.schedule.name),
            accountID: projection.accountID,
            payeeID: detail.payee.id,
            amount: Self.amountDraft(projection.amount),
            dateRule: projection.dateRule,
            postsTransaction: review.schedule.postsTransaction,
            upcomingLength: review.schedule.customUpcomingLength
        )
    }

    /// Fills the date fields from a stored recurrence.
    mutating func load(_ recurrence: ActualScheduleRecurrence) {
        dateMode = .recurring
        oneTimeDayID = recurrence.startDayID
        recurrenceStartDayID = recurrence.startDayID
        frequency = recurrence.frequencyValue
        intervalText = String(recurrence.interval)
        patterns = recurrence.patterns
        if frequency != .monthly && !patterns.isEmpty {
            // The admitted recurrence contract only gives pattern semantics
            // to monthly schedules; daily/weekly/yearly calculators ignore them.
            dateRuleWasUnsupported = true
        }
        skipWeekend = recurrence.skipWeekend
        weekendAdjustment = recurrence.weekendAdjustment
        endingDayID = recurrence.startDayID
        switch recurrence.ending {
        case .never:
            break
        case .afterOccurrences(let count):
            endingMode = .afterOccurrences
            endingCountText = String(count)
        case .onDate(let dayID):
            endingMode = .onDate
            endingDayID = dayID
        }
    }

    mutating func setRecurrenceStart(_ date: Date) {
        recurrenceStartDayID = Self.dayID(from: date)
        dateWasChanged = true
    }

    mutating func selectFrequency(_ value: ActualScheduleFrequency) {
        frequency = value
        if value != .monthly { patterns = [] }
        dateWasChanged = true
    }

    mutating func setIntervalText(_ value: String) {
        intervalText = value
        dateWasChanged = true
    }

    mutating func setSkipWeekend(_ value: Bool) {
        skipWeekend = value
        dateWasChanged = true
    }

    mutating func setWeekendAdjustment(_ value: ActualScheduleWeekendAdjustment) {
        weekendAdjustment = value
        dateWasChanged = true
    }

    mutating func setEndingCountText(_ value: String) {
        endingCountText = value
        dateWasChanged = true
    }

    mutating func setEndingDay(_ date: Date) {
        endingDayID = Self.dayID(from: date)
        dateWasChanged = true
    }

    func amountDraft(currency: BudgetCurrency) -> ScheduleAmountDraft? {
        guard let typed = Self.minorUnits(amountText, currency: currency) else { return nil }
        let first = abs(typed)
        switch amountMode {
        case .exact: return .exact(amountSign.apply(to: first))
        case .approximate: return .approximate(amountSign.apply(to: first))
        case .range:
            guard let typedEnd = Self.minorUnits(rangeEndText, currency: currency),
                  first <= abs(typedEnd) else {
                return nil
            }
            let second = abs(typedEnd)
            // Spend flips the order so the stored lower bound stays the smaller number.
            return amountSign == .spend
                ? .range(lower: -second, upper: -first)
                : .range(lower: first, upper: second)
        }
    }

    func dateRule() -> ScheduleDateRule? {
        let operation = operation == "isapprox" ? "isapprox" : "is"
        switch dateMode {
        case .oneTime:
            guard ActualScheduleRecurrence.date(from: oneTimeDayID) != nil else { return nil }
            return .oneTime(dayID: oneTimeDayID, operation: operation)
        case .recurring:
            guard let interval = Int(intervalText), interval > 0,
                  let ending = resolvedEnding(),
                  let recurrence = try? ActualScheduleRecurrence(
                    startDayID: recurrenceStartDayID,
                    frequency: frequency,
                    interval: interval,
                    patterns: patterns,
                    skipWeekend: skipWeekend,
                    weekendAdjustment: weekendAdjustment,
                    ending: ending
                  ) else { return nil }
            return .recurring(recurrence, operation: operation)
        }
    }

    static let defaultEndingCountText = "12"
    static let endingCountValidationMessage = "Enter a number of occurrences greater than zero."

    /// Nil when the selected ending's input is invalid (a non-positive or
    /// non-numeric count).
    func resolvedEnding() -> ActualScheduleEnding? {
        switch endingMode {
        case .never: return .never
        case .afterOccurrences:
            guard let count = Int(endingCountText.trimmingCharacters(in: .whitespaces)), count > 0 else {
                return nil
            }
            return .afterOccurrences(count)
        case .onDate: return .onDate(endingDayID)
        }
    }

    var hasInvalidEndingCount: Bool {
        dateMode == .recurring && endingMode == .afterOccurrences && resolvedEnding() == nil
    }

    /// Leaving a mode discards its input so a later return starts from the
    /// defaults instead of resurrecting a stale count or date.
    mutating func selectEndingMode(_ mode: ScheduleEditorEndingMode) {
        guard mode != endingMode else { return }
        endingCountText = Self.defaultEndingCountText
        endingDayID = recurrenceStartDayID
        endingMode = mode
        dateWasChanged = true
    }

    var hasUnsupportedDatePatterns: Bool {
        dateRuleWasUnsupported || (dateMode == .recurring && frequency != .monthly && !patterns.isEmpty)
    }

    mutating func addMonthlyDayPattern() {
        guard let date = ActualScheduleRecurrence.date(from: recurrenceStartDayID) else { return }
        let day = Calendar.actualScheduleGregorian.component(.day, from: date)
        patterns.append(.dayOfMonth(day))
        markPatternsChanged()
    }

    mutating func addMonthlyWeekdayPattern() {
        let calendar = Calendar.actualScheduleGregorian
        guard let date = ActualScheduleRecurrence.date(from: recurrenceStartDayID) else { return }
        let weekday = calendar.component(.weekday, from: date)
        let dayOfMonth = calendar.component(.day, from: date)
        let weekdays: [ActualScheduleWeekday] = [
            .sunday, .monday, .tuesday, .wednesday, .thursday, .friday, .saturday
        ]
        guard let selectedDay = weekdays.first(where: { $0.calendarWeekday == weekday }) else { return }
        let ordinal = calendar.date(byAdding: .day, value: 7, to: date).map {
            calendar.component(.month, from: $0) == calendar.component(.month, from: date)
        } == true ? (dayOfMonth + 6) / 7 : -1
        patterns.append(.weekday(selectedDay, ordinal: ordinal))
        markPatternsChanged()
    }

    mutating func replacePattern(at index: Int, with pattern: ActualSchedulePattern) {
        guard patterns.indices.contains(index) else { return }
        patterns[index] = pattern
        markPatternsChanged()
    }

    mutating func removePattern(at index: Int) {
        guard patterns.indices.contains(index) else { return }
        patterns.remove(at: index)
        markPatternsChanged()
    }

    private mutating func markPatternsChanged() {
        dateWasChanged = true
    }

    func createDefinition(currency: BudgetCurrency) -> ScheduleDefinitionDraft? {
        guard let accountID, !accountID.isEmpty,
              let amount = amountDraft(currency: currency),
              let dateRule = dateRule() else { return nil }
        return ScheduleDefinitionDraft(
            accountID: accountID,
            payeeMappingID: payeeID,
            amount: amount,
            dateRule: dateRule
        )
    }

    func editFields(
        currency: BudgetCurrency
    ) -> ScheduleEditFields? {
        var fields = ScheduleEditFields()
        if nameWasChanged && (originalValues == nil || Self.normalizedName(name) != originalValues?.name) {
            fields.name = .set(name)
        }
        if accountWasChanged && (originalValues == nil || accountID != originalValues?.accountID) {
            fields.accountID = .set(accountID)
        }
        if payeeWasChanged && (originalValues == nil || payeeID != originalValues?.payeeID) {
            fields.payeeMappingID = .set(payeeID)
        }
        if amountWasChanged {
            guard let amount = amountDraft(currency: currency) else { return nil }
            if amount != originalValues?.amount || originalValues == nil {
                fields.amount = .set(amount)
            }
        }
        if dateWasChanged {
            guard let dateRule = dateRule() else { return nil }
            if dateRule != originalValues?.dateRule || originalValues == nil {
                fields.dateRule = .set(dateRule)
            }
        }
        if postingWasChanged
            && (originalValues == nil || postsTransaction != originalValues?.postsTransaction) {
            fields.postsTransaction = postsTransaction
        }
        if upcomingWasChanged
            && (originalValues == nil || upcomingLength != originalValues?.upcomingLength) {
            fields.customUpcomingLength = .set(upcomingLength)
        }
        return fields
    }

    func canSave(
        isCreate: Bool,
        capabilities: ScheduleMutationCapabilities,
        currency: BudgetCurrency
    ) -> Bool {
        if isCreate { return createDefinition(currency: currency) != nil }
        guard let fields = editFields(currency: currency), !fields.isEmpty else { return false }
        if fields.accountID != .unchanged && !capabilities.canEditAccount { return false }
        if fields.accountID != .unchanged && accountID == nil { return false }
        if fields.payeeMappingID != .unchanged && !capabilities.canEditPayee { return false }
        if fields.amount != .unchanged && !capabilities.canEditAmount { return false }
        if fields.dateRule != .unchanged && !capabilities.canEditDate { return false }
        if fields.dateRule != .unchanged && hasUnsupportedDatePatterns { return false }
        if (fields.name != .unchanged || fields.postsTransaction != nil
            || fields.customUpcomingLength != .unchanged) && !capabilities.canEditMetadata {
            return false
        }
        return true
    }

    func validationMessage(
        isCreate: Bool,
        capabilities: ScheduleMutationCapabilities,
        currency: BudgetCurrency
    ) -> String {
        if isCreate {
            guard accountID != nil else { return "Choose an open account." }
            guard amountDraft(currency: currency) != nil else {
                return amountMode == .range ? "Enter a valid amount range." : "Enter a valid amount."
            }
            if hasInvalidEndingCount { return Self.endingCountValidationMessage }
            guard dateRule() != nil else { return "Choose a valid schedule date and recurrence." }
            return "Check the schedule details and try again."
        }
        guard let fields = editFields(currency: currency) else {
            if amountWasChanged { return amountMode == .range ? "Enter a valid amount range." : "Enter a valid amount." }
            if dateWasChanged {
                return hasInvalidEndingCount
                    ? Self.endingCountValidationMessage
                    : "Choose a valid schedule date and recurrence."
            }
            return "Make a supported change before saving."
        }
        if fields.accountID != .unchanged && !capabilities.canEditAccount { return "Actualist cannot change the schedule’s account." }
        if fields.payeeMappingID != .unchanged && !capabilities.canEditPayee { return "Actualist cannot change the schedule’s payee." }
        if fields.amount != .unchanged && !capabilities.canEditAmount { return "Actualist cannot change the schedule’s amount." }
        if fields.dateRule != .unchanged && !capabilities.canEditDate { return "Actualist cannot change the schedule’s date." }
        if fields.dateRule != .unchanged && hasUnsupportedDatePatterns {
            return "Actualist cannot edit this repeat pattern. It will stay as it is."
        }
        if (fields.name != .unchanged || fields.postsTransaction != nil
            || fields.customUpcomingLength != .unchanged) && !capabilities.canEditMetadata {
            return "Actualist cannot change these schedule details."
        }
        return "Make a supported change before saving."
    }

    static func dayID(from date: Date, timeZone: TimeZone = .autoupdatingCurrent) -> String {
        ActualDateOnly.dayID(from: date, timeZone: timeZone)
    }

    /// An unparseable day ID reads as now, which hides the failure.
    static func date(from dayID: String, timeZone: TimeZone = .autoupdatingCurrent) -> Date {
        ActualDateOnly.lenientDate(
            fromDayID: dayID,
            calendar: ActualDateOnly.calendar(timeZone: timeZone),
            hour: 12,
            ignoringNonNumericParts: true
        ) ?? Date()
    }

    private static func minorUnits(_ text: String, currency: BudgetCurrency) -> Int? {
        try? BudgetMoneyInputFormat.minorUnits(text, currency: currency).get()
    }

    private static func normalizedName(_ name: String?) -> String? {
        guard let value = name?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }

    private static func amountDraft(_ amount: ScheduleAmount) -> ScheduleAmountDraft? {
        switch amount {
        case .exact(let value): .exact(value)
        case .approximate(let value): .approximate(value)
        case .range(let lower, let upper, _): .range(lower: lower, upper: upper)
        case .unavailable: nil
        }
    }
}
