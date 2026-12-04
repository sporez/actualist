import Foundation
import Testing
@testable import Actualist

/// Actual's amount fields decide every case. `scripts/money-input-parity` runs Actual's
/// `fromEdit`, `forEdit` and a mounted auto-decimals `AmountInput` under every number
/// format and both currency scales; the shared parser must give the same minor units and
/// `editText` the same text. Every difference is a registered finding (OP-93, OP-94,
/// OP-174, OP-175); all other cases are compared exactly.
@Suite("Money input oracle replay")
struct MoneyInputOracleReplayTests {
    private static let cases = Result { try MoneyInputOracleFixture.load().cases }

    private static func currency(_ input: MoneyInputOracleFixture.Input) -> BudgetCurrency {
        BudgetCurrency(
            code: input.currencyCode,
            displayDecimalPlaces: input.decimalPlaces,
            hideFraction: input.hideFraction ?? false,
            numberFormat: ActualNumberFormat(preference: input.numberFormat)
        )
    }

    private static func mismatch(
        _ result: Result<Int, MoneyInputError>,
        expected outcome: MoneyInputOracleFixture.Outcome
    ) -> String? {
        switch (outcome.kind, result) {
        case ("integer", .success(let value)) where value == outcome.value:
            return nil
        case ("none", .failure(.empty)), ("none", .failure(.invalid)):
            return nil
        default:
            return "expected \(outcome.kind) \(outcome.value.map(String.init) ?? outcome.repr ?? ""), got \(result)"
        }
    }

    /// OP-93: with hide-fraction on, Actual's edit text drops the cents (and a save would lose them).
    private static let hideFractionEditCaseIDs: Set<String> = [
        "for-edit-hide-fraction-comma-dot-dp2-0",
        "for-edit-hide-fraction-comma-dot-dp2-1",
        "for-edit-hide-fraction-comma-dot-dp2-2"
    ]

    /// OP-94: Actual returns an amount beyond `Money.maximumUserAmountMinorUnits`
    /// and fails later when it formats it; Actualist reports `.outOfRange`.
    private static let beyondLimitCaseIDs: Set<String> = [
        "from-edit-comma-dot-dp2-54",
        "from-edit-comma-dot-dp2-55",
        "from-edit-comma-dot-dp2-56",
        "from-edit-comma-dot-dp0-54",
        "from-edit-comma-dot-dp0-55",
        "from-edit-comma-dot-dp0-56",
        "from-edit-dot-comma-dp2-54",
        "from-edit-dot-comma-dp2-55",
        "from-edit-dot-comma-dp2-56",
        "from-edit-dot-comma-dp0-54",
        "from-edit-dot-comma-dp0-55",
        "from-edit-dot-comma-dp0-56",
        "from-edit-space-comma-dp2-54",
        "from-edit-space-comma-dp2-55",
        "from-edit-space-comma-dp2-56",
        "from-edit-space-comma-dp0-54",
        "from-edit-space-comma-dp0-55",
        "from-edit-space-comma-dp0-56",
        "from-edit-apostrophe-dot-dp2-54",
        "from-edit-apostrophe-dot-dp2-55",
        "from-edit-apostrophe-dot-dp2-56",
        "from-edit-apostrophe-dot-dp0-54",
        "from-edit-apostrophe-dot-dp0-55",
        "from-edit-apostrophe-dot-dp0-56",
        "from-edit-comma-dot-in-dp2-54",
        "from-edit-comma-dot-in-dp2-55",
        "from-edit-comma-dot-in-dp2-56",
        "from-edit-comma-dot-in-dp0-54",
        "from-edit-comma-dot-in-dp0-55",
        "from-edit-comma-dot-in-dp0-56",
        "auto-decimals-comma-dot-dp2-12",
        "auto-decimals-comma-dot-dp0-12",
        "auto-decimals-dot-comma-dp2-12",
        "auto-decimals-dot-comma-dp0-12",
        "auto-decimals-space-comma-dp2-12",
        "auto-decimals-space-comma-dp0-12",
        "auto-decimals-apostrophe-dot-dp2-12",
        "auto-decimals-apostrophe-dot-dp0-12",
        "auto-decimals-comma-dot-in-dp2-12",
        "auto-decimals-comma-dot-in-dp0-12"
    ]

