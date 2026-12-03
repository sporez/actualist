import Foundation
import Testing
@testable import Actualist

/// Replays the editor-setter cases of the template editor oracle (the `setters` list of
/// `editor-cases.json`) through `BudgetTemplateDraftEditor`, the setters the editor screens call.
/// Each step is a gesture on one control of Actual's editor; `apply` maps it to the matching setter.
enum BudgetTemplateEditorSetterReplay {
    struct Fixture: Decodable {
        let today: String
        let setters: [Entry]
    }

    struct Entry: Decodable {
        struct Step: Decodable {
            let gesture: String
            /// The gesture's value as JSON text.
            let value: String
        }

        let id: String
        let input: String
        let active: Int
        let steps: [Step]
        let expected: String
        let scope: String
        let reason: String?
    }

    static let schedules = [
        BudgetTemplateScheduleOption(id: "rent", name: "Rent"),
        BudgetTemplateScheduleOption(id: "utilities", name: "Utilities"),
    ]
    static let incomeCategories = [BudgetTemplateIncomeOption(id: "income-1", name: "Salary")]

    /// Actual's type picker entries, as the Actualist kind each one creates.
    private static let pickerKinds: [String: BudgetTemplateKind] = [
        "fixed": .monthlyFixed, "by": .dateTarget, "percentage": .percentage, "schedule": .schedule,
        "historical": .average, "limit": .balanceLimit, "refill": .refill, "remainder": .remainder, "goal": .goal,
    ]

    static func fixture() throws -> Fixture {
        let path = try ParityOraclePin.fixtureURL("Templates").appending(path: "editor-cases.json")
        return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: path))
    }

    static func now(_ fixture: Fixture) throws -> Date {
        try #require(BudgetTemplateCalendar.validatedDate(fixture.today))
    }

    /// Both sides as the codec writes them, so the comparison paths name the stored fields.
    static func mismatches(_ entry: Entry, now: Date) throws -> [ReplayMismatch] {
        guard let start = try? BudgetTemplateDefinition.normalizedDrafts(fromJSON: entry.input, now: now) else {
            return [ReplayMismatch(path: "input", expected: "readable by Actualist", actual: "unreadable")]
        }
        var editor = BudgetTemplateDraftEditor(snapshot: BudgetTemplateEditorSnapshot(
            categoryID: "category", categoryName: "Category", drafts: start, lock: .editable,
            schedules: schedules, incomeCategories: incomeCategories, currency: .none, hasDefinition: true
        ), now: now)
        let id = editor.items[entry.active].id
        for step in entry.steps {
            try apply(step, to: &editor, id: id)
        }
        let actual = try canonical(editor.items.map(\.draft))
        guard let expectedDrafts = try? BudgetTemplateDefinition.normalizedDrafts(fromJSON: entry.expected, now: now) else {
            return [ReplayMismatch(path: "expected", expected: "readable by Actualist", actual: "unreadable")]
        }
        var comparison = OracleComparison()
        comparison.compare(expected: try canonical(expectedDrafts), actual: actual)
        return comparison.mismatches
    }

    private static func canonical(_ drafts: [BudgetTemplateDraft]) throws -> OracleValue {
        let text = try BudgetTemplateDefinition.encode(drafts)
        return try OracleValue(json: JSONSerialization.jsonObject(with: Data(text.utf8)))
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    private static func apply(_ step: Entry.Step, to editor: inout BudgetTemplateDraftEditor, id: UUID) throws {
        let value = try JSONSerialization.jsonObject(with: Data(step.value.utf8), options: [.fragmentsAllowed])
        let text = numberText(value)
        let flag = isBoolean(value) ? value as? Bool ?? false : false
        let name = value as? String ?? ""
        func input(_ field: BudgetTemplateEditorInputField, _ text: String) { editor.setInput(text, field: field, id: id) }
        switch step.gesture {
        case "type": editor.setKind(try #require(pickerKinds[name]), id: id)
        case "priority": input(.priority, text)
        case "priorityText": input(.priority, name)
        case "note": editor.setNoteText(name, id: id)
        case "fixed.amount", "by.amount", "limit.amount", "goal.amount": input(.amount, text)
        case "fixed.periodAmount": input(.interval, text)
        case "fixed.periodAmountText": input(.interval, name)
        case "by.repeatEveryText": input(.repeatInterval, name)
        case "remainder.weightText": input(.weight, name)
        case "fixed.periodUnit": editor.setFixedCadence(try #require(BudgetTemplateCadence(rawValue: name)), id: id)
        case "fixed.starting": editor.setFixedStartingDate(try #require(BudgetTemplateCalendar.validatedDate(name)), id: id)
        case "by.month": input(.targetMonth, name)
        case "by.repeats": editor.setDateTargetRepeats(flag, id: id)
        case "by.repeatEvery": input(.repeatInterval, text)
        case "by.repeatUnit": editor.setDateTargetAnnual(name == "year", id: id)
        case "by.spendDown": editor.setDateTargetEarlySpending(flag, id: id)
        case "by.spendFrom": input(.spendStartMonth, name)
        case "limit.cadence": editor.setLimitPeriod(try #require(BudgetTemplateLimitPeriod(rawValue: name)), id: id)
        case "limit.hold": editor.setLimitHold(flag, id: id)
        // Actual numbers weekdays from Sunday = 0, Actualist from Sunday = 1.
        case "limit.weekday": editor.setLimitWeekday((value as? Int ?? 0) + 1, id: id)
        case "percentage.category": editor.setPercentageSource(name, id: id)
        case "percentage.percent": input(.percent, text)
        case "percentage.previous": editor.setPercentagePrevious(flag, id: id)
        case "schedule.pick": editor.setSchedule((value as? [String: Any])?["id"] as? String, id: id)
        case "schedule.full": editor.setScheduleFull(flag, id: id)
        case "adjustment.unit": editor.setAdjustmentMode(try #require(BudgetTemplateAdjustmentMode(rawValue: name)), id: id)
        case "adjustment.direction": editor.setAdjustmentDirection(try #require(BudgetTemplateAdjustmentDirection(rawValue: name)), id: id)
        case "adjustment.amount": input(.adjustment, text)
        case "historical.mode": editor.setKind(try #require(BudgetTemplateKind(rawValue: name)), id: id)
        case "historical.periods":
            if case .copy = editor.items.first(where: { $0.id == id })?.draft { input(.lookBack, text) } else { input(.numMonths, text) }
        case "historical.periodsText":
            if case .copy = editor.items.first(where: { $0.id == id })?.draft { input(.lookBack, name) } else { input(.numMonths, name) }
        case "remainder.weight": input(.weight, text)
        default: throw OracleReplayError.malformedFixture("unknown gesture \(step.gesture)")
        }
    }

    /// JSON `true` and `1` both bridge to `Bool`; only the boolean literal has this CF type.
    private static func isBoolean(_ value: Any) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    private static func numberText(_ value: Any) -> String {
        guard let number = value as? NSNumber, !isBoolean(value) else { return "" }
        let double = number.doubleValue
        return double == double.rounded() ? String(Int(double)) : String(double)
    }
}
