import Foundation

/// Port of Actual's sync-server SimpleFIN routes (`app-simplefin.js`, `/accounts` and
/// `/transactions`): turns a SimpleFIN Bridge answer into the `data` those routes send, so a key
/// saved on this device and the server setup are read by one decoder (`SimpleFINDownloadDecoder`).
/// Pure; checked value for value against Actual's own output (`scripts/simplefin-server-parity/`).
///
/// JavaScript semantics are ported where they decide the answer: truthiness, `??` and `=== 0`,
/// `Number()` coercion, `parseInt`, the `Date` range and `toISOString`, a stable newest-first sort,
/// an `undefined` field omitted where `null` is kept, and strict `===` on account IDs. An exception
/// in Actual's conversion fails the whole request with `INTERNAL_ERROR`; its engine text is not
/// reproduced.
enum SimpleFINServerConversion {
    /// The bridge's HTTP answer to the account-list request.
    struct BridgeAnswer: Sendable {
        let statusCode: Int
        let body: Data
    }

    /// One account asked for, with its own `YYYY-MM-DD` start date.
    struct RequestedAccount: Sendable, Equatable {
        let id: String
        let startDate: String
    }

    /// What Actual's server does for a `/transactions` request: ask the bridge with these query
    /// items, or answer without asking.
    enum TransactionsRequest: Sendable, Equatable {
        case askBridge([URLQueryItem])
        case answer(BankSyncRawValue)
    }

    /// The query of the `/accounts` route's bridge request.
    static let accountsQuery = [URLQueryItem(name: "balances-only", value: "1")]

    /// The `/transactions` route's bridge request: from the earliest start date, to the first of
    /// next month, with pending rows, for the requested accounts. The server runs in UTC here.
    static func transactionsRequest(_ accounts: [RequestedAccount], now: Date) -> TransactionsRequest {
        // `startDate.reduce(…)` throws on an empty list, outside the bridge call's `try`.
        guard let earliest = accounts.map(\.startDate).min() else { return .answer(internalError) }
        // An unreadable date makes `toISOString` throw inside the bridge call's `try`.
        guard let start = midnight(ofDay: earliest),
              let end = firstDayOfNextMonth(after: now) else { return .answer(serverDown) }
        return .askBridge([
            URLQueryItem(name: "start-date", value: String(Int(start.timeIntervalSince1970))),
            URLQueryItem(name: "end-date", value: String(Int(end.timeIntervalSince1970))),
            URLQueryItem(name: "pending", value: "1"),
        ] + accounts.map { URLQueryItem(name: "account", value: $0.id) })
    }

    /// The `data` of the `/transactions` answer for the bridge's answer.
    static func transactionsData(_ answer: BridgeAnswer, accounts: [RequestedAccount]) -> BankSyncRawValue {
        switch results(of: answer) {
        case .forbidden:
            return invalidToken
        case .unreadable:
            return serverDown
        case .readable(let results):
            // The route converts outside its `try`, so a conversion exception reaches `handleError`.
            do {
                return try download(results, accounts: accounts)
            } catch {
                return internalError
            }
        }
    }

    /// The `data` of the `/accounts` answer: the bridge's account list as it sent it.
    static func accountsData(_ answer: BridgeAnswer) -> BankSyncRawValue {
        switch results(of: answer) {
        case .forbidden, .unreadable:
            return serverDown
        case .readable(let results):
            guard let accounts = results["accounts"] else { return .object([:]) }
            return .object(["accounts": raw(accounts)])
        }
    }

    // MARK: - Error envelopes

    private static let invalidToken = rejected(
        "INVALID_ACCESS_TOKEN",
        reason: "Invalid SimpleFIN access token.  Reset the token and re-link any broken accounts."
    )

    private static let serverDown = rejected(
        "SERVER_DOWN",
        reason: "There was an error communicating with SimpleFIN."
    )

    private static let internalError = BankSyncRawValue.object([
        "error_code": .string("INTERNAL_ERROR"),
        "error_type": .string("internal-error"),
    ])

    private static func rejected(_ code: String, reason: String) -> BankSyncRawValue {
        .object([
            "error_type": .string(code),
            "error_code": .string(code),
            "status": .string("rejected"),
            "reason": .string(reason),
        ])
    }

    // MARK: - Bridge answer (getAccounts)

    private enum Results {
        case forbidden
        case unreadable
        case readable([String: JavaScriptJSONValue])
    }

