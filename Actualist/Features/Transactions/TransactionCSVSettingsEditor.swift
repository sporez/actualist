import Foundation
import Observation

/// Owns the editable settings and the sample preview. The import coordinator
/// owns the file and supplies a new sample when the parser options change.
@MainActor
@Observable
final class TransactionCSVSettingsEditor: Equatable {
    enum AmountMode: String, CaseIterable {
        case single = "One Column"
        case split = "Split Columns"
        case inOut = "In/Out"
    }

    private var draft: ImportSettings
    private var loadedOptions: TransactionCSVParser.Options
    private var sample: ImportSourceRow?
    private var problem: String?
    private var excessTransactionCount: Int?
    // A split with neither column picked yet cannot be inferred from the mapping.
    private(set) var amountMode: AmountMode
    private(set) var multiplierEnabled: Bool

    init(configuration: TransactionCSVConfiguration) {
        let settings = configuration.settings
        draft = settings
        loadedOptions = settings.fileOptions
        sample = configuration.sample
        problem = configuration.problem
        excessTransactionCount = configuration.excessTransactionCount
        amountMode = Self.mode(for: settings)
        multiplierEnabled = !settings.multiplier.isEmpty
    }

    nonisolated static func == (lhs: TransactionCSVSettingsEditor, rhs: TransactionCSVSettingsEditor) -> Bool {
        lhs === rhs
    }

    private static func mode(for settings: ImportSettings) -> AmountMode {
        if settings.inOutMode { return .inOut }
        if case .saved(let mapping) = settings.mapping, mapping.isSplit { return .split }
        return .single
    }

    var format: TransactionImportFormat { draft.format }
    var fileOptions: TransactionCSVParser.Options { draft.fileOptions }
    var isUpdatingSample: Bool { format == .csv && fileOptions != loadedOptions }
    var hasSample: Bool { sample != nil }

    /// Only a trailing skip leaves the first row and its column identities
    /// intact. Project the reset so reverting pending edits restores the draft.
    var settings: ImportSettings {
        var result = draft
        if format == .csv && !fileOptions.preservesRowIdentity(of: loadedOptions) {
            result.mapping = .guess
            result.savedDateFormat = nil
        }
        return result
    }

    func updateSample(_ configuration: TransactionCSVConfiguration) {
        let resolved = configuration.settings
        guard resolved.fileOptions == fileOptions else { return }
        loadedOptions = resolved.fileOptions
        sample = configuration.sample
        problem = configuration.problem
        excessTransactionCount = configuration.excessTransactionCount
        draft.mapping = resolved.mapping
        draft.savedDateFormat = resolved.savedDateFormat
        amountMode = Self.mode(for: draft)
    }

    func message(isPrivacyModeEnabled: Bool) -> String? {
        guard !isUpdatingSample else { return nil }
        if let count = excessTransactionCount {
            let limit = TransactionCSVImportLimits.maxRows.formatted()
            return "This file has \(count.formatted()) transactions. Import up to \(limit) at a time by choosing a later start date or splitting the file."
        }
        if let problem {
            if format == .qif && isPrivacyModeEnabled { return "Check the QIF date format." }
            return isPrivacyModeEnabled ? "Check the file settings, date column and date format." : problem
        }
        if format == .qif && !hasSample { return "No transactions with both a date and an amount were found." }
        if format == .csv && !hasSample { return "No data rows found. Check the header and skipped lines." }
        return nil
    }

    private var mapping: ImportFieldMapping {
        // A QIF sample carries a fixed date field, independent of CSV preferences.
        if format == .qif { return ImportFieldMapping([.date: .column("date")]) }
        if case .saved(let mapping) = draft.mapping { return mapping }
        return ImportFieldMapping()
    }

    private var columns: [ImportSourceRow.Entry] {
        sample.map(ImportFieldMappingRules.columns) ?? []
    }

    /// Use positional picker tags because distinct CSV keys can compare equal
    /// under Swift's Unicode normalization.
    func columnLabels(isPrivacyModeEnabled: Bool) -> [String] {
        columns.enumerated().map { index, column in
            let position = "Column \(index + 1)"
            guard !isPrivacyModeEnabled else { return position }
            if loadedOptions.hasHeaderRow { return column.key.isEmpty ? position : column.key }
            return column.value.isEmpty ? position : "\(position) (\(column.value))"
        }
    }

    func selectedColumn(for field: ImportField) -> Int? {
        guard case .key(let key, true) = mapping.targets[field] else { return nil }
        return columns.firstIndex { JavaScriptText.identical($0.key, key) }
    }

    func selectColumn(_ index: Int?, for field: ImportField) {
        guard !isUpdatingSample else { return }
        var fields = mapping
        if let index {
            let choices = columns
            guard choices.indices.contains(index) else { return }
            fields.targets[field] = .column(choices[index].key)
        } else {
            // A null target would still read a column named like the field.
            fields.targets.removeValue(forKey: field)
        }
        draft.mapping = .saved(fields)
        if field == .date { problem = nil }
    }

