import Foundation

struct LoadedSchedules: Hashable, Sendable {
    let budgetID: String
    let schedules: [ScheduleSummary]
    let detailsByID: [String: ScheduleDetail]
    let defaultUpcomingLength: String
    /// Whether this budget's schema can accept schedule authoring (creating
    /// schedules and converting future transactions). Computed by the read
    /// path from the same column requirements the write path enforces, so the
    /// authoring entries can be gated before the user fills a form that cannot
    /// be saved. Unknown/unfinished loads default to true and rely on the
    /// write path's tester-voiced failure as the backstop.
    var supportsAuthoring: Bool = true

    static func empty(budgetID: String) -> LoadedSchedules {
        LoadedSchedules(
            budgetID: budgetID,
            schedules: [],
            detailsByID: [:],
            defaultUpcomingLength: "7",
            supportsAuthoring: false
        )
    }

    func detail(id: String) -> ScheduleDetail? {
        detailsByID[id]
    }
}

enum ScheduleStatus: String, CaseIterable, Hashable, Sendable {
    case completed
    case paid
    case due
    case upcoming
    case missed
    case scheduled

    /// Actual's "Post transaction" menu is offered for every non-completed schedule.
    /// Paid stays refused here: its occurrence already has a transaction, and the
    /// refusal is what keeps a double tap or a peer's post from duplicating it.
    var allowsManualPosting: Bool {
        switch self {
        case .due, .upcoming, .missed, .scheduled: true
        case .completed, .paid: false
        }
    }

    static func resolve(
        nextDate: String,
        completed: Bool,
        hasMatchingTransaction: Bool,
        today: String,
        upcomingLength: String,
        calendar: Calendar = .actualScheduleGregorian
    ) -> ScheduleStatus {
        if completed { return .completed }
        if hasMatchingTransaction { return .paid }
        if nextDate == today { return .due }
        if nextDate < today { return .missed }
        guard let todayDate = ActualScheduleRecurrence.date(from: today, calendar: calendar),
              let nextDateValue = ActualScheduleRecurrence.date(from: nextDate, calendar: calendar),
              let end = calendar.date(
                  byAdding: .day,
                  value: ScheduleUpcomingLength.days(for: upcomingLength, today: today, calendar: calendar),
                  to: todayDate
              ) else {
            return .scheduled
        }
        return nextDateValue <= end ? .upcoming : .scheduled
    }
}

enum ScheduleAmount: Hashable, Sendable {
    case exact(Int)
    case approximate(Int)
    case range(lower: Int, upper: Int, postingAmount: Int)
    case unavailable

    var postingAmount: Int? {
        switch self {
        case .exact(let amount), .approximate(let amount): amount
        case .range(_, _, let amount): amount
        case .unavailable: nil
        }
    }
}

enum ScheduleDateRule: Hashable, Sendable {
    case oneTime(dayID: String, operation: String)
    case recurring(ActualScheduleRecurrence, operation: String)
    case unavailable

    var recurrence: ActualScheduleRecurrence? {
        guard case .recurring(let recurrence, _) = self else { return nil }
        return recurrence
    }
}

enum ScheduleOccurrenceMatchingMode: Hashable, Sendable {
    case exact
    case approximate
}

enum ScheduleReferenceAvailability: String, Hashable, Sendable {
    case available
    case closed
    case missing
}

struct ScheduleAccountReference: Hashable, Sendable {
    let id: String?
    let name: String?
    let availability: ScheduleReferenceAvailability
}

struct SchedulePayeeReference: Hashable, Sendable {
    let id: String?
    /// The stored name, which posting rules read.
    let name: String?
    /// The name Actual shows (`PayeeDisplayName.resolve`), nil when it lists none.
    let displayName: String?
    let isMissing: Bool

    /// The payee id a posted transaction may carry. A missing payee (no mapping
    /// row, or a mapping whose payee is gone) posts with no payee, like Actual's
    /// null `schedule._payee`, never the unresolved mapping id.
    var postingPayeeID: String? { isMissing ? nil : id }
}

enum ScheduleUnsupportedReason: Hashable, Sendable {
    case missingRule
    case malformedConditions
    case malformedActions
    case missingDate
    case unsupportedDate
    case missingAmount
    case unsupportedAmount
    case unsupportedActions
    case corruptRuleLinkage
    case missingNextDate
    case ambiguousNextDate

    var message: String {
        switch self {
        case .missingRule: "The linked rule is missing."
        case .malformedConditions, .malformedActions: "Actualist cannot read this schedule's rule."
        case .missingDate, .unsupportedDate: "This schedule uses date options Actualist cannot read."
        case .missingAmount, .unsupportedAmount: "This schedule uses amount options Actualist cannot read."
        case .unsupportedActions: "Uses schedule actions Actualist cannot edit."
        case .corruptRuleLinkage: "The linked rule does not match this schedule."
        case .missingNextDate, .ambiguousNextDate: "The next date is not available."
        }
    }
}

struct ScheduleMutationCapabilities: Hashable, Sendable {
    let canRead: Bool
    let canEditMetadata: Bool
    let canEditAccount: Bool
    let canEditPayee: Bool
    let canEditAmount: Bool
    let canEditDate: Bool
    let canSkip: Bool
    let canComplete: Bool
    let canDelete: Bool
    let canPost: Bool

    var canEdit: Bool {
        canEditMetadata || canEditAccount || canEditPayee || canEditAmount || canEditDate
    }

}

struct ScheduleOccurrenceIdentity: Hashable, Sendable {
    let scheduleID: String
    let nextDateRowID: String?
    let effectiveNextDate: String?
    let localNextDateTimestamp: String?
    let baseNextDateTimestamp: String?
}

struct ScheduleSummary: Identifiable, Hashable, Sendable {
    let id: String
    let name: String?
    let amount: ScheduleAmount
    let account: ScheduleAccountReference
    let payee: SchedulePayeeReference
    let effectiveNextDate: String?
    let status: ScheduleStatus
    let postsTransaction: Bool
    let sortOrder: Double?
    let unsupportedReasons: [ScheduleUnsupportedReason]

    var displayName: String {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "Unnamed schedule" : trimmed
    }

    var isSupported: Bool { unsupportedReasons.isEmpty }
}

struct ScheduleDetail: Identifiable, Hashable, Sendable {
    let id: String
    let ruleID: String?
    let name: String?
    let amount: ScheduleAmount
    let dateRule: ScheduleDateRule
    let account: ScheduleAccountReference
    let payee: SchedulePayeeReference
    let effectiveNextDate: String?
    let status: ScheduleStatus
    let completed: Bool
    let postsTransaction: Bool
    let customUpcomingLength: String?
    let sortOrder: Double?
    let rawConditionsJSON: String?
    let rawActionsJSON: String?
    let capabilities: ScheduleMutationCapabilities
    let unsupportedReasons: [ScheduleUnsupportedReason]
    let occurrenceIdentity: ScheduleOccurrenceIdentity

    var summary: ScheduleSummary {
        ScheduleSummary(
            id: id,
            name: name,
            amount: amount,
            account: account,
            payee: payee,
            effectiveNextDate: effectiveNextDate,
            status: status,
            postsTransaction: postsTransaction,
            sortOrder: sortOrder,
            unsupportedReasons: unsupportedReasons
        )
    }
}
