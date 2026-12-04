import Foundation
import Testing
@testable import Actualist

struct ScheduleOccurrencePlannerTests {
    private static let today = "2026-09-30"
    private static let past = "2026-09-29"
    private static let future = "2026-10-01"

    struct Row: Sendable, CustomTestStringConvertible {
        let name: String
        let postsTransaction: Bool
        let isRecurring: Bool
        let nextDate: String
        let status: ScheduleStatus
        var accountAvailable = true
        let expected: ScheduleAdvancementAction

        var testDescription: String { name }
    }

    nonisolated static let rows: [Row] = [
        Row(name: "due posts", postsTransaction: true, isRecurring: false, nextDate: today, status: .due, expected: .postScheduledDate),
        Row(name: "missed posts", postsTransaction: true, isRecurring: true, nextDate: past, status: .missed, expected: .postScheduledDate),
        Row(name: "upcoming does not post", postsTransaction: true, isRecurring: true, nextDate: future, status: .upcoming, expected: .stop),
        Row(name: "scheduled does not post", postsTransaction: true, isRecurring: false, nextDate: future, status: .scheduled, expected: .stop),
        Row(name: "completed does not post", postsTransaction: true, isRecurring: false, nextDate: past, status: .completed, expected: .stop),
        Row(name: "paid today stops", postsTransaction: true, isRecurring: true, nextDate: today, status: .paid, expected: .stop),
        Row(name: "paid recurring past date advances", postsTransaction: true, isRecurring: true, nextDate: past, status: .paid, expected: .advanceRecurring),
        Row(name: "paid recurring future date advances", postsTransaction: true, isRecurring: true, nextDate: future, status: .paid, expected: .advanceRecurring),
        Row(name: "paid one-time past date completes", postsTransaction: true, isRecurring: false, nextDate: past, status: .paid, expected: .completeOneTime),
        Row(name: "paid one-time today stops", postsTransaction: true, isRecurring: false, nextDate: today, status: .paid, expected: .stop),
        Row(name: "paid one-time future date stops", postsTransaction: true, isRecurring: false, nextDate: future, status: .paid, expected: .stop),
        Row(name: "unavailable account stops", postsTransaction: true, isRecurring: false, nextDate: today, status: .due, accountAvailable: false, expected: .stop),
        Row(name: "empty next date stops", postsTransaction: true, isRecurring: true, nextDate: "", status: .missed, expected: .stop),
        Row(name: "not posting and missed stops", postsTransaction: false, isRecurring: true, nextDate: past, status: .missed, expected: .stop),
        Row(name: "not posting and paid recurring recomputes", postsTransaction: false, isRecurring: true, nextDate: past, status: .paid, expected: .recomputeRecurring),
        Row(name: "not posting and paid recurring today recomputes", postsTransaction: false, isRecurring: true, nextDate: today, status: .paid, expected: .recomputeRecurring),
    ]

    @Test(arguments: rows)
    func plansTheAdvancementAction(_ row: Row) {
        #expect(ScheduleOccurrencePlanner.action(
            postsTransaction: row.postsTransaction,
            isRecurring: row.isRecurring,
            nextDate: row.nextDate,
            status: row.status,
            accountAvailable: row.accountAvailable,
            today: Self.today
        ) == row.expected)
    }
}