    var dateFormat: ImportDateFormat {
        draft.dateFormat { ImportFieldMappingRules.initialDateFormat(sample.map { [$0] } ?? [], mapping: mapping) }
    }

    func setDateFormat(_ format: ImportDateFormat) {
        guard !isUpdatingSample else { return }
        draft.savedDateFormat = format.rawValue
        problem = nil
    }

    private var dateCell: String? {
        sample.flatMap { ImportFieldMappingRules.apply(mapping, to: $0).date }
    }

    private var parsedDate: String? {
        ImportDateParsing.parseDate(dateCell, format: dateFormat)
    }

    func datePreview(isPrivacyModeEnabled: Bool) -> String {
        if isUpdatingSample { return "Updating row 1…" }
        guard let dateCell, !dateCell.isEmpty else {
            return format == .qif ? "A transaction date is empty." : "Choose a date column with a value in row 1."
        }
        // A QIF sample can be the date that failed later in the file.
        let source = format == .qif ? "This transaction" : "Row 1"
        guard let parsedDate else { return "\(source) doesn’t match this date format." }
        guard !isPrivacyModeEnabled else { return "\(source) has a valid date." }
        let day = TransactionCommandReviewFormatting.dateText(parsedDate, locale: .current)
        if format == .qif { return "\(dateCell) reads as \(day)." }
        return "Row 1 reads \(dateCell) as \(day)."
    }

    var needsSplitColumn: Bool { amountMode == .split && !mapping.isSplit }

    var canReview: Bool {
        // OFX, QFX and CAMT dates arrive parsed. QIF can correct a date without mapping columns.
        if format.hasStatementDates { return problem == nil }
        if format == .qif { return parsedDate != nil && problem == nil }
        return !isUpdatingSample && parsedDate != nil && !needsSplitColumn
    }

    func setAmountMode(_ mode: AmountMode) {
        guard mode != amountMode, !isUpdatingSample, let sample else { return }
        var fields = mapping
        if mode == .split || amountMode == .split || fields.isSplit {
            let guess = ImportFieldMappingRules.initialMappings([sample])?.targets[.amount] ?? .null
            fields.targets[.amount] = mode == .split ? .null : guess
            fields.targets[.outflow] = mode == .split ? guess : .null
            fields.targets[.inflow] = .null
            draft.mapping = .saved(fields)
        }
        amountMode = mode
        draft.inOutMode = mode == .inOut
    }

    func setFlipAmount(_ enabled: Bool) { draft.flipAmount = enabled }
    func setHeaderRow(_ enabled: Bool) { draft.hasHeaderRow = enabled }

    func setMultiplierEnabled(_ enabled: Bool) {
        multiplierEnabled = enabled
        draft.multiplier = ""
    }

    func setMultiplier(_ text: String) {
        guard multiplierEnabled else { return }
        let value = text.replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: ".")
        guard value.isEmpty || value.range(of: #"^[0-9]+(\.[0-9]{0,4})?\z"#, options: .regularExpression) != nil else { return }
        draft.multiplier = value
    }

    var outValue: String {
        get { draft.outValue }
        set { draft.outValue = newValue }
    }

    var fallbackMissingPayeeToMemo: Bool {
        get { draft.fallbackMissingPayeeToMemo }
        set { draft.fallbackMissingPayeeToMemo = newValue }
    }

    var swapPayeeAndMemo: Bool {
        get { draft.swapPayeeAndMemo }
        set { draft.swapPayeeAndMemo = newValue }
    }

    var mergeExisting: Bool {
        get { draft.mergeExisting }
        set { draft.mergeExisting = newValue }
    }

    var reimportDeleted: Bool {
        get { draft.reimportDeleted }
        set { draft.reimportDeleted = newValue }
    }

    var startDateEnabled: Bool {
        get { draft.startDate != nil }
        set {
            guard newValue != startDateEnabled else { return }
            excessTransactionCount = nil
            draft.startDate = newValue ? ActualDateOnly.today() : nil
        }
    }

    var startDate: Date {
        get { draft.startDate.flatMap { ActualDateOnly.noonDate(fromDayID: $0) } ?? .now }
        set {
            guard startDateEnabled else { return }
            excessTransactionCount = nil
            draft.startDate = ActualDateOnly.dayID(from: newValue, timeZone: .autoupdatingCurrent)
        }
    }

    var importNotes: Bool {
        get { draft.importNotes }
        set { draft.importNotes = newValue }
    }

    var clearTransactions: Bool {
        get { draft.clearTransactions }
        set { draft.clearTransactions = newValue }
    }

    var delimiter: String {
        get { draft.delimiter }
        set { draft.delimiter = newValue }
    }

    var encoding: String {
        get { draft.encoding }
        set { draft.encoding = newValue }
    }

    var skipStartLines: Int {
        get { max(0, draft.skipStartLines) }
        set { draft.skipStartLines = max(0, newValue) }
    }

    var skipEndLines: Int {
        get { max(0, draft.skipEndLines) }
        set { draft.skipEndLines = max(0, newValue) }
    }
}
