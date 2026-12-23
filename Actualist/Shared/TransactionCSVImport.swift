import Foundation

/// One transaction as Actual's import step (`importTransactions`) receives it,
/// plus its place in the file for review. The CSV mapper builds these the way
/// Actual's import modal does; matching and writing are the shared import
/// reconcile step (`BankSyncReconciliation`,
/// `ImportReconcileSteps.importReconcileWrites`). Pure
/// value logic only; no repository access and no message construction.
struct TransactionCSVImportRow: Identifiable, Hashable, Sendable {
    /// Stable review identity in original file order.
    let id: String
    /// 1-based source record number, for review and error messages.
    let sourceLine: Int
    /// ISO `yyyy-MM-dd`.
    let dateText: String
    /// Minor units. Positive is inflow; the sign carries direction.
    let amountMinorUnits: Int
    /// Trimmed payee text. Empty means a null payee, never an unnamed payee.
    let payeeName: String
    let notes: String?
    /// The category text as the file has it; matched to a category by
    /// `ImportCategoryMatcher`.
    let categoryName: String?
    /// Clear transactions on import starts on. Other sources can omit it.
    let cleared: Bool?
    /// Never set by the CSV mapper: Actual's modal sends no import ID for a
    /// CSV. Other `importTransactions` callers may.
    let importedID: String?
    /// A statement can supply imported_payee separately from the display name.
    /// Retain its original spelling for rules even when the payee is title-cased.
    var statementPayee: String? = nil
    /// The file has a Payee cell and it is exactly empty. Upstream stores that
    /// as an empty imported payee; an absent or whitespace-only cell is null.
    var payeeCellWasEmpty = false
    /// Why a zero amount may not be what the file meant. Actual imports
    /// the row as 0 either way; Actualist's review points it out.
    var amountWarning: TransactionCSVImportAmountWarning?
}

enum TransactionCSVImportAmountWarning: Equatable, Hashable, Sendable {
    /// An amount cell had text that does not read as an amount.
    case unreadable
    /// The amount cell is empty while another column of the row holds an
    /// amount, as in a file with separate Debit and Credit columns read
    /// through one amount column.
    case emptyWhileAnotherColumnHasAmount
}

enum TransactionCSVImportRowError: Error, Equatable {
    case amountOutOfRange
    case missingDate
    case invalidCAMTDate
    case invalidCAMTAmount
    case ambiguousBookedAmount
    case invalidCAMTDirection
    case unparseableDate(text: String, format: ImportDateFormat)

    var message: String {
        switch self {
        case .amountOutOfRange:
            return "the amount is too large"
        case .missingDate:
            return "a date is required"
        case .invalidCAMTDate:
            return "the value date or booking date is missing or invalid"
        case .invalidCAMTAmount:
            return "the amount is missing or invalid"
        case .ambiguousBookedAmount:
            return "This file doesn't make clear which amount was booked."
        case .invalidCAMTDirection:
            return "the debit or credit indicator is missing or invalid"
        case .unparseableDate(let text, let format):
            return "the date \"\(text)\" does not match the date format \(format.label)"
        }
    }
}

enum TransactionCSVImportError: Error, Equatable {
    /// The file is still available for correction in the settings step.
    case needsSettings(TransactionCSVConfiguration)
    case unreadableStatement
    case unreadableCAMT
    case unreadableQIF
    case invalidDelimiter
    /// The file is not CSV that Actual's parser reads; nothing is imported.
    case unreadableFile(TransactionCSVParser.ParseError)
    case fileTooLarge
    case tooManyRows
    case invalidRow(line: Int, reason: TransactionCSVImportRowError)
    /// The column mapping saved for this account is not JSON Actual reads;
    /// Actual's own import cannot open the file either.
    case unreadableSavedMapping
    /// A matched row changed after review, so nothing was written.
    case matchChanged(line: Int)
    /// A row the review would insert was imported by someone else after the
    /// review (same `imported_id`), so nothing was written.
    case reviewChanged
    /// A rule would move the row into another account. An import never writes
    /// outside its own account, so the whole file is refused.
    case unsupportedAccountMove(line: Int)