    private static func results(of answer: BridgeAnswer) -> Results {
        guard answer.statusCode != 403 else { return .forbidden }
        // `response.text()` decodes UTF-8 and drops a byte order mark.
        var text = String(decoding: answer.body, as: UTF8.self)
        if text.unicodeScalars.first == "\u{FEFF}" {
            text.unicodeScalars.removeFirst()
        }
        switch JavaScriptJSONValue.parse(text) {
        case .object(let results):
            return .readable(results)
        case .array:
            // An array has none of the properties the routes read.
            return .readable([:])
        default:
            // Not JSON, or a value `results.errors = …` cannot be set on.
            return .unreadable
        }
    }

    /// A JavaScript exception inside the conversion.
    private struct ConversionException: Error {}

    // MARK: - getAccountResponse

    private static func download(
        _ results: [String: JavaScriptJSONValue],
        accounts: [RequestedAccount]
    ) throws -> BankSyncRawValue {
        var response: [String: BankSyncRawValue] = [:]
        var errors: [String: [BankSyncRawValue]] = [:]
        for requested in accounts {
            let start = milliseconds(ofStartDate: requested.startDate)
            // A repeated ID takes the later request's answer.
            response[requested.id] = try accountResponse(
                results, accountID: requested.id, start: start, errors: &errors
            )
        }
        if !errors.isEmpty {
            response["errors"] = .object(errors.mapValues(BankSyncRawValue.array))
        }
        return .object(response)
    }

    /// Nil for an account the bridge did not list (`ACCOUNT_MISSING`).
    private static func accountResponse(
        _ results: [String: JavaScriptJSONValue],
        accountID: String,
        start: Double,
        errors: inout [String: [BankSyncRawValue]]
    ) throws -> BankSyncRawValue? {
        guard let account = try find(accountID, in: results["accounts"]) else {
            errors[accountID, default: []].append(accountError(
                "ACCOUNT_MISSING",
                reason: "The account \"\(accountID)\" was not found. Try unlinking and relinking the account."
            ))
            try requireOrganizations(of: results["accounts"])
            return nil
        }
        if try needsAttention(account, notices: results["errors"]) {
            errors[accountID, default: []].append(accountError(
                "ACCOUNT_NEEDS_ATTENTION",
                reason: "The account needs your attention at <a href=\"https://bridge.simplefin.org/auth/login\">SimpleFIN</a>."
            ))
        }

        guard case .string(let balance)? = property(account, "balance") else { throw ConversionException() }
        let startingBalance = parseInt(removingFirstPoint(balance))
        let balanceDay = try day(milliseconds: number(property(account, "balance-date")) * 1_000)
        let balances = ["expected", "interimAvailable"].map { type -> BankSyncRawValue in
            var amount: [String: BankSyncRawValue] = ["amount": .string(balance)]
            amount["currency"] = property(account, "currency").map(raw)
            return .object([
                "balanceAmount": .object(amount),
                "balanceType": .string(type),
                "referenceDate": .string(balanceDay),
            ])
        }

        let rows = try transactionRows(property(account, "transactions"), start: start)
        return .object([
            "balances": .array(balances),
            "startingBalance": startingBalance.map { .int(Int64($0)) } ?? .null,
            "transactions": .object([
                "all": .array(newestFirst(rows)),
                "booked": .array(newestFirst(rows.filter(\.booked))),
                "pending": .array(newestFirst(rows.filter { !$0.booked })),
            ]),
        ])
    }

    private static func accountError(_ code: String, reason: String) -> BankSyncRawValue {
        .object([
            "error_type": .string(code),
            "error_code": .string(code),
            "reason": .string(reason),
        ])
    }

    /// `!results?.accounts || results.accounts.find(a => a.id === accountId)`. A falsy account list
    /// gives `true`, which has no properties.
    private static func find(
        _ accountID: String,
        in accounts: JavaScriptJSONValue?
    ) throws -> JavaScriptJSONValue? {
        guard isTruthy(accounts) else { return .bool(true) }
        guard case .array(let list)? = accounts else { throw ConversionException() }
        for element in list {
            guard element != .null else { throw ConversionException() }
            if case .string(let id)? = property(element, "id"), JavaScriptText.identical(id, accountID) {
                return element
            }
        }
        return nil
    }

    /// Logging a missing account reads `a.org.name` of every listed account.
    private static func requireOrganizations(of accounts: JavaScriptJSONValue?) throws {
        guard case .array(let list)? = accounts else { return }
        for element in list {
            try requireValue(property(element, "org"))
        }
    }