    /// OP-174: typed text under a currency without decimals.
    private static let zeroDecimalTypedCaseIDs: Set<String> = [
        "from-edit-comma-dot-dp0-0", "from-edit-comma-dot-dp0-1", "from-edit-comma-dot-dp0-2", "from-edit-comma-dot-dp0-5", "from-edit-comma-dot-dp0-6",
        "from-edit-comma-dot-dp0-7", "from-edit-comma-dot-dp0-8", "from-edit-comma-dot-dp0-9", "from-edit-comma-dot-dp0-10", "from-edit-comma-dot-dp0-11",
        "from-edit-comma-dot-dp0-12", "from-edit-comma-dot-dp0-13", "from-edit-comma-dot-dp0-14", "from-edit-comma-dot-dp0-15", "from-edit-comma-dot-dp0-19",
        "from-edit-comma-dot-dp0-20", "from-edit-comma-dot-dp0-21", "from-edit-comma-dot-dp0-22", "from-edit-comma-dot-dp0-23", "from-edit-comma-dot-dp0-24",
        "from-edit-comma-dot-dp0-25", "from-edit-comma-dot-dp0-26", "from-edit-comma-dot-dp0-27", "from-edit-comma-dot-dp0-28", "from-edit-comma-dot-dp0-29",
        "from-edit-comma-dot-dp0-30", "from-edit-comma-dot-dp0-31", "from-edit-comma-dot-dp0-32", "from-edit-comma-dot-dp0-33", "from-edit-comma-dot-dp0-34",
        "from-edit-comma-dot-dp0-35", "from-edit-comma-dot-dp0-36", "from-edit-comma-dot-dp0-37", "from-edit-comma-dot-dp0-38", "from-edit-comma-dot-dp0-39",
        "from-edit-comma-dot-dp0-40", "from-edit-comma-dot-dp0-41", "from-edit-comma-dot-dp0-42", "from-edit-comma-dot-dp0-43", "from-edit-comma-dot-dp0-44",
        "from-edit-comma-dot-dp0-45", "from-edit-comma-dot-dp0-47", "from-edit-comma-dot-dp0-51", "from-edit-comma-dot-dp0-52", "from-edit-comma-dot-dp0-53",
        "from-edit-dot-comma-dp0-0", "from-edit-dot-comma-dp0-1", "from-edit-dot-comma-dp0-2", "from-edit-dot-comma-dp0-5", "from-edit-dot-comma-dp0-6",
        "from-edit-dot-comma-dp0-7", "from-edit-dot-comma-dp0-8", "from-edit-dot-comma-dp0-9", "from-edit-dot-comma-dp0-10", "from-edit-dot-comma-dp0-11",
        "from-edit-dot-comma-dp0-12", "from-edit-dot-comma-dp0-13", "from-edit-dot-comma-dp0-14", "from-edit-dot-comma-dp0-15", "from-edit-dot-comma-dp0-19",
        "from-edit-dot-comma-dp0-20", "from-edit-dot-comma-dp0-21", "from-edit-dot-comma-dp0-22", "from-edit-dot-comma-dp0-23", "from-edit-dot-comma-dp0-24",
        "from-edit-dot-comma-dp0-25", "from-edit-dot-comma-dp0-26", "from-edit-dot-comma-dp0-27", "from-edit-dot-comma-dp0-28", "from-edit-dot-comma-dp0-29",
        "from-edit-dot-comma-dp0-30", "from-edit-dot-comma-dp0-31", "from-edit-dot-comma-dp0-32", "from-edit-dot-comma-dp0-33", "from-edit-dot-comma-dp0-34",
        "from-edit-dot-comma-dp0-35", "from-edit-dot-comma-dp0-36", "from-edit-dot-comma-dp0-37", "from-edit-dot-comma-dp0-38", "from-edit-dot-comma-dp0-39",
        "from-edit-dot-comma-dp0-40", "from-edit-dot-comma-dp0-41", "from-edit-dot-comma-dp0-42", "from-edit-dot-comma-dp0-43", "from-edit-dot-comma-dp0-44",
        "from-edit-dot-comma-dp0-45", "from-edit-dot-comma-dp0-47", "from-edit-dot-comma-dp0-51", "from-edit-dot-comma-dp0-52", "from-edit-dot-comma-dp0-53",
        "from-edit-space-comma-dp0-0", "from-edit-space-comma-dp0-1", "from-edit-space-comma-dp0-2", "from-edit-space-comma-dp0-5", "from-edit-space-comma-dp0-6",
        "from-edit-space-comma-dp0-7", "from-edit-space-comma-dp0-8", "from-edit-space-comma-dp0-9", "from-edit-space-comma-dp0-10", "from-edit-space-comma-dp0-11",
        "from-edit-space-comma-dp0-12", "from-edit-space-comma-dp0-13", "from-edit-space-comma-dp0-14", "from-edit-space-comma-dp0-15", "from-edit-space-comma-dp0-19",
        "from-edit-space-comma-dp0-20", "from-edit-space-comma-dp0-21", "from-edit-space-comma-dp0-22", "from-edit-space-comma-dp0-23", "from-edit-space-comma-dp0-24",
        "from-edit-space-comma-dp0-25", "from-edit-space-comma-dp0-26", "from-edit-space-comma-dp0-27", "from-edit-space-comma-dp0-28", "from-edit-space-comma-dp0-29",
        "from-edit-space-comma-dp0-30", "from-edit-space-comma-dp0-31", "from-edit-space-comma-dp0-32", "from-edit-space-comma-dp0-33", "from-edit-space-comma-dp0-34",
        "from-edit-space-comma-dp0-35", "from-edit-space-comma-dp0-36", "from-edit-space-comma-dp0-37", "from-edit-space-comma-dp0-38", "from-edit-space-comma-dp0-39",
        "from-edit-space-comma-dp0-40", "from-edit-space-comma-dp0-41", "from-edit-space-comma-dp0-42", "from-edit-space-comma-dp0-43", "from-edit-space-comma-dp0-44",
        "from-edit-space-comma-dp0-45", "from-edit-space-comma-dp0-47", "from-edit-space-comma-dp0-51", "from-edit-space-comma-dp0-52", "from-edit-space-comma-dp0-53",
        "from-edit-apostrophe-dot-dp0-0", "from-edit-apostrophe-dot-dp0-1", "from-edit-apostrophe-dot-dp0-2", "from-edit-apostrophe-dot-dp0-5", "from-edit-apostrophe-dot-dp0-6",
        "from-edit-apostrophe-dot-dp0-7", "from-edit-apostrophe-dot-dp0-8", "from-edit-apostrophe-dot-dp0-9", "from-edit-apostrophe-dot-dp0-10", "from-edit-apostrophe-dot-dp0-11",
        "from-edit-apostrophe-dot-dp0-12", "from-edit-apostrophe-dot-dp0-13", "from-edit-apostrophe-dot-dp0-14", "from-edit-apostrophe-dot-dp0-15", "from-edit-apostrophe-dot-dp0-19",
        "from-edit-apostrophe-dot-dp0-20", "from-edit-apostrophe-dot-dp0-21", "from-edit-apostrophe-dot-dp0-22", "from-edit-apostrophe-dot-dp0-23", "from-edit-apostrophe-dot-dp0-24",
        "from-edit-apostrophe-dot-dp0-25", "from-edit-apostrophe-dot-dp0-26", "from-edit-apostrophe-dot-dp0-27", "from-edit-apostrophe-dot-dp0-28", "from-edit-apostrophe-dot-dp0-29",
        "from-edit-apostrophe-dot-dp0-30", "from-edit-apostrophe-dot-dp0-31", "from-edit-apostrophe-dot-dp0-32", "from-edit-apostrophe-dot-dp0-33", "from-edit-apostrophe-dot-dp0-34",
        "from-edit-apostrophe-dot-dp0-35", "from-edit-apostrophe-dot-dp0-36", "from-edit-apostrophe-dot-dp0-37", "from-edit-apostrophe-dot-dp0-38", "from-edit-apostrophe-dot-dp0-39",
        "from-edit-apostrophe-dot-dp0-40", "from-edit-apostrophe-dot-dp0-41", "from-edit-apostrophe-dot-dp0-42", "from-edit-apostrophe-dot-dp0-43", "from-edit-apostrophe-dot-dp0-44",
        "from-edit-apostrophe-dot-dp0-45", "from-edit-apostrophe-dot-dp0-47", "from-edit-apostrophe-dot-dp0-51", "from-edit-apostrophe-dot-dp0-52", "from-edit-apostrophe-dot-dp0-53",
        "from-edit-comma-dot-in-dp0-0", "from-edit-comma-dot-in-dp0-1", "from-edit-comma-dot-in-dp0-2", "from-edit-comma-dot-in-dp0-5", "from-edit-comma-dot-in-dp0-6",
        "from-edit-comma-dot-in-dp0-7", "from-edit-comma-dot-in-dp0-8", "from-edit-comma-dot-in-dp0-9", "from-edit-comma-dot-in-dp0-10", "from-edit-comma-dot-in-dp0-11",
        "from-edit-comma-dot-in-dp0-12", "from-edit-comma-dot-in-dp0-13", "from-edit-comma-dot-in-dp0-14", "from-edit-comma-dot-in-dp0-15", "from-edit-comma-dot-in-dp0-19",
        "from-edit-comma-dot-in-dp0-20", "from-edit-comma-dot-in-dp0-21", "from-edit-comma-dot-in-dp0-22", "from-edit-comma-dot-in-dp0-23", "from-edit-comma-dot-in-dp0-24",
        "from-edit-comma-dot-in-dp0-25", "from-edit-comma-dot-in-dp0-26", "from-edit-comma-dot-in-dp0-27", "from-edit-comma-dot-in-dp0-28", "from-edit-comma-dot-in-dp0-29",
        "from-edit-comma-dot-in-dp0-30", "from-edit-comma-dot-in-dp0-31", "from-edit-comma-dot-in-dp0-32", "from-edit-comma-dot-in-dp0-33", "from-edit-comma-dot-in-dp0-34",
        "from-edit-comma-dot-in-dp0-35", "from-edit-comma-dot-in-dp0-36", "from-edit-comma-dot-in-dp0-37", "from-edit-comma-dot-in-dp0-38", "from-edit-comma-dot-in-dp0-39",
        "from-edit-comma-dot-in-dp0-40", "from-edit-comma-dot-in-dp0-41", "from-edit-comma-dot-in-dp0-42", "from-edit-comma-dot-in-dp0-43", "from-edit-comma-dot-in-dp0-44",
        "from-edit-comma-dot-in-dp0-45", "from-edit-comma-dot-in-dp0-47", "from-edit-comma-dot-in-dp0-51", "from-edit-comma-dot-in-dp0-52", "from-edit-comma-dot-in-dp0-53",
    ]

