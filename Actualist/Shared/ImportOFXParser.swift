import Foundation

/// Actual v26.12.0, ofx2json.ts and parse-file.ts. OFX and QFX share the
/// same wire format. Rules and matching run on the resulting review rows.
enum ImportOFXParser {
    static func rows(
        from data: Data, settings: ImportSettings, maxRows: Int
    ) throws -> [TransactionCSVImportRow] {
        try Task.checkCancellation()
        guard data.count <= TransactionCSVImportLimits.maxFileBytes else {
            throw TransactionCSVImportError.fileTooLarge
        }
        let transactions = try ImportOFXDocument.transactions(in: decodeOfxBytes(data), maxRows: maxRows)
        var rows: [TransactionCSVImportRow] = []
        for (index, transaction) in transactions.enumerated() {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            let line = index + 1
            let date = try postedDate(transaction["DTPOSTED"], line: line)
            if let start = settings.startDate, date < start { continue }

            let amount = parseOfxAmount(transaction["TRNAMT"])
            guard let cents = ImportAmountParsing.checkedMinorUnits(amount ?? 0) else {
                throw TransactionCSVImportError.invalidRow(line: line, reason: .amountOutOfRange)
            }
            let name = html2Plain(transaction["NAME"])
            let memo = html2Plain(transaction["MEMO"])
            let payeeSource = settings.swapPayeeAndMemo ? memo : name
            let memoSource = settings.swapPayeeAndMemo ? name : memo
            let fallback = payeeSource.isEmpty && settings.fallbackMissingPayeeToMemo
            let payee = fallback ? memoSource : payeeSource
            rows.append(TransactionCSVImportRow(
                id: "ofx-row-\(line)", sourceLine: line, dateText: date,
                amountMinorUnits: cents, payeeName: payee,
                notes: settings.importNotes && !fallback && !memoSource.isEmpty ? memoSource : nil,
                categoryName: nil, cleared: settings.clearTransactions,
                importedID: transaction["FITID"], statementPayee: payee.isEmpty ? nil : payee,
                amountWarning: amount == nil ? .unreadable : nil
            ))
        }
        // getImportPreview sorts newest first, with equal days in file order.
        try Task.checkCancellation()
        rows.sort { $0.dateText > $1.dateText }
        try Task.checkCancellation()
        return rows
    }

    /// decodeOfxBytes uses an ASCII header in the first 2048 bytes. Both
    /// latin1 labels resolve to the WHATWG Windows-1252 decoder.
    private static func decodeOfxBytes(_ data: Data) throws -> String {
        let preview = try ImportFileDecoding.decode(Array(data.prefix(2048)), encoding: "latin1")
        let lines = preview.split { "\r\n\u{2028}\u{2029}".unicodeScalars.contains($0) }
        func field(_ key: String) -> String? {
            let prefix = key.unicodeScalars
            guard let line = lines.first(where: { $0.count > prefix.count && $0.starts(with: prefix) }) else {
                return nil
            }
            return JavaScriptText.trim(JavaScriptText.string(line.dropFirst(prefix.count))).uppercased()
        }
        let windows = field("ENCODING:") != "UTF-8" && ["1252", "8859-1"].contains(field("CHARSET:") ?? "")
        return JavaScriptText.string(try ImportFileDecoding.decode(Array(data), encoding: windows ? "windows-1252" : "utf-8"))
    }

    /// mapOfxTransaction reads the posted calendar day without applying the
    /// time or offset suffix. The JS Date constructor rolls out-of-range
    /// months/days and maps years 0...99 onto 1900...1999.
    private static func postedDate(_ raw: String?, line: Int) throws -> String {
        guard let raw, !raw.isEmpty else {
            throw TransactionCSVImportError.invalidRow(line: line, reason: .missingDate)
        }
        let digits = Array(raw.utf16.prefix(8))
        func component(_ start: Int, _ end: Int) -> Int? {
            let slice = digits.dropFirst(start).prefix(end - start)
            let text = JavaScriptText.trim(String(decoding: slice, as: UTF16.self))
            return text.isEmpty ? 0 : Int(text)
        }
        guard let year = component(0, 4), let month = component(4, 6), let day = component(6, 8) else {
            throw TransactionCSVImportError.unreadableStatement
        }
        let fullYear = (0...99).contains(year) ? year + 1900 : year
        let iso = PackedDate.iso(year: fullYear, month: month, day: day)
        guard let date = ActualDateOnly.lenientDate(fromDayID: iso) else {
            throw TransactionCSVImportError.unreadableStatement
        }
        return ActualDateOnly.dayID(from: date, timeZone: ActualDateOnly.utc)
    }

    /// parseOfxAmount receives a string, unlike parseAmountFields which
    /// receives its numeric result. Only the first decimal mark survives.
    private static func parseOfxAmount(_ raw: String?) -> Double? {
        guard let raw else { return nil }
        let text = JavaScriptText.trim(raw).unicodeScalars
        let commaDecimal = !text.contains(".")
        var cleaned: [Unicode.Scalar] = []
        if text.first == "(" && text.last == ")" { cleaned.append("-") }
        var hasDecimal = false
        for scalar in text {
            if JavaScriptText.isDigit(scalar) || scalar == "-" {
                cleaned.append(scalar)
            } else if !hasDecimal && (scalar == "." || (commaDecimal && scalar == ",")) {
                cleaned.append(".")
                hasDecimal = true
            }
        }
        let amount = JavaScriptText.parseFloat(cleaned)
        return amount.isNaN ? nil : amount
    }

    /// html2Plain runs after XML decoding, only on names and memos.
    private static func html2Plain(_ value: String?) -> String {
        guard let value, value.contains("&") else { return value ?? "" }
        return value.replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&(?:amp|#038);", with: "&", options: .regularExpression)
    }
}