    /// A bridge notice saying the account's connection may need attention. Notices are read only as
    /// far as the first match.
    private static func needsAttention(
        _ account: JavaScriptJSONValue,
        notices: JavaScriptJSONValue?
    ) throws -> Bool {
        guard case .array(let list)? = notices else { throw ConversionException() }
        for notice in list {
            guard notice != .null else { throw ConversionException() }
            let organization = property(account, "org")
            try requireValue(organization)
            guard case .string(let text) = notice else { throw ConversionException() }
            let name = string(organization.flatMap { property($0, "name") })
            if text.unicodeScalars.starts(with: "Connection to \(name) may need attention".unicodeScalars) {
                return true
            }
        }
        return false
    }

    private struct Row {
        let value: BankSyncRawValue
        let booked: Bool
        let sortOrder: Double
    }

    private static func transactionRows(_ transactions: JavaScriptJSONValue?, start: Double) throws -> [Row] {
        let elements: [JavaScriptJSONValue]
        switch transactions {
        case .array(let list):
            elements = list
        case .string(let text):
            // `for…of` walks a string's characters.
            elements = text.unicodeScalars.map { .string(String($0)) }
        default:
            throw ConversionException()
        }
        var rows: [Row] = []
        for element in elements {
            guard element != .null else { throw ConversionException() }
            let pending = property(element, "pending")
            let isPending: Bool
            if let pending, pending != .null {
                isPending = isTruthy(pending)
            } else {
                isPending = property(element, "posted") == .number(0)
            }
            let dateToUse = property(element, isPending ? "transacted_at" : "posted")
            let instant = timeClip(number(dateToUse) * 1_000)
            // An unreadable date compares false here and fails at `getDate` below.
            if instant < start { continue }

            var row: [String: BankSyncRawValue] = [
                "booked": .bool(!isPending),
                "date": .string(try day(milliseconds: instant)),
            ]
            row["sortOrder"] = dateToUse.map(raw)
            row["payeeName"] = property(element, "payee").map(raw)
            row["notes"] = property(element, "description").map(raw)
            var amount: [String: BankSyncRawValue] = ["currency": .string("USD")]
            amount["amount"] = property(element, "amount").map(raw)
            row["transactionAmount"] = .object(amount)
            row["transactionId"] = property(element, "id").map(raw)
            for (source, target) in [("transacted_at", "transactedDate"), ("posted", "postedDate")] {
                let value = property(element, source)
                guard isTruthy(value) else { continue }
                row[target] = .string(try day(milliseconds: number(value) * 1_000))
            }
            rows.append(Row(value: .object(row), booked: !isPending, sortOrder: number(dateToUse)))
        }
        return rows
    }

    /// `sort((a, b) => b.sortOrder - a.sortOrder)`, which is stable.
    private static func newestFirst(_ rows: [Row]) -> [BankSyncRawValue] {
        rows.enumerated()
            .sorted { left, right in
                left.element.sortOrder == right.element.sortOrder
                    ? left.offset < right.offset
                    : left.element.sortOrder > right.element.sortOrder
            }
            .map(\.element.value)
    }

    // MARK: - Dates

    /// The first day of the month after `now`'s, at midnight UTC.
    private static func firstDayOfNextMonth(after now: Date) -> Date? {
        let today = ActualDateOnly.dayID(from: now, timeZone: ActualDateOnly.utc)
        let next = YearMonth.shiftedID(String(today.prefix(7)), by: 1)
        return midnight(ofDay: "\(next)-01")
    }

    /// `new Date("YYYY-MM-DD")`: midnight UTC of a real calendar day, nil for anything else
    /// (`new Date("2026-02-31")` is an invalid date, where `ActualDateOnly.lenientDate` rolls on).
    private static func midnight(ofDay day: String) -> Date? {
        guard ActualDateOnly.date(from: day, timeZone: ActualDateOnly.utc) != nil else { return nil }
        return ActualDateOnly.lenientDate(fromDayID: day, calendar: ActualDateOnly.calendar(timeZone: ActualDateOnly.utc))
    }

    /// `new Date(startDate)` of a `YYYY-MM-DD` day; NaN when it is not one.
    private static func milliseconds(ofStartDate day: String) -> Double {
        midnight(ofDay: day).map { $0.timeIntervalSince1970 * 1_000 } ?? .nan
    }

    /// `TimeClip`: the instant a `Date` holds, or NaN outside its range.
    private static func timeClip(_ milliseconds: Double) -> Double {
        guard milliseconds.isFinite, abs(milliseconds) <= 8.64e15 else { return .nan }
        return milliseconds.rounded(.towardZero) + 0
    }