    /// OP-174: edit text under a currency without decimals.
    private static let zeroDecimalEditTextCaseIDs: Set<String> = [
        "for-edit-comma-dot-dp0-1", "for-edit-comma-dot-dp0-2", "for-edit-comma-dot-dp0-3", "for-edit-comma-dot-dp0-4", "for-edit-comma-dot-dp0-5",
        "for-edit-comma-dot-dp0-6", "for-edit-comma-dot-dp0-7", "for-edit-dot-comma-dp0-1", "for-edit-dot-comma-dp0-2", "for-edit-dot-comma-dp0-3",
        "for-edit-dot-comma-dp0-4", "for-edit-dot-comma-dp0-5", "for-edit-dot-comma-dp0-6", "for-edit-dot-comma-dp0-7", "for-edit-space-comma-dp0-1",
        "for-edit-space-comma-dp0-2", "for-edit-space-comma-dp0-3", "for-edit-space-comma-dp0-4", "for-edit-space-comma-dp0-5", "for-edit-space-comma-dp0-6",
        "for-edit-space-comma-dp0-7", "for-edit-apostrophe-dot-dp0-1", "for-edit-apostrophe-dot-dp0-2", "for-edit-apostrophe-dot-dp0-3", "for-edit-apostrophe-dot-dp0-4",
        "for-edit-apostrophe-dot-dp0-5", "for-edit-apostrophe-dot-dp0-6", "for-edit-apostrophe-dot-dp0-7", "for-edit-comma-dot-in-dp0-1", "for-edit-comma-dot-in-dp0-2",
        "for-edit-comma-dot-in-dp0-3", "for-edit-comma-dot-in-dp0-4", "for-edit-comma-dot-in-dp0-5", "for-edit-comma-dot-in-dp0-6", "for-edit-comma-dot-in-dp0-7",
    ]

