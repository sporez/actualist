import Foundation

/// The fields read by Actual v26.12.0 xmlcamt2json.ts. Bound the XML depth
/// and count entries and their expanded transactions before date filtering.
final class ImportCAMTDocument: NSObject, XMLParserDelegate {
    struct Amount {
        let text: String
        let currency: String?
    }

    struct Entry {
        var currency: String?
        var amount: String?
        var direction: String?
        var valueDay = ""
        var bookingDay = ""
        var duplicateDay = false
        var bankID: String?
        var information = ""
        var reference = ""
        var details: [Detail] = []
    }

    struct Detail {
        var transactionAmount: Amount?
        var directAmount: Amount?
        var direction: String?
        var creditor: String?
        var debtor: String?
        var remittance: String?
    }

    private var remaining: Int
    private var entries: [Entry] = []
    private var entry = Entry()
    private var detail = Detail()
    private var detailGroups = 0
    private var path: [String] = []
    private var entryDepth: Int?
    private var dateFields: Set<[String]> = []
    private var text = ""
    private var isLeaf = false
    private var currency: String?
    private var failure: TransactionCSVImportError?
    private var finished = false

    private init(maxRows: Int) {
        remaining = maxRows
    }

    static func entries(in data: Data, maxRows: Int) throws -> [Entry] {
        try Task.checkCancellation()
        guard data.count <= TransactionCSVImportLimits.maxFileBytes else {
            throw TransactionCSVImportError.fileTooLarge
        }
        let xml = try decodedXML(data)
        guard !xml.utf8.contains(0), !xml.contains("<!DOCTYPE"), !xml.contains("<!ENTITY") else {
            throw TransactionCSVImportError.unreadableCAMT
        }
        try Task.checkCancellation()
        let reader = ImportCAMTDocument(maxRows: maxRows)
        let parser = XMLParser(data: Data(xml.utf8))
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = reader
        let success = parser.parse()
        try Task.checkCancellation()
        if let failure = reader.failure { throw failure }
        guard success, reader.finished, reader.path.isEmpty else {
            throw TransactionCSVImportError.unreadableCAMT
        }
        return reader.entries
    }

    /// decodeXmlContent inspects the first 500 bytes and falls back to UTF-8.
    /// Rewrite the declaration so XMLParser won't decode the UTF-8 bytes twice.
    private static func decodedXML(_ data: Data) throws -> String {
        let header = try ImportFileDecoding.decode(Array(data.prefix(500)), encoding: "latin1")
        let preview = JavaScriptText.string(header)
        let pattern = #"(?i)encoding\s*=\s*["'][^"']+["']"#
        let match = preview.range(of: pattern, options: .regularExpression)
        let bytes = Array(data)
        guard let match, let quote = preview[match].firstIndex(where: { $0 == "\"" || $0 == "'" }) else {
            return JavaScriptText.string(try ImportFileDecoding.decode(bytes, encoding: "utf-8"))
        }
        let label = String(preview[quote..<match.upperBound].dropFirst().dropLast())
        let scalars: [Unicode.Scalar]
        do {
            scalars = try ImportFileDecoding.decode(bytes, encoding: label)
        } catch ImportFileDecoding.DecodingError.unsupportedEncoding {
            scalars = try ImportFileDecoding.decode(bytes, encoding: "utf-8")
        }
        var xml = JavaScriptText.string(scalars)
        if xml.hasPrefix("<?xml"), let end = xml.range(of: "?>"),
           let encoding = xml[..<end.lowerBound].range(of: pattern, options: .regularExpression) {
            xml.replaceSubrange(encoding, with: "encoding=\"UTF-8\"")
        }
        return xml
    }

