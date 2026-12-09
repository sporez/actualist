import Foundation

enum BudgetTemplateEditorInputField: Hashable, Sendable {
    case amount
    case percent
    case interval
    case repeatInterval
    case lookBack
    case numMonths
    case adjustment
    case priority
    case weight
    case targetMonth
    case spendStartMonth
    case fixedStart
    case limitStart

    var integerRange: ClosedRange<Int>? {
        switch self {
        case .priority: BudgetTemplateEngine.Bounds.priority
        case .interval: BudgetTemplateEngine.Bounds.periodInterval
        case .repeatInterval: BudgetTemplateEngine.Bounds.repeatInterval
        // A stored 0 still opens and applies; authoring starts at 1.
        case .lookBack: 1...BudgetTemplateEngine.Bounds.lookBack.upperBound
        case .numMonths: BudgetTemplateEngine.Bounds.numMonths
        default: nil
        }
    }
}

struct BudgetTemplateEditorInputKey: Hashable, Sendable {
    let itemID: UUID
    let field: BudgetTemplateEditorInputField
}

struct BudgetTemplateEditorInputState: Equatable, Sendable {
    var text: String
    var isValid: Bool
}

/// Keeps visible text and draft interpretation together without putting
/// parsing or command construction in SwiftUI fields.
enum BudgetTemplateEditorInputInterpreter {
    static func text(
        for field: BudgetTemplateEditorInputField,
        draft: BudgetTemplateDraft,
        currency: BudgetCurrency
    ) -> String? {
        if let amount = monetaryAmount(for: field, draft: draft) {
            return BudgetTemplateAmountInput.formatAmount(amount, currency: currency)
        }
        return switch (field, draft) {
        case (.percent, .percentage(let value)):
            String(value.percent)
        case (.interval, .monthlyFixed(let value)):
            String(value.interval)
        case (.repeatInterval, .dateTarget(let value)):
            value.repeatInterval.map(String.init)
        case (.lookBack, .copy(let value)):
            String(value.lookBack)
        case (.numMonths, .average(let value)):
            String(value.numMonths)
        case (.adjustment, _):
            draft.modifierAdjustment.map { String(abs($0.value)) }
        case (.priority, .monthlyFixed(let value)):
            String(value.priority)
        case (.priority, .copy(let value)):
            String(value.priority)
        case (.priority, .average(let value)):
            String(value.priority)
        case (.priority, .schedule(let value)):
            String(value.priority)
        case (.priority, .dateTarget(let value)):
            String(value.priority)
        case (.priority, .percentage(let value)):
            String(value.priority)
        case (.priority, .refill(let value)):
            String(value.priority)
        case (.fixedStart, .monthlyFixed(let value)):
            value.starting
        case (.limitStart, .balanceLimit(let value)):
            value.start ?? ""
        case (.targetMonth, .dateTarget(let value)):
            value.month
        case (.spendStartMonth, .dateTarget(let value)):
            value.fromMonth ?? ""
        case (.weight, .remainder(let value)):
            weightText(value.weight)
        default:
            nil
        }
    }

    static func monetaryAmount(
        for field: BudgetTemplateEditorInputField,
        draft: BudgetTemplateDraft
    ) -> Double? {
        switch (field, draft) {
        case (.amount, .monthlyFixed(let value)): return value.amount
        case (.amount, .dateTarget(let value)): return value.amount
        case (.amount, .goal(let value)): return value.amount
        case (.amount, .balanceLimit(let value)): return value.amount
        case (.adjustment, _):
            if case .fixed(let value) = draft.modifierAdjustment { return value }
            return nil
        default: return nil
        }
    }

    /// Entries that change neither the draft nor its validity.
    static func ignores(_ text: String, for field: BudgetTemplateEditorInputField) -> Bool {
        field == .priority && BudgetTemplateAmountInput.parsePriority(text) == nil
    }

