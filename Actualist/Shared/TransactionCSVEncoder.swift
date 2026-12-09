import CoreTransferable
import Foundation

struct TransactionCSVEncoder {
    private static let headers = [
        "Account", "Date", "Payee", "Notes", "Category_Group", "Category", "Amount", "Split_Amount", "Cleared",
    ]
    private static let formulaTriggers: Set<Unicode.Scalar> = ["=", "+", "-", "@", "\t", "\r"]

    /// Runs off the main thread: a long account's export is O(rows) string work.
    @concurrent
    func encode(
        _ rows: [TransactionCSVExportRow],
        generatedAt: Date = Date(),
        calendar: Calendar = .actualScheduleGregorian
    ) async -> TransactionCSVExport {
        #if DEBUG
        MainThreadCallLog.record("csvEncode", key: rows.map(\.id).joined(separator: ","))
        dispatchPrecondition(condition: .notOnQueue(.main))
        #endif
        let childCounts = rows.reduce(into: [String: Int]()) { counts, row in
            if row.isChild { counts[row.familyID, default: 0] += 1 }
        }
        var childNumbers: [String: Int] = [:]
        var output = [Self.headers.map(Self.csvCell).joined(separator: ",")]
        output.reserveCapacity(rows.count + 1)

        for row in rows {
            let siblingCount = childCounts[row.familyID]
            let notes: String?
            if row.isParent {
                notes = "(SPLIT INTO \(siblingCount.map(String.init) ?? "undefined")) \(row.notes ?? "")"
            } else if row.isChild {
                let number = childNumbers[row.familyID, default: 0] + 1
                childNumbers[row.familyID] = number
                notes = "(SPLIT \(number) OF \(siblingCount ?? 1)) \(row.notes ?? "")"
            } else {
                notes = row.notes
            }

            let amount = row.isParent ? "0" : Self.actualAmount(row.amountMinorUnits)
            let splitAmount = row.isParent ? Self.actualAmount(row.amountMinorUnits) : "0"
            let cleared = row.isReconciled ? "Reconciled" : (row.isCleared ? "Cleared" : "Not cleared")
            let fields = [
                Self.spreadsheetText(row.accountName), Self.spreadsheetText(row.date), Self.spreadsheetText(row.payeeName),
                Self.spreadsheetText(notes ?? ""), Self.spreadsheetText(row.categoryGroupName),
                Self.spreadsheetText(row.categoryName), amount, splitAmount, cleared,
            ]
            output.append(fields.map(Self.csvCell).joined(separator: ","))
        }

        // csv-stringify defaults: LF records and a final LF. Actual 26.12's `exportQueryToCSV` also
        // starts the file with a UTF-8 byte order mark (`bom: true`), so Excel on Windows does not
        // read accented text as the system code page. Without rows csv-stringify writes no header
        // either, so such a file holds only the mark.
        let csv = rows.isEmpty ? "\u{FEFF}" : "\u{FEFF}" + output.joined(separator: "\n") + "\n"
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: generatedAt)
        let filename = String(
            format: "Transactions-%04d%02d%02d-%02d%02d%02d.csv",
            parts.year ?? 1970, parts.month ?? 1, parts.day ?? 1,
            parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0
        )
        return TransactionCSVExport(
            suggestedFilename: filename,
            data: Data(csv.utf8),
            exportedFamilyCount: Set(rows.map(\.familyID)).count,
            exportedRowCount: rows.count
        )
    }

    private static func spreadsheetText(_ value: String) -> String {
        guard let first = value.unicodeScalars.first, formulaTriggers.contains(first) else { return value }
        return "'" + value
    }

    private static func csvCell(_ value: String) -> String {
        guard value.unicodeScalars.contains(where: { $0 == "," || $0 == "\"" || $0 == "\r" || $0 == "\n" }) else {
            return value
        }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// Two implied decimals, as Actual's export (`integerToAmount`) and import
    /// (`amountToInteger`) read every currency.
    private static func actualAmount(_ minorUnits: Int) -> String {
        NSDecimalNumber(decimal: Decimal(minorUnits) / Decimal(100)).stringValue
    }
}

struct TransactionCSVTransfer: Equatable, Sendable, Transferable {
    let data: Data
    let filename: String

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .commaSeparatedText) { $0.data }
            .suggestedFileName { $0.filename }
    }
}