    /// OP-174: the Hold field under a currency without decimals.
    private static let zeroDecimalAutoDecimalsCaseIDs: Set<String> = [
        "auto-decimals-comma-dot-dp0-0", "auto-decimals-comma-dot-dp0-1", "auto-decimals-comma-dot-dp0-2", "auto-decimals-comma-dot-dp0-3",
        "auto-decimals-comma-dot-dp0-8", "auto-decimals-comma-dot-dp0-9", "auto-decimals-comma-dot-dp0-10", "auto-decimals-comma-dot-dp0-11",
        "auto-decimals-dot-comma-dp0-0", "auto-decimals-dot-comma-dp0-1", "auto-decimals-dot-comma-dp0-2", "auto-decimals-dot-comma-dp0-3",
        "auto-decimals-dot-comma-dp0-8", "auto-decimals-dot-comma-dp0-9", "auto-decimals-dot-comma-dp0-10", "auto-decimals-dot-comma-dp0-11",
        "auto-decimals-space-comma-dp0-0", "auto-decimals-space-comma-dp0-1", "auto-decimals-space-comma-dp0-2", "auto-decimals-space-comma-dp0-3",
        "auto-decimals-space-comma-dp0-8", "auto-decimals-space-comma-dp0-9", "auto-decimals-space-comma-dp0-10", "auto-decimals-space-comma-dp0-11",
        "auto-decimals-apostrophe-dot-dp0-0", "auto-decimals-apostrophe-dot-dp0-1", "auto-decimals-apostrophe-dot-dp0-2", "auto-decimals-apostrophe-dot-dp0-3",
        "auto-decimals-apostrophe-dot-dp0-8", "auto-decimals-apostrophe-dot-dp0-9", "auto-decimals-apostrophe-dot-dp0-10", "auto-decimals-apostrophe-dot-dp0-11",
        "auto-decimals-comma-dot-in-dp0-0", "auto-decimals-comma-dot-in-dp0-1", "auto-decimals-comma-dot-in-dp0-2", "auto-decimals-comma-dot-in-dp0-3",
        "auto-decimals-comma-dot-in-dp0-8", "auto-decimals-comma-dot-in-dp0-9", "auto-decimals-comma-dot-in-dp0-10", "auto-decimals-comma-dot-in-dp0-11",
    ]