    static func applying(
        _ text: String,
        for field: BudgetTemplateEditorInputField,
        to draft: BudgetTemplateDraft,
        currency: BudgetCurrency
    ) -> BudgetTemplateDraft? {
        switch field {
        case .amount:
            guard let amount = BudgetTemplateAmountInput.parseAmount(text, currency: currency) else {
                return nil
            }
            switch draft {
            case .monthlyFixed(var value):
                value.amount = amount
                return .monthlyFixed(value)
            case .dateTarget(var value):
                value.amount = amount
                return .dateTarget(value)
            case .goal(var value):
                value.amount = amount
                return .goal(value)
            case .balanceLimit(var value):
                value.amount = amount
                return .balanceLimit(value)
            default:
                return nil
            }
        case .percent:
            guard let percent = BudgetTemplateAmountInput.parsePercentage(text),
                  case .percentage(var value) = draft else {
                return nil
            }
            value.percent = percent
            return .percentage(value)
        case .interval:
            guard let interval = BudgetTemplateAmountInput.parseCount(text),
                  BudgetTemplateEngine.Bounds.periodInterval.contains(interval),
                  case .monthlyFixed(var value) = draft else {
                return nil
            }
            value.interval = interval
            return .monthlyFixed(value)
        case .repeatInterval:
            guard let interval = BudgetTemplateAmountInput.parseCount(text),
                  BudgetTemplateEngine.Bounds.repeatInterval.contains(interval),
                  case .dateTarget(var value) = draft else {
                return nil
            }
            value.repeatInterval = interval
            return .dateTarget(value)
        case .lookBack:
            guard let lookBack = BudgetTemplateAmountInput.parseCount(text),
                  BudgetTemplateEngine.Bounds.lookBack.contains(lookBack),
                  case .copy(var value) = draft else {
                return nil
            }
            value.lookBack = lookBack
            return .copy(value)
        case .numMonths:
            guard let numMonths = BudgetTemplateAmountInput.parseCount(text),
                  BudgetTemplateEngine.Bounds.numMonths.contains(numMonths),
                  case .average(var value) = draft else {
                return nil
            }
            value.numMonths = numMonths
            return .average(value)
        case .adjustment:
            switch draft {
            case .average(var value):
                guard let adjustment = applyingAdjustment(
                    text,
                    to: value.adjustment,
                    currency: currency
                ) else { return nil }
                value.adjustment = adjustment
                return .average(value)
            case .schedule(var value):
                guard let adjustment = applyingAdjustment(
                    text,
                    to: value.adjustment,
                    currency: currency
                ) else { return nil }
                value.adjustment = adjustment
                return .schedule(value)
            default:
                return nil
            }
        case .priority:
            guard let priority = BudgetTemplateAmountInput.parsePriority(text).flatMap({ Int(exactly: $0) }),
                  BudgetTemplateEngine.Bounds.priority.contains(priority) else {
                return nil
            }
            switch draft {
            case .monthlyFixed(var value):
                value.priority = priority
                return .monthlyFixed(value)
            case .copy(var value):
                value.priority = priority
                return .copy(value)
            case .average(var value):
                value.priority = priority
                return .average(value)
            case .schedule(var value):
                value.priority = priority
                return .schedule(value)
            case .dateTarget(var value):
                value.priority = priority
                return .dateTarget(value)
            case .percentage(var value):
                value.priority = priority
                return .percentage(value)
            case .refill(var value):
                value.priority = priority
                return .refill(value)
            case .balanceLimit, .remainder, .goal:
                return nil
            }
        case .weight:
            guard let weight = BudgetTemplateAmountInput.parseCount(text).map({ Double($0) }),
                  BudgetTemplateEngine.Bounds.weight.contains(weight),
                  case .remainder(var value) = draft else {
                return nil
            }
            value.weight = weight
            return .remainder(value)
        case .fixedStart, .limitStart:
            guard let date = BudgetTemplateCalendar.validatedDate(text) else { return nil }
            let day = BudgetTemplateCalendar.dayID(from: date)
            switch draft {
            case .monthlyFixed(var value):
                value.starting = day
                return .monthlyFixed(value)
            case .balanceLimit(var value):
                value.start = day
                return .balanceLimit(value)
            default: return nil
            }
        case .targetMonth, .spendStartMonth:
            guard let month = try? BudgetTemplateCalendar.parseMonth(text),
                  case .dateTarget(var value) = draft else {
                return nil
            }
            let monthID = YearMonth.id(packed: month)
            if field == .targetMonth {
                value.month = monthID
            } else {
                value.fromMonth = monthID
            }
            return .dateTarget(value)
        }
    }

    private static func weightText(_ weight: Double) -> String {
        if let integer = Int(exactly: weight) {
            return String(integer)
        }
        return String(weight)
    }

    private static func applyingAdjustment(
        _ text: String,
        to current: BudgetTemplateAdjustment?,
        currency: BudgetCurrency
    ) -> BudgetTemplateAdjustment? {
        guard let current else { return nil }
        switch current {
        case .fixed:
            guard let value = BudgetTemplateAmountInput.parseAmount(text, currency: currency) else {
                return nil
            }
            return .fixed(value)
        case .percent(let signedValue):
            guard let magnitude = BudgetTemplateAmountInput.parsePercentage(text),
                  magnitude >= 0 else {
                return nil
            }
            return .percent(signedValue.sign == .minus ? -magnitude : magnitude)
        }
    }
}