    var message: String {
        switch self {
        case .needsSettings(let configuration):
            return configuration.problem ?? "Check the import settings."
        case .unreadableStatement:
            return "The statement could not be read. Choose a valid OFX or QFX file. Nothing was imported."
        case .unreadableCAMT:
            return "The XML file could not be read. Choose a CAMT.053 bank statement. Nothing was imported."
        case .unreadableQIF:
            return "The QIF file could not be read. Choose a file that starts with a transaction type such as !Type:Bank. Nothing was imported."
        case .invalidDelimiter:
            return "The file could not be split into columns."
        case .unreadableFile(let reason):
            return "The file could not be read as CSV: \(reason.message) Nothing was imported."
        case .fileTooLarge:
            return "The file is larger than \(TransactionCSVImportLimits.maxFileBytes / (1024 * 1024)) MB, which is more than an import can take."
        case .tooManyRows:
            return "The file has more than \(TransactionCSVImportLimits.maxRows.formatted()) rows, which is more than an import can take."
        case .invalidRow(let line, let reason):
            switch reason {
            case .ambiguousBookedAmount:
                return "Transaction \(line): \(reason.message)"
            case .invalidCAMTDate, .invalidCAMTAmount, .invalidCAMTDirection:
                return "Transaction \(line) could not be read because \(reason.message)."
            default: break
            }
            return "Row \(line) could not be read because \(reason.message)."
        case .unreadableSavedMapping:
            return "The column settings saved for this account could not be read. Nothing was imported."
        case .matchChanged(let line):
            return "Row \(line) matches a transaction that changed after review. Nothing was imported. Open the import again to review it."
        case .reviewChanged:
            return "This account changed after review. Nothing was imported. Open the import again to review it."
        case .unsupportedAccountMove(let line):
            return "A rule would move row \(line) to another account, which an import cannot do. Nothing was imported."
        }
    }
}

/// Maps a parsed table onto import rows the way Actual's import modal does
/// (pinned v26.12.0, `ImportTransactionsModal.tsx` and `utils.ts`): the saved
/// or guessed column mapping and date format, the start date filter, the
/// preview's row order, then each row read with the amount modes.
/// All-or-nothing: a row whose date does not read rejects the file, as
/// Actual's import does.
enum TransactionCSVImportMapper {
    struct Result: Equatable, Sendable {
        /// In the order Actual imports them.
        let rows: [TransactionCSVImportRow]
        let dateFormat: ImportDateFormat
        /// Actual's order for these rows is engine-defined (see
        /// `previewOrder`); the rows keep file order.
        let orderIsEngineDefined: Bool
    }

    static func map(_ table: TransactionCSVParser.Table, settings: ImportSettings = ImportSettings()) throws -> Result {
        if case .unreadable = settings.mapping { throw TransactionCSVImportError.unreadableSavedMapping }
        return try map(Input(table, settings: settings))
    }

    /// Resolve guesses once so the settings shown for a row are also the
    /// ones used to parse it, including when the date fails validation.
    struct Input {
        let sources: [ImportSourceRow]
        let settings: ImportSettings
        let mapping: ImportFieldMapping
        let dateFormat: ImportDateFormat

        init(_ table: TransactionCSVParser.Table, settings: ImportSettings) {
            let rows = ImportFieldMappingRules.sourceRows(from: table)
            let mapping: ImportFieldMapping
            if case .saved(let saved) = settings.mapping {
                mapping = saved
            } else {
                mapping = ImportFieldMappingRules.initialMappings(rows) ?? ImportFieldMapping()
            }
            let format = settings.dateFormat { ImportFieldMappingRules.initialDateFormat(rows, mapping: mapping) }
            var resolved = settings
            resolved.mapping = .saved(mapping)
            resolved.savedDateFormat = format.rawValue
            self.sources = rows
            self.settings = resolved
            self.mapping = mapping
            dateFormat = format
        }
    }