    /// OP-175: arithmetic whose result is not finite (`1/0`, `2^1024`).
    private static let nonFiniteArithmeticCaseIDs: Set<String> = [
        "from-edit-comma-dot-dp2-48", "from-edit-comma-dot-dp2-50", "from-edit-comma-dot-dp0-48", "from-edit-comma-dot-dp0-50",
        "from-edit-dot-comma-dp2-48", "from-edit-dot-comma-dp2-50", "from-edit-dot-comma-dp0-48", "from-edit-dot-comma-dp0-50",
        "from-edit-space-comma-dp2-48", "from-edit-space-comma-dp2-50", "from-edit-space-comma-dp0-48", "from-edit-space-comma-dp0-50",
        "from-edit-apostrophe-dot-dp2-48", "from-edit-apostrophe-dot-dp2-50", "from-edit-apostrophe-dot-dp0-48", "from-edit-apostrophe-dot-dp0-50",
        "from-edit-comma-dot-in-dp2-48", "from-edit-comma-dot-in-dp2-50", "from-edit-comma-dot-in-dp0-48", "from-edit-comma-dot-in-dp0-50",
    ]

    @Test func fixtureCoversEveryNumberFormatAndScale() throws {
        let cases = try Self.cases.get()
        #expect(cases.count == 783)
        #expect(Set(cases.map(\.id)).count == cases.count)
        #expect(Set(cases.map(\.input.numberFormat)).count == 5)
        #expect(Set(cases.map(\.input.decimalPlaces)) == [0, 2])
        #expect(Set(cases.map(\.mode)) == ["fromEdit", "forEdit", "autoDecimals"])
        let ids = Set(cases.map(\.id))
        #expect(Self.hideFractionEditCaseIDs.isSubset(of: ids))
        #expect(Self.beyondLimitCaseIDs.isSubset(of: ids))
        #expect(Self.zeroDecimalTypedCaseIDs.isSubset(of: ids))
        #expect(Self.zeroDecimalEditTextCaseIDs.isSubset(of: ids))
        #expect(Self.zeroDecimalAutoDecimalsCaseIDs.isSubset(of: ids))
        #expect(Self.nonFiniteArithmeticCaseIDs.isSubset(of: ids))
    }

