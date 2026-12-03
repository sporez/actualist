import Foundation

/// A CSV file read the way the export oracle compares it: the byte order mark, the header, each row's
/// cells, which cells were quoted, and how records are separated. It reads unicode scalars, so a
/// CRLF inside a quoted cell stays two characters and a CRLF record separator is told from a LF one.
struct CSVExportOracleText: Sendable {
    let hasByteOrderMark: Bool
    let header: [String]
    /// The body rows' cells, in file order.
    let rows: [[String]]
    /// For each body row, the names of the columns whose cell was quoted.
    let quotedColumns: [[String]]
    /// `LF`, `CRLF`, `mixed`, or `none` when the file has no record separator.
    let recordSeparator: String
    let endsWithNewline: Bool

    private static let byteOrderMark: [UInt8] = [0xEF, 0xBB, 0xBF]

    init(data: Data) {
        let bytes = [UInt8](data)
        let marked = bytes.starts(with: Self.byteOrderMark)
        self.init(text: String(decoding: bytes.dropFirst(marked ? 3 : 0), as: UTF8.self), hasByteOrderMark: marked)
    }

    /// `text` is the file without its byte order mark.
    init(text: String, hasByteOrderMark: Bool) {
        self.hasByteOrderMark = hasByteOrderMark
        let parsed = Self.parse(text)
        header = parsed.records.first?.map(\.value) ?? []
        let body = parsed.records.dropFirst()
        rows = body.map { $0.map(\.value) }
        quotedColumns = body.map { cells in
            cells.enumerated().compactMap { index, cell in
                guard cell.quoted else { return nil }
                return index < parsed.records[0].count ? parsed.records[0][index].value : "extra\(index)"
            }
        }
        let separators = Set(parsed.separators)
        recordSeparator = separators.isEmpty ? "none" : separators.count == 1 ? separators.first ?? "none" : "mixed"
        endsWithNewline = text.unicodeScalars.last == "\n"
    }

    /// Each body row as an object keyed by header name; a cell beyond the header is `extra<n>`.
    var rowValues: [OracleValue] {
        rows.map { cells in
            var fields: [String: OracleValue] = [:]
            for (index, value) in cells.enumerated() {
                fields[index < header.count ? header[index] : "extra\(index)"] = .string(value)
            }
            return .object(fields)
        }
    }

    var rowObjects: OracleValue {
        .array(rowValues)
    }

    private struct Cell {
        let value: String
        let quoted: Bool
    }

    private static func parse(_ text: String) -> (records: [[Cell]], separators: [String]) {
        let scalars = Array(text.unicodeScalars)
        var records: [[Cell]] = []
        var separators: [String] = []
        var current: [Cell] = []
        var field = String.UnicodeScalarView()
        var quoted = false
        var inQuotes = false
        var index = 0
        func endField() {
            current.append(Cell(value: String(field), quoted: quoted))
            field = String.UnicodeScalarView()
            quoted = false
        }
        while index < scalars.count {
            let scalar = scalars[index]
            if inQuotes {
                if scalar == "\"" {
                    if index + 1 < scalars.count, scalars[index + 1] == "\"" {
                        field.append("\"")
                        index += 1
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(scalar)
                }
            } else if scalar == "\"", field.isEmpty, !quoted {
                inQuotes = true
                quoted = true
            } else if scalar == "," {
                endField()
            } else if scalar == "\n" || (scalar == "\r" && index + 1 < scalars.count && scalars[index + 1] == "\n") {
                separators.append(scalar == "\n" ? "LF" : "CRLF")
                if scalar == "\r" { index += 1 }
                endField()
                records.append(current)
                current = []
            } else {
                field.append(scalar)
            }
            index += 1
        }
        if !field.isEmpty || quoted || !current.isEmpty {
            endField()
            records.append(current)
        }
        return (records, separators)
    }
}
