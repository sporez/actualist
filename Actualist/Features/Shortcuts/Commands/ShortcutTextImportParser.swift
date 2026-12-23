import Foundation

enum ShortcutTransactionDirection: String, Sendable {
    case spend
    case inflow
    case transfer
}

struct ShortcutTextImportParse: Equatable, Sendable {
    var amountMinorUnits: Int
    var direction: ShortcutTransactionDirection?
    var payeeText: String?
    var accountText: String?
    var destinationAccountText: String?
    var categoryText: String?
    var notes: String?
    var date: Date?
}

enum ShortcutTextImportParser {
    static func parse(_ text: String, currency: BudgetCurrency = ShortcutMoney.fallback) throws -> ShortcutTextImportParse {
        // Preserve hard breaks until grouping is resolved. Only spaces can join digits.
        let normalized = text
            .replacing(#/\s+/#) { $0.output.contains(where: { $0.isNewline || $0 == "\t" }) ? "\t" : " " }
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else {
            throw ShortcutsError.textImportAmountMissing
        }

        if let transfer = try parseTransfer(normalized, currency: currency) { return transfer }

        let withoutDates = strippingDates(from: normalized)
        let amount = try firstAmount(in: withoutDates, currency: currency)
        var working = withoutDates.replacingCharacters(in: amount.range, with: " ")
        let direction: ShortcutTransactionDirection = firstMatch(inflow, in: working) == nil ? .spend : .inflow
        working = working.replacingOccurrences(of: keywords, with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)

        var payeeText = capture(after: ["on", "at"], in: &working)
        var accountText = capture(after: ["in"], in: &working)
        let leftovers = working
            .split(separator: " ")
            .map(String.init)
            .filter { !$0.isEmpty }

        var categoryText: String?
        if payeeText == nil, let first = leftovers.first {
            payeeText = first
            assignTrailingTokens(Array(leftovers.dropFirst()), account: &accountText, category: &categoryText)
        } else {
            assignTrailingTokens(leftovers, account: &accountText, category: &categoryText)
        }

        return ShortcutTextImportParse(
            amountMinorUnits: amount.units,
            direction: direction,
            payeeText: payeeText,
            accountText: accountText,
            destinationAccountText: nil,
            categoryText: categoryText,
            notes: nil,
            date: nil
        )
    }

    private static func parseTransfer(
        _ text: String,
        currency: BudgetCurrency
    ) throws -> ShortcutTextImportParse? {
        guard let start = firstMatch(#"^(?:\#(datePattern)\s+)*transfer\b\s*:?\s*(.*)$"#, in: text, options: [.caseInsensitive]),
              let rest = start.capture(1, in: text) else { return nil }
        guard let match = firstMatch(#"^(.+?)\sfrom\s(.+?)\sto\s(.+)$"#, in: rest, options: [.caseInsensitive]),
              let amountText = match.capture(1, in: rest),
              let source = match.capture(2, in: rest),
              let destination = match.capture(3, in: rest) else {
            let rest = strippingDates(from: rest)
            if firstMatch(#"^(?:(?:from|to)\b|[-+−]\s)"#, in: rest, options: [.caseInsensitive]) != nil
                || (try? firstAmount(in: rest, currency: currency))?.range.lowerBound == rest.startIndex {
                throw ShortcutsError.textImportTransferIncomplete
            }
            return nil
        }
        let raw = strippingDates(from: amountText)
        guard !raw.contains("-"), !raw.contains("−"), let amount = try? firstAmount(in: raw, currency: currency),
              amount.range == raw.startIndex..<raw.endIndex, amount.units > 0 else {
            throw ShortcutsError.amountInvalid
        }
        return ShortcutTextImportParse(
            amountMinorUnits: amount.units,
            direction: .transfer,
            payeeText: nil,
            accountText: source.replacingOccurrences(of: "\t", with: " "),
            destinationAccountText: destination.replacingOccurrences(of: "\t", with: " "),
            categoryText: nil,
            notes: nil,
            date: nil
        )
    }

    private static let inflow = #"(?i)\b(?:received|inflow|got)\b"#
    private static let keywords = inflow + #"|(?i)\b(?:spent|spend)\b"#
    private static let codePrefix = #"^(?:\#(keywords))$"#
    private static let datePattern = #"\b\d{4}-\d{1,2}-\d{1,2}\b"#
    private static let currencyCodes = Set(Locale.Currency.isoCurrencies.map(\.identifier))

    /// Only a currency or its surrounding punctuation may touch the number.
    private static func wrapper(
        _ part: Substring, before: Bool, requireCurrency: Bool = false
    ) -> Bool {
        let punctuation = before ? "([{\"'“‘«" : ")]}\"'”’».,;!?…"
        var token = part.trimmingCharacters(in: CharacterSet(charactersIn: punctuation))
        if before {
            token = token.replacingOccurrences(of: "−", with: "-")
            if token.first == "-" || token.first == "+" { token.removeFirst() }
            else if token.last == "-" || token.last == "+" { token.removeLast() }
        }
        if token.isEmpty { return !requireCurrency }
        return currencyCodes.contains(token)
            || token.wholeMatch(of: #/\p{Sc}|(?:US|A|AU|C|CA|NZ|HK|S|SG|NT|R|MX)\$/#) != nil
    }

    private static func digit(_ character: Character) -> Bool {
        character.unicodeScalars.first?.properties.generalCategory == .decimalNumber
    }

    /// Take the first number or refuse it. A later digit may be part of an account name.
    private static func firstAmount(in text: String, currency: BudgetCurrency) throws -> (range: Range<String.Index>, units: Int) {
        let words = text.split(whereSeparator: \.isWhitespace)
        guard let first = words.firstIndex(where: { $0.contains(where: digit) }),
              let firstDigit = words[first].firstIndex(where: digit) else {
            throw ShortcutsError.textImportAmountMissing
        }

        var prefix = words[first][..<firstDigit]
        let leadingDecimal = prefix.last == "." || prefix.last == ","
        if leadingDecimal { prefix = prefix.dropLast() }
        guard wrapper(prefix, before: true) else { throw ShortcutsError.amountInvalid }
        var last = first
        let start = prefix.endIndex
        var number = text[start..<words[first].endIndex]
        if currency.numberFormat == .spaceComma, number.count <= 3, number.allSatisfy(digit) {
            while last + 1 < words.count, text[words[last].endIndex] == " ",
                  words[last + 1].prefix(while: digit).count == 3 {
                last += 1
                number = text[start..<words[last].endIndex]
                if words[last].count != 3 { break }
            }
        }
        guard let end = number.lastIndex(where: digit) else { throw ShortcutsError.amountInvalid }
        let suffix = number[number.index(after: end)...]
        guard wrapper(suffix, before: false) else { throw ShortcutsError.amountInvalid }
        let raw = number[...end]
        guard validNumber(raw, format: currency.numberFormat),
              case .success(let units) = BudgetMoneyInputFormat.minorUnits(String(raw), currency: currency) else {
            throw ShortcutsError.amountInvalid
        }

        var lower = words[first].startIndex
        var upper = words[last].endIndex
        // A free-standing currency can belong to an account, as in “Travel USD 12”.
        let allowCurrency = first < 2 || firstMatch(codePrefix, in: String(words[first - 2])) != nil
        if first > 0, allowCurrency, prefix.isEmpty || prefix == "-" || prefix == "+" || prefix == "−",
           wrapper(words[first - 1], before: true, requireCurrency: true) {
            lower = words[first - 1].startIndex
        }
        if last + 1 < words.count, suffix.isEmpty, wrapper(words[last + 1], before: false, requireCurrency: true) {
            upper = words[last + 1].endIndex
        }
        // As in b4, only a minus directly before the digit or comma negates the parsed value.
        let negative = (prefix.last == "-" || prefix.last == "−") && raw.first != "."
        return (lower..<upper, negative ? -units : units)
    }

    /// The shared editor accepts arithmetic and numeric prefixes. Admit only
    /// one complete decimal or correctly grouped number before using it.
    private static func validNumber(_ raw: Substring, format: ActualNumberFormat) -> Bool {
        guard !raw.contains(where: { digit($0) && !$0.isASCII }) else { return false }
        let group = format == .spaceComma ? " " : format.thousandsSeparator
        let parts = raw.split(omittingEmptySubsequences: false) { !digit($0) }
        var marks = raw.filter { !digit($0) }.map { $0 == "'" ? Character("’") : $0 }
        guard let first = parts.first, let last = parts.last else { return false }
        if marks.isEmpty { return true }
        if marks.count == 1, marks[0] == "." || marks[0] == "," {
            if last.count <= 2 { return true }
            if first.isEmpty { return false }
            if marks[0] != group { return true }
        }
        if marks.last == format.decimalSeparator { marks.removeLast() }
        let width = format == .commaDotIn ? 2 : 3
        guard (1...width).contains(first.count), !marks.isEmpty, marks.allSatisfy({ $0 == group }),
              parts[marks.count].count == 3 else { return false }
        return parts[1..<marks.count].allSatisfy { $0.count == width }
    }

    private static func removing(_ snippet: String, from text: String) -> String {
        text.replacingOccurrences(of: snippet, with: " ", options: [.caseInsensitive])
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func strippingDates(from text: String) -> String {
        text.replacingOccurrences(of: datePattern, with: " ", options: .regularExpression)
            .replacingOccurrences(of: " +", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func capture(after prefixes: [String], in text: inout String) -> String? {
        for prefix in prefixes {
            let pattern = #"\b"#
                + NSRegularExpression.escapedPattern(for: prefix)
                + #"\s+(.+?)(?=\s+(?:in|on|at)\b|$)"#
            guard let match = firstMatch(pattern, in: text, options: [.caseInsensitive]),
                  let value = match.capture(1, in: text) else {
                continue
            }
            text = removing(match.capture(0, in: text) ?? "", from: text)
            return value.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    private static func assignTrailingTokens(
        _ tokens: [String],
        account: inout String?,
        category: inout String?
    ) {
        guard !tokens.isEmpty else {
            return
        }
        if tokens.count == 1 {
            if account == nil {
                category = category ?? tokens[0]
            }
            return
        }
        if category == nil {
            category = tokens[0]
        }
        if account == nil {
            account = tokens[1]
        }
    }

    private static func firstMatch(
        _ pattern: String,
        in text: String,
        options: NSRegularExpression.Options = []
    ) -> NSTextCheckingResult? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            return nil
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.firstMatch(in: text, range: range)
    }
}

private extension NSTextCheckingResult {
    func capture(_ index: Int, in text: String) -> String? {
        guard index < numberOfRanges else {
            return nil
        }
        let range = self.range(at: index)
        guard range.location != NSNotFound, let swiftRange = Range(range, in: text) else {
            return nil
        }
        return String(text[swiftRange])
    }
}