    /// `new Date(milliseconds).toISOString().split('T')[0]`, which throws for an invalid date.
    private static func day(milliseconds: Double) throws -> String {
        let instant = timeClip(milliseconds)
        guard !instant.isNaN else { throw ConversionException() }
        return ActualDateOnly.dayID(from: Date(timeIntervalSince1970: instant / 1_000), timeZone: ActualDateOnly.utc)
    }

    // MARK: - JavaScript values

    /// A property read on a JSON value; nil is `undefined`.
    private static func property(_ value: JavaScriptJSONValue, _ key: String) -> JavaScriptJSONValue? {
        guard case .object(let members) = value else { return nil }
        return members[key]
    }

    /// Reading a property of `undefined` or `null` throws.
    private static func requireValue(_ value: JavaScriptJSONValue?) throws {
        guard let value, value != .null else { throw ConversionException() }
    }

    private static func isTruthy(_ value: JavaScriptJSONValue?) -> Bool {
        switch value {
        case nil, .null: false
        case .bool(let flag): flag
        case .number(let number): number != 0 && !number.isNaN
        case .string(let text): !text.isEmpty
        case .array, .object: true
        }
    }

    /// `Number(value)`.
    private static func number(_ value: JavaScriptJSONValue?) -> Double {
        switch value {
        case nil, .object: .nan
        case .null: 0
        case .bool(let flag): flag ? 1 : 0
        case .number(let number): number
        case .string(let text): number(ofText: text)
        case .array: number(ofText: string(value))
        }
    }

    private static func number(ofText text: String) -> Double {
        let trimmed = JavaScriptText.trim(text)
        if trimmed.isEmpty { return 0 }
        for (prefix, radix) in [("0x", 16), ("0o", 8), ("0b", 2)] where trimmed.lowercased().hasPrefix(prefix) {
            return UInt64(trimmed.dropFirst(2), radix: radix).map(Double.init) ?? .nan
        }
        let decimal = #"^[+-]?(Infinity|([0-9]+(\.[0-9]*)?|\.[0-9]+)([eE][+-]?[0-9]+)?)$"#
        guard trimmed.range(of: decimal, options: .regularExpression) != nil else { return .nan }
        return JavaScriptText.parseFloat(Array(trimmed.unicodeScalars))
    }

    /// `String(value)`, as a template literal coerces it.
    private static func string(_ value: JavaScriptJSONValue?) -> String {
        switch value {
        case nil: "undefined"
        case .null: "null"
        case .bool(let flag): flag ? "true" : "false"
        case .number(let number): JavaScriptText.numberToString(number)
        case .string(let text): text
        case .array(let elements): elements.map { $0 == .null ? "" : string($0) }.joined(separator: ",")
        case .object: "[object Object]"
        }
    }

    /// `balance.replace('.', '')`: only the first point.
    private static func removingFirstPoint(_ text: String) -> String {
        guard let point = text.unicodeScalars.firstIndex(of: ".") else { return text }
        var scalars = text.unicodeScalars
        scalars.remove(at: point)
        return String(scalars)
    }

    /// `parseInt(text)` without a radix: a `0x` prefix reads base 16, else base 10.
    private static func parseInt(_ text: String) -> Int? {
        var body = Substring(text).unicodeScalars.drop(while: JavaScriptText.isWhitespace)[...]
        var negative = false
        if let sign = body.first, sign == "-" || sign == "+" {
            negative = sign == "-"
            body = body.dropFirst()
        }
        guard body.starts(with: "0x".unicodeScalars) || body.starts(with: "0X".unicodeScalars) else {
            return JavaScriptText.parseInt(text)
        }
        let digits = body.dropFirst(2).prefix { Character($0).isHexDigit && $0.isASCII }
        guard let value = Int(JavaScriptText.string(digits), radix: 16) else { return nil }
        return negative ? -value : value
    }

    /// The value as `JSON.stringify` writes it back.
    private static func raw(_ value: JavaScriptJSONValue) -> BankSyncRawValue {
        switch value {
        case .null: .null
        case .bool(let flag): .bool(flag)
        case .string(let text): .string(text)
        case .array(let elements): .array(elements.map(raw))
        case .object(let members): .object(members.mapValues(raw))
        case .number(let number):
            if !number.isFinite {
                .null
            } else if let whole = Int64(exactly: number) {
                .int(whole)
            } else {
                .number(number)
            }
        }
    }
}