    func parser(
        _ parser: XMLParser, didStartElement element: String, namespaceURI: String?,
        qualifiedName: String?, attributes: [String: String]
    ) {
        guard !Task.isCancelled else { return parser.abortParsing() }
        guard path.count < 64 else { return reject(parser, .unreadableCAMT) }
        path.append(element)
        if element == "Ntry" {
            guard entryDepth == nil else { return reject(parser, .unreadableCAMT) }
            guard remaining > 0 else { return reject(parser, .tooManyRows) }
            remaining -= 1
            entryDepth = path.count
            detailGroups = 0
            dateFields.removeAll(keepingCapacity: true)
        }
        guard let entryDepth else { return }
        let relative = path.dropFirst(entryDepth)
        if relative.elementsEqual(["NtryDtls"]) {
            // Repeated NtryDtls is an array in xml2js. Only a single group
            // has a TxDtls property that can expand a batch.
            detailGroups += 1
            if detailGroups > 1 { entry.details.removeAll() }
        } else if relative.elementsEqual(["NtryDtls", "TxDtls"]), detailGroups == 1, !entry.details.isEmpty {
            guard remaining > 0 else { return reject(parser, .tooManyRows) }
            remaining -= 1
        }
        isLeaf = true
        currency = attributes["Ccy"]
        text = ""
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if isLeaf { text.append(string) }
    }

    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        if isLeaf { text.append(String(decoding: data, as: UTF8.self)) }
    }

    func parser(
        _ parser: XMLParser, didEndElement element: String, namespaceURI: String?, qualifiedName: String?
    ) {
        guard path.last == element else { return reject(parser, .unreadableCAMT) }
        defer {
            path.removeLast()
            isLeaf = false
        }
        guard let entryDepth else { return }
        let relative = path.dropFirst(entryDepth)
        if relative.isEmpty {
            entries.append(entry)
            entry = Entry()
            self.entryDepth = nil
        } else if relative.elementsEqual(["NtryDtls", "TxDtls"]), detailGroups == 1 {
            entry.details.append(detail)
            detail = Detail()
        } else if isLeaf {
            readField(relative)
        }
    }

    private func readField(_ field: ArraySlice<String>) {
        // xml2js exposes Amt._ only for a text element with attributes (Ccy).
        if field.starts(with: ["NtryDtls", "TxDtls"]), detailGroups == 1 {
            let nested = field.dropFirst(2)
            let amount = Amount(text: text, currency: currency)
            let ambiguous = Amount(text: "", currency: nil)
            if nested.elementsEqual(["AmtDtls", "TxAmt", "Amt"]) {
                detail.transactionAmount = detail.transactionAmount == nil ? amount : ambiguous
            } else if nested.elementsEqual(["Amt"]) {
                detail.directAmount = detail.directAmount == nil ? amount : ambiguous
            } else if nested.elementsEqual(["CdtDbtInd"]) {
                detail.direction = detail.direction == nil ? text : ""
            } else if nested.last == "Nm" {
                if nested.starts(with: ["RltdPties", "Cdtr"]), detail.creditor == nil { detail.creditor = text }
                if nested.starts(with: ["RltdPties", "Dbtr"]), detail.debtor == nil { detail.debtor = text }
            } else if nested.elementsEqual(["RmtInf", "Ustrd"]) {
                if detail.remittance == nil { detail.remittance = text }
                else { detail.remittance?.append(" " + text) }
            }
            return
        }
        // Never let a second amount, direction or date silently override
        // the first. Preserve the error until we know the expanded row number.
        let key = Array(field)
        if key.count == 2, key[0] == "ValDt" || key[0] == "BookgDt",
           key[1] == "Dt" || key[1] == "DtTm", !dateFields.insert(key).inserted {
            entry.duplicateDay = true
        }
        switch key {
        case ["Amt"]:
            entry.amount = entry.amount == nil && currency != nil ? text : ""
            entry.currency = currency
        case ["CdtDbtInd"]: entry.direction = entry.direction == nil ? text : ""
        case ["AcctSvcrRef"]: entry.bankID = text.isEmpty ? nil : text
        case ["AddtlNtryInf"]: entry.information = text
        case ["NtryRef"]: entry.reference = text
        case ["ValDt", "DtTm"]: entry.valueDay = String(text.prefix(10))
        case ["ValDt", "Dt"] where entry.valueDay.isEmpty: entry.valueDay = text
        case ["BookgDt", "DtTm"]: entry.bookingDay = String(text.prefix(10))
        case ["BookgDt", "Dt"] where entry.bookingDay.isEmpty: entry.bookingDay = text
        default: break
        }
    }

    func parser(_ parser: XMLParser, parseErrorOccurred parseError: any Error) {
        if failure == nil { failure = .unreadableCAMT }
    }

    func parserDidEndDocument(_ parser: XMLParser) {
        finished = true
    }

    private func reject(_ parser: XMLParser, _ error: TransactionCSVImportError) {
        failure = error
        parser.abortParsing()
    }
}