    static func map(_ input: Input) throws -> Result {
        let sources = input.sources
        let settings = input.settings
        let mapping = input.mapping
        let dateFormat = input.dateFormat
        let modes = ImportAmountParsing.AmountModes(
            splitMode: mapping.isSplit,
            inOutMode: settings.inOutMode,
            outValue: settings.outValue,
            flipAmount: settings.flipAmount,
            multiplier: settings.multiplier
        )
        let mapped = sources.map { ImportFieldMappingRules.apply(mapping, to: $0) }

        // Actual stops at the first unreadable date in its import order. Any
        // such row fails the whole file, so report the first one in the file.
        var dates: [String] = []
        dates.reserveCapacity(mapped.count)
        for (index, row) in mapped.enumerated() {
            if index.isMultiple(of: 512) { try Task.checkCancellation() }
            guard let date = ImportDateParsing.parseDate(row.date, format: dateFormat) else {
                let reason: TransactionCSVImportRowError = row.date.map {
                    .unparseableDate(text: $0, format: dateFormat)
                } ?? .missingDate
                throw TransactionCSVImportError.invalidRow(line: index + 1, reason: reason)
            }
            dates.append(date)
        }

        // `filterByStartDate` keeps unreadable dates for validation above.
        // Filter by mapped ISO day and keep original row numbers through sorting.
        let included = dates.indices.filter { index in
            settings.startDate.map { dates[index] >= $0 } ?? true
        }
        let order = previewOrder(sources, indices: included, dateFormat: dateFormat)
        let rows = try (order ?? included).map { index in
            let row = mapped[index]
            let amount = try ImportAmountParsing.minorUnits(row, modes: modes, line: index + 1)
            return TransactionCSVImportRow(
                id: "csv-row-\(index + 1)",
                sourceLine: index + 1,
                dateText: dates[index],
                amountMinorUnits: amount,
                payeeName: row.payeeName.map(JavaScriptText.trim) ?? "",
                notes: settings.importNotes ? row.notes.flatMap { $0.isEmpty ? nil : $0 } : nil,
                categoryName: row.category,
                cleared: settings.clearTransactions,
                importedID: nil,
                payeeCellWasEmpty: row.payeeName == "",
                amountWarning: amount == 0
                    ? amountWarning(row, source: sources[index], mapping: mapping)
                    : nil
            )
        }
        return Result(rows: rows, dateFormat: dateFormat, orderIsEngineDefined: order == nil)
    }

    /// Why a row that imports as 0 may not mean 0 (review only).
    private static func amountWarning(
        _ row: MappedImportRow,
        source: ImportSourceRow,
        mapping: ImportFieldMapping
    ) -> TransactionCSVImportAmountWarning? {
        let amountCells = mapping.isSplit ? [row.outflow, row.inflow] : [row.amount]
        let unreadable = amountCells.contains { cell in
            guard let cell, !JavaScriptText.trim(cell).isEmpty else { return false }
            return ImportAmountParsing.looselyParseAmount(cell) == nil
        }
        if unreadable {
            return .unreadable
        }
        guard !mapping.isSplit, JavaScriptText.trim(row.amount ?? "").isEmpty else { return nil }
        let ignored = ["trx_id", mapping.dateLookupKey].compactMap { $0 }
        let otherAmount = source.entries.contains { entry in
            !ignored.contains { JavaScriptText.identical($0, entry.key) } && looksLikeAmount(entry.value)
        }
        return otherAmount ? .emptyWhileAnotherColumnHasAmount : nil
    }

    /// A cell made only of digits, signs, separators, parentheses, spaces and
    /// currency symbols that reads as a non-zero amount, and is not shaped
    /// like a date.
    private static func looksLikeAmount(_ text: String) -> Bool {
        let scalars = Array(JavaScriptText.trim(text).unicodeScalars)
        guard scalars.contains(where: JavaScriptText.isDigit) else { return false }
        let allowed: Set<Unicode.Scalar> = [".", ",", "'", " ", "\u{A0}", "-", "+", "(", ")", "\u{2212}"]
        guard scalars.allSatisfy({
            JavaScriptText.isDigit($0) || allowed.contains($0) || $0.properties.generalCategory == .currencySymbol
        }) else { return false }
        let separators = scalars.filter { $0 == "-" || $0 == "/" || $0 == "." }.count
        let dateShaped = separators == 2 && scalars.allSatisfy { JavaScriptText.isDigit($0) || "-/.".unicodeScalars.contains($0) }
        guard !dateShaped, let value = ImportAmountParsing.looselyParseAmount(text) else { return false }
        return value != 0
    }

    /// The preview's sort (`getImportPreview`): newest first by the RAW column
    /// named exactly `date`, not the mapped date column, and stable. When that
    /// column reads for some rows but not others, Actual's comparator is
    /// inconsistent and V8's resulting order is engine-defined, so this
    /// returns `nil`.
    private static func previewOrder(
        _ sources: [ImportSourceRow], indices: [Int], dateFormat: ImportDateFormat
    ) -> [Int]? {
        let readable = indices.compactMap { ImportDateParsing.parseDate(sources[$0].value("date"), format: dateFormat) }
        guard !readable.isEmpty else { return indices }
        guard readable.count == indices.count else { return nil }
        return readable.indices.sorted { lhs, rhs in
            let left = readable[lhs]
            let right = readable[rhs]
            // ISO days compare correctly as text; ties keep file order.
            return left != right ? left > right : lhs < rhs
        }.map { indices[$0] }
    }
}
