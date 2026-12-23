import Foundation

/// Actual v26.12.0, qif2json.ts and parse-file.ts. QIF records carry field
/// codes instead of column names. The import modal still resolves dates and
/// applies amount options before sending transactions to the shared matcher.
enum ImportQIFParser {
    static func prepare(
        from data: Data, settings: ImportSettings, generation: Int, maxRows: Int
    ) throws -> (rows: [TransactionCSVImportRow], configuration: TransactionCSVConfiguration) {
        try Task.checkCancellation()
        guard data.count <= TransactionCSVImportLimits.maxFileBytes else {
            throw TransactionCSVImportError.fileTooLarge
        }
        let records = try records(in: data, maxRows: maxRows)
        let firstDate = records.first?.date
        let format = settings.dateFormat {
            ImportDateParsing.initialDateFormat(rowCount: records.count, firstDateValue: firstDate, hasDateColumn: true)
        }
        var resolved = settings
        resolved.savedDateFormat = format.rawValue
        func configuration(_ date: String?, problem: String? = nil) -> TransactionCSVConfiguration {
            let sample = date.map { ImportSourceRow(entries: [.init(key: "date", value: $0)]) }
            return .init(settings: resolved, sample: sample, problem: problem, sessionGeneration: generation)
        }

        let modes = ImportAmountParsing.AmountModes(flipAmount: settings.flipAmount, multiplier: settings.multiplier)
        var rows: [TransactionCSVImportRow] = []
        for (index, record) in records.enumerated() {
            if index.isMultiple(of: 256) { try Task.checkCancellation() }
            guard let date = ImportDateParsing.parseDate(record.date, format: format) else {
                let error = TransactionCSVImportError.invalidRow(
                    line: record.line, reason: .unparseableDate(text: record.date ?? "", format: format)
                )
                throw TransactionCSVImportError.needsSettings(configuration(record.date, problem: error.message))
            }
            if let start = settings.startDate, date < start { continue }

            let payee = settings.swapPayeeAndMemo ? record.memo : record.payee
            let memo = settings.swapPayeeAndMemo ? record.payee : record.memo
            let fallback = settings.swapPayeeAndMemo && payee.isEmpty
            let name = JavaScriptText.trim(fallback ? memo : payee)
            let category = record.subcategory.isEmpty ? record.category : record.subcategory
            rows.append(TransactionCSVImportRow(
                id: "qif-row-\(record.line)", sourceLine: record.line, dateText: date,
                amountMinorUnits: try ImportAmountParsing.minorUnits(MappedImportRow(amount: record.amount), modes: modes, line: record.line),
                payeeName: name,
                notes: settings.importNotes && !fallback && !memo.isEmpty ? memo : nil,
                categoryName: category.isEmpty ? nil : category,
                cleared: settings.clearTransactions, importedID: nil, statementPayee: name.isEmpty ? nil : name
            ))
        }
        try Task.checkCancellation()
        rows.sort { $0.dateText > $1.dateText }
        try Task.checkCancellation()
        return (rows, configuration(firstDate))
    }

    private struct Record {
        let line: Int
        var date: String?
        var amount: String?
        var payee = ""
        var memo = ""
        var category = ""
        var subcategory = ""
        var hasFields = false

        mutating func read(_ detail: String) throws {
            let scalars = detail.unicodeScalars
            guard let code = scalars.first else { throw TransactionCSVImportError.unreadableQIF }
            let value = scalars.dropFirst()
            switch code {
            case "D": date = String(value)
            case "T": amount = String(value)
            case "P": payee = String(value).replacingOccurrences(of: "&amp;", with: "&")
            case "M": memo = String(value)
            case "L":
                let parts = value.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
                category = String(parts[0])
                // A second L without a colon leaves the previous subcategory in place.
                if parts.count > 1 { subcategory = String(parts[1]) }
            case "U", "S", "E":
                // U duplicates T. Split details only attach to a transaction at $.
                return
            case "N", "A", "C", "$":
                // parseQIF imports the total and drops check numbers, addresses,
                // cleared flags and split divisions.
                break
            default:
                throw TransactionCSVImportError.unreadableQIF
            }
            hasFields = true
        }
    }

    private static func records(in data: Data, maxRows: Int) throws -> [Record] {
        var records: [Record] = []
        var record = Record(line: 1)
        func finishRecord() throws {
            // Bound input before parseQIF drops missing dates and unreadable amounts.
            guard record.line <= maxRows else { throw TransactionCSVImportError.tooManyRows }
            if let text = record.amount { try ImportAmountParsing.validateMagnitude(text, line: record.line) }
            if record.date != nil, let amount = record.amount, ImportAmountParsing.looselyParseAmount(amount) != nil {
                records.append(record)
            }
            record = Record(line: record.line + 1)
        }

        // Split on LF before trimming, just like split('\n').filter(Boolean).
        // Scan incrementally so even a file full of newlines has bounded storage.
        var needsHeader = true
        var start = data.startIndex
        while start < data.endIndex {
            try Task.checkCancellation()
            let end = data[start...].firstIndex(of: 0x0A) ?? data.endIndex
            let bytes = data[start..<end]
            start = end == data.endIndex ? end : data.index(after: end)
            guard !bytes.isEmpty else { continue }
            let line = JavaScriptText.trim(String(decoding: bytes, as: UTF8.self))
            if needsHeader {
                // /!Type:([^$]*)$/ can start inside the first line.
                guard let marker = line.range(of: "!Type:", options: [.literal, .backwards]),
                      !line[marker.upperBound...].unicodeScalars.contains("$") else {
                    throw TransactionCSVImportError.unreadableQIF
                }
                needsHeader = false
            } else if line == "^" {
                try finishRecord()
            } else {
                try record.read(line)
            }
        }
        guard !needsHeader else { throw TransactionCSVImportError.unreadableQIF }
        if record.hasFields { try finishRecord() }
        return records
    }
}