    @Test func typedAmountsMatchActualFromEdit() throws {
        var failures: [String] = []
        var replayed = 0
        for testCase in try Self.cases.get() {
            guard case .fromEdit(let outcome) = testCase.expected, let text = testCase.input.text else { continue }
            replayed += 1
            let result = BudgetMoneyInputFormat.minorUnits(text, currency: Self.currency(testCase.input))
            let problem = Self.mismatch(result, expected: outcome)
            let label = "\(testCase.id) \(text.debugDescription): \(problem ?? "")"
            if Self.beyondLimitCaseIDs.contains(testCase.id) {
                withKnownIssue("OP-94: an amount beyond the maximum is out of range where Actual returns it") {
                    #expect(problem == nil, Comment(rawValue: label))
                }
            } else if Self.zeroDecimalTypedCaseIDs.contains(testCase.id) {
                withKnownIssue("OP-174: a currency without decimals is stored in whole units, where Actual stores two implied decimals") {
                    #expect(problem == nil, Comment(rawValue: label))
                }
            } else if Self.nonFiniteArithmeticCaseIDs.contains(testCase.id) {
                withKnownIssue("OP-175: arithmetic without a finite result is out of range, where Actual reads the digits") {
                    #expect(problem == nil, Comment(rawValue: label))
                }
            } else if problem != nil {
                failures.append(label)
            }
        }
        #expect(replayed == 570)
        #expect(failures.isEmpty, "\(failures.count) mismatches:\n\(failures.prefix(40).joined(separator: "\n"))")
    }

