import Foundation

/// Actual v26.12.0 ofx2json.ts. Keep only statement fields at the supported
/// paths instead of materializing an XML tree for the entire untrusted file.
final class ImportOFXDocument: NSObject, XMLParserDelegate {
    private enum Family: String {
        case bank = "BANKMSGSRSV1"
        case card = "CREDITCARDMSGSRSV1"
        case investment = "INVSTMTMSGSRSV1"

        var path: [String] {
            switch self {
            case .bank: ["OFX", rawValue, "STMTTRNRS", "STMTRS", "BANKTRANLIST"]
            case .card: ["OFX", rawValue, "CCSTMTTRNRS", "CCSTMTRS", "BANKTRANLIST"]
            case .investment: ["OFX", rawValue, "INVSTMTTRNRS", "INVSTMTRS", "INVTRANLIST", "INVBANKTRAN"]
            }
        }
    }

    private let maxRows: Int
    private var stack: [String] = []
    private var family: Family?
    private var rowParent: [String] = []
    private var rows: [[String: String]] = []
    private var row: [String: String] = [:]
    private var readingRow = false
    private var field: String?
    private var text = ""
    private var investmentCount = 0
    private var malformedInvestment = false
    private var syntaxError = false
    private var failure: TransactionCSVImportError?
    private var finished = false

    private init(maxRows: Int) {
        self.maxRows = maxRows
    }

    static func transactions(in source: String, maxRows: Int) throws -> [[String: String]] {
        try Task.checkCancellation()
        guard !source.contains("<!DOCTYPE"), !source.contains("<!ENTITY") else {
            throw TransactionCSVImportError.unreadableStatement
        }
        guard let root = source.range(of: #"<OFX\s?>"#, options: .regularExpression) else {
            // ofx2json returns no rows for unrelated text. Distinguish a
            // partial or malformed root from a document with no OFX body.
            if source.contains("<OFX") || source.contains("</OFX") {
                throw TransactionCSVImportError.unreadableStatement
            }
            return []
        }
        let content = "<OFX>" + source[root.upperBound...]
        if let rows = try ImportOFXDocument(maxRows: maxRows).parse(content) { return rows }
        // A failed XML pass may already have emitted rows. Start fresh and
        // retry only syntax failures, never cancellation or policy failures.
        let repaired = try sgml2Xml(content)
        guard !repaired.contains("<!DOCTYPE"), !repaired.contains("<!ENTITY"),
              let rows = try ImportOFXDocument(maxRows: maxRows).parse(repaired) else {
            throw TransactionCSVImportError.unreadableStatement
        }
        return rows
    }

    private func parse(_ xml: String) throws -> [[String: String]]? {
        try Task.checkCancellation()
        let parser = XMLParser(data: Data(xml.utf8))
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = self
        let success = parser.parse()
        try Task.checkCancellation()
        if let failure { throw failure }
        guard success, !syntaxError, finished, stack.isEmpty else { return nil }
        if malformedInvestment { throw TransactionCSVImportError.unreadableStatement }
        return rows
    }

    /// sgml2Xml strips dots in tag names and closes scalar leaves with text.
    /// Scan once rather than repeatedly searching the rest of a long line.
    /// Never synthesize a close for a truncated statement or document.
    private static func sgml2Xml(_ xml: String) throws -> String {
        guard xml.contains("</OFX>") else { throw TransactionCSVImportError.unreadableStatement }
        var remaining = xml.unicodeScalars[...]
        var output = ""
        output.reserveCapacity(xml.utf8.count)
        var pendingClose: String?
        while !remaining.isEmpty {
            try Task.checkCancellation()
            guard remaining.first == "<", let end = remaining.firstIndex(of: ">") else {
                throw TransactionCSVImportError.unreadableStatement
            }
            let tag = JavaScriptText.string(remaining[..<end].dropFirst().filter { $0 != "." })
            remaining = remaining[remaining.index(after: end)...]
            if tag != pendingClose {
                output.append("<")
                output.append(tag)
                output.append(">")
            }
            pendingClose = nil
            let next = remaining.firstIndex(of: "<") ?? remaining.endIndex
            let value = JavaScriptText.trim(String(remaining[..<next]))
            remaining = remaining[next...]
            // A blank SGML date is still a leaf. Preserve it so the row
            // reports a missing posting date instead of a generic XML error.
            guard !value.isEmpty || tag == "DTPOSTED" else { continue }
            output.append(value.replacingOccurrences(of: "&", with: "&amp;"))
            if !tag.isEmpty && tag.unicodeScalars.allSatisfy(JavaScriptText.isWordCharacter) {
                pendingClose = "/" + tag
                output.append("</\(tag)>")
            }
        }
        return output
    }

    func parser(
        _ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
        qualifiedName: String?, attributes: [String: String]
    ) {
        guard !Task.isCancelled else { return parser.abortParsing() }
        // OFX 1.x omits leaf closing tags, so even a flat statement can
        // look deeply nested in the first pass. Bound both passes equally.
        if stack.count >= 64 || field != nil {
            syntaxError = true
            return parser.abortParsing()
        }
        if stack.count == 1, let next = Family(rawValue: element) {
            select(next)
        } else if family == .investment, element == "INVBANKTRAN", stack.elementsEqual(rowParent.dropLast()) {
            investmentCount += 1
        } else if element == "STMTTRN", stack == rowParent {
            guard rows.count < maxRows else { return reject(parser, .tooManyRows) }
            readingRow = true
        } else if readingRow, stack.count == rowParent.count + 1,
                  ["DTPOSTED", "TRNAMT", "FITID", "NAME", "MEMO"].contains(element) {
            guard row[element] == nil, attributes.isEmpty else {
                return reject(parser, .unreadableStatement)
            }
            field = element
            text = ""
        }
        stack.append(element)
    }

    /// getStmtTrn prefers the card branch, then investment, then bank.
    private func select(_ next: Family) {
        if family == .card || (family == .investment && next == .bank) { return }
        if next != family {
            family = next
            rowParent = next.path
            rows.removeAll()
            malformedInvestment = false
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if field != nil { text.append(string) }
    }

    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        if field != nil { text.append(String(decoding: data, as: UTF8.self)) }
    }

    func parser(
        _ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?
    ) {
        guard stack.popLast() == element else {
            syntaxError = true
            return parser.abortParsing()
        }
        if let field, element == field {
            row[field] = JavaScriptText.trim(text)
            self.field = nil
        } else if readingRow, element == "STMTTRN", stack == rowParent {
            rows.append(row)
            row = [:]
            readingRow = false
        } else if family == .investment, element == "INVTRANLIST", stack.elementsEqual(rowParent.dropLast(2)) {
            // getInvStmtTrn calls flatMap on INVBANKTRAN. xml2js returns an
            // object instead of an array for a single entry, so Actual fails.
            if investmentCount == 1 { malformedInvestment = true }
            investmentCount = 0
        }
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: any Error) {
        syntaxError = true
    }

    func parserDidEndDocument(_ parser: XMLParser) {
        finished = true
    }

    private func reject(_ parser: XMLParser, _ error: TransactionCSVImportError) {
        failure = error
        parser.abortParsing()
    }
}