    /// Actual's own edit text reads back to the amount it was made from, and the text Actualist
    /// writes is Actual's text.
    @Test func editTextRoundTripsAsActualDoes() throws {
        var failures: [String] = []
        var replayed = 0
        for testCase in try Self.cases.get() {
            guard case .forEdit(let text, let parsedBack) = testCase.expected,
                  let minorUnits = testCase.input.minorUnits else { continue }
            replayed += 1
            let currency = Self.currency(testCase.input)
            let readBack = Self.mismatch(BudgetMoneyInputFormat.minorUnits(text, currency: currency), expected: parsedBack)
                .map { "\(testCase.id) Actual text \(text.debugDescription): \($0)" }
            let isZeroDecimal = Self.zeroDecimalEditTextCaseIDs.contains(testCase.id)
            if let readBack, !isZeroDecimal {
                failures.append(readBack)
            }
            let written = BudgetMoneyInputFormat.editText(minorUnits: minorUnits, currency: currency)
            if BudgetMoneyInputFormat.minorUnits(written, currency: currency) != .success(minorUnits) {
                failures.append("\(testCase.id) own text \(written.debugDescription) does not read back to \(minorUnits)")
            }
            let label = "\(testCase.id) writes \(written.debugDescription), Actual \(text.debugDescription)"
            if Self.hideFractionEditCaseIDs.contains(testCase.id) {
                withKnownIssue("OP-93: with hide-fraction on, Actual's edit text drops the cents; Actualist keeps them") {
                    #expect(written == text, Comment(rawValue: label))
                }
            } else if isZeroDecimal {
                withKnownIssue("OP-174: a currency without decimals is stored in whole units, where Actual stores two implied decimals") {
                    #expect(readBack == nil && written == text, Comment(rawValue: label))
                }
            } else if written != text {
                failures.append(label)
            }
        }
        #expect(replayed == 83)
        #expect(failures.isEmpty, "\(failures.count) mismatches:\n\(failures.prefix(40).joined(separator: "\n"))")
    }

    @Test func autoDecimalsMatchActualHoldField() throws {
        var failures: [String] = []
        var replayed = 0
        for testCase in try Self.cases.get() {
            guard case .autoDecimals(let editText, let amount, _) = testCase.expected,
                  let typed = testCase.input.text else { continue }
            replayed += 1
            let currency = Self.currency(testCase.input)
            let shown = BudgetMoneyInputFormat.autoDecimalsText(typed, currency: currency)
            var result = BudgetMoneyInputFormat.minorUnits(shown, currency: currency)
            // AmountInput reads a field with no digits as 0.
            if case .failure(let error) = result, error == .empty || error == .invalid { result = .success(0) }
            var problems = [Self.mismatch(result, expected: amount)].compactMap { $0 }
            if shown != editText { problems.append("shows \(shown.debugDescription), Actual \(editText.debugDescription)") }
            let label = "\(testCase.id) \(typed.debugDescription): \(problems.joined(separator: "; "))"
            if Self.beyondLimitCaseIDs.contains(testCase.id) {
                withKnownIssue("OP-94: an amount beyond the maximum is out of range, and its text keeps every digit, where Actual rounds through a Double") {
                    #expect(problems.isEmpty, Comment(rawValue: label))
                }
            } else if Self.zeroDecimalAutoDecimalsCaseIDs.contains(testCase.id) {
                withKnownIssue("OP-174: a currency without decimals is stored in whole units, where Actual stores two implied decimals") {
                    #expect(problems.isEmpty, Comment(rawValue: label))
                }
            } else if !problems.isEmpty {
                failures.append(label)
            }
        }
        #expect(replayed == 130)
        #expect(failures.isEmpty, "\(failures.count) mismatches:\n\(failures.prefix(40).joined(separator: "\n"))")
    }

    @Test func currencyDecimalPlacesMatchActualList() throws {
        let currencies = try MoneyInputOracleFixture.load().currencies
        #expect(currencies.count > 50)
        for currency in currencies {
            #expect(
                BudgetCurrency.catalog(code: currency.code).displayDecimalPlaces == currency.decimalPlaces,
                "\(currency.code)"
            )
        }
        // Actual's getCurrency falls back to its first entry (two decimals) for an unknown code.
        #expect(BudgetCurrency.catalog(code: "ZZZ").displayDecimalPlaces == 2)
    }
}
