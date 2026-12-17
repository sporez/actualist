import Foundation

/// OFX and QFX share one statement parser. Delimited and plain text files
/// retain the existing CSV settings, including the TSV separator default.
enum TransactionImportFormat: String, Sendable {
    case csv, ofx, qfx, qif, camt = "xml"

    init(fileName: String) {
        self = Self(rawValue: (fileName as NSString).pathExtension.lowercased()) ?? .csv
    }

    var isOFX: Bool { self == .ofx || self == .qfx }
    var hasStatementDates: Bool { isOFX || self == .camt }
    var title: String { self == .camt ? "CAMT.053" : rawValue.uppercased() }
}

/// Every setting a file import reads. `saved(preferences:accountID:fileName:)`
/// is how Actual's import modal starts (pinned v26.12.0,
/// `ImportTransactionsModal.tsx` state set-up and `parse`): from the
/// account's synced preferences, falling back to defaults and guesses.
struct ImportSettings: Equatable, Sendable {
    /// Where the column mapping comes from.
    enum MappingSource: Equatable, Sendable {
        /// No saved mapping: `getInitialMappings` guesses from the file.
        case guess
        case saved(ImportFieldMapping)
        /// The saved mapping is not JSON Actual can parse, or is `null`.
        /// Actual's modal throws while parsing and never shows the file.
        case unreadable
    }

    var delimiter = ","
    /// A `TextDecoder` label, or `auto` (`decodeCsvBytes`).
    var encoding = "auto"
    var hasHeaderRow = true
    var skipStartLines = 0
    var skipEndLines = 0
    var mapping = MappingSource.guess
    /// The saved `parse-date` value, or `nil` to guess from the first row.
    var savedDateFormat: String?
    var inOutMode = false
    var outValue = ""
    var flipAmount = false
    /// The modal's multiplier text; empty means 1. Never saved.
    var multiplier = ""
    /// Both switches start on every time the modal opens. Only Import Notes
    /// is written back, and the modal never reads it.
    var importNotes = true
    var clearTransactions = true
    var mergeExisting = true
    var reimportDeleted = true
    /// Inclusive ISO day. Like the merge switch, this only applies to the current file.
    var startDate: String?
    var format: TransactionImportFormat = .csv
    var fallbackMissingPayeeToMemo = true
    var swapPayeeAndMemo = false

    /// With merging disabled Actual routes files to addTransactions, which
    /// preserves the original spelling of new payees.
    var reconcileOptions: ImportReconcileOptions {
        var options = ImportReconcileOptions.csv
        options.mergeExisting = mergeExisting
        options.reimportDeleted = reimportDeleted
        if !mergeExisting { options.payeeNameNormalization = .original }
        return options
    }

    static func mappingKey(accountID: String) -> String {
        "csv-mappings-\(accountID)"
    }

    /// The synced preference keys the modal reads for the selected format.
    /// The import-notes key is saved by Actual but never read (import
    /// notes always start on), so it is not here.
    static func preferenceKeys(accountID: String, format: TransactionImportFormat = .csv) -> [String] {
        if format == .camt {
            return ["camt-swap-payee-memo-\(accountID)", "import-reimport-deleted-\(accountID)"]
        }
        if format == .qif {
            return [
                "parse-date-\(accountID)-qif", "flip-amount-\(accountID)-qif",
                "qif-swap-payee-memo-\(accountID)", "import-reimport-deleted-\(accountID)",
            ]
        }
        if format.isOFX {
            return [
                "ofx-fallback-missing-payee-\(accountID)", "ofx-swap-payee-memo-\(accountID)",
                "import-reimport-deleted-\(accountID)",
            ]
        }
        return [
            "csv-delimiter-\(accountID)", "csv-encoding-\(accountID)", "csv-has-header-\(accountID)",
            "csv-skip-start-lines-\(accountID)", "csv-skip-end-lines-\(accountID)",
            "import-reimport-deleted-\(accountID)",
            "csv-in-out-mode-\(accountID)", "csv-out-value-\(accountID)",
            mappingKey(accountID: accountID), "parse-date-\(accountID)-csv", "flip-amount-\(accountID)-csv",
        ]
    }

    /// The modal's starting state from the account's synced preferences
    /// (values as Actual stores them: strings, or absent).
    static func saved(preferences: [String: String], accountID: String, fileName: String) -> ImportSettings {
        func pref(_ key: String) -> String? { preferences[key] }
        // `prefs[key] || fallback`: an empty string falls back too.
        func truthy(_ key: String) -> String? { pref(key).flatMap { $0.isEmpty ? nil : $0 } }
        var settings = ImportSettings(format: TransactionImportFormat(fileName: fileName))
        settings.reimportDeleted = (truthy("import-reimport-deleted-\(accountID)") ?? "true") == "true"
        if settings.format == .camt {
            settings.swapPayeeAndMemo = pref("camt-swap-payee-memo-\(accountID)") == "true"
            return settings
        }
        if settings.format == .qif {
            settings.savedDateFormat = truthy("parse-date-\(accountID)-qif")
            settings.flipAmount = pref("flip-amount-\(accountID)-qif") == "true"
            settings.swapPayeeAndMemo = pref("qif-swap-payee-memo-\(accountID)") == "true"
            return settings
        }
        if settings.format.isOFX {
            settings.fallbackMissingPayeeToMemo = pref("ofx-fallback-missing-payee-\(accountID)") != "false"
            settings.swapPayeeAndMemo = pref("ofx-swap-payee-memo-\(accountID)") == "true"
            return settings
        }
        // `filename.endsWith('.tsv')` is case-sensitive.
        settings.delimiter = truthy("csv-delimiter-\(accountID)") ?? (fileName.hasSuffix(".tsv") ? "\t" : ",")
        settings.encoding = truthy("csv-encoding-\(accountID)") ?? "auto"
        // `parseInt(pref, 10) || 0`; parseFile clamps negatives later.
        settings.skipStartLines = pref("csv-skip-start-lines-\(accountID)").flatMap(JavaScriptText.parseInt) ?? 0
        settings.skipEndLines = pref("csv-skip-end-lines-\(accountID)").flatMap(JavaScriptText.parseInt) ?? 0
        // `String(pref) === 'true'` and `String(pref) !== 'false'`.
        settings.inOutMode = pref("csv-in-out-mode-\(accountID)") == "true"
        settings.outValue = pref("csv-out-value-\(accountID)") ?? ""
        settings.hasHeaderRow = pref("csv-has-header-\(accountID)") != "false"
        settings.flipAmount = pref("flip-amount-\(accountID)-csv") == "true"
        settings.savedDateFormat = truthy("parse-date-\(accountID)-csv")
        if let json = truthy(mappingKey(accountID: accountID)) {
            settings.mapping = mappingSource(json: json)
        }
        return settings
    }

    /// Both CSV and QIF save the resolved date format. Only CSV has a column mapping.
    func preferences(accountID: String, currentMapping: String? = nil) throws -> [String: String] {
        if format == .camt {
            return [
                "camt-swap-payee-memo-\(accountID)": String(swapPayeeAndMemo),
                "import-reimport-deleted-\(accountID)": String(reimportDeleted),
            ]
        }
        if format.isOFX {
            return [
                "ofx-fallback-missing-payee-\(accountID)": String(fallbackMissingPayeeToMemo),
                "ofx-swap-payee-memo-\(accountID)": String(swapPayeeAndMemo),
                "import-reimport-deleted-\(accountID)": String(reimportDeleted),
            ]
        }
        guard let savedDateFormat, let dateFormat = ImportDateFormat(rawValue: savedDateFormat) else {
            throw TransactionCSVImportError.reviewChanged
        }
        if format == .qif {
            return [
                "parse-date-\(accountID)-qif": dateFormat.rawValue,
                "flip-amount-\(accountID)-qif": String(flipAmount),
                "import-notes-\(accountID)-qif": String(importNotes),
                "qif-swap-payee-memo-\(accountID)": String(swapPayeeAndMemo),
                "import-reimport-deleted-\(accountID)": String(reimportDeleted),
            ]
        }
        guard case .saved(let fields) = mapping else { throw TransactionCSVImportError.reviewChanged }
        // Preserve the web client's key order and any extra fields when the
        // mapping has not changed, avoiding a needless synced edit.
        let json: String
        if let currentMapping, Self.mappingSource(json: currentMapping) == mapping {
            json = currentMapping
        } else {
            json = try Self.mappingJSON(fields)
        }
        return [
            "import-reimport-deleted-\(accountID)": String(reimportDeleted),
            "parse-date-\(accountID)-csv": dateFormat.rawValue,
            Self.mappingKey(accountID: accountID): json,
            "csv-delimiter-\(accountID)": delimiter,
            "csv-encoding-\(accountID)": encoding,
            "csv-has-header-\(accountID)": String(hasHeaderRow),
            "csv-skip-start-lines-\(accountID)": String(skipStartLines),
            "csv-skip-end-lines-\(accountID)": String(skipEndLines),
            "csv-in-out-mode-\(accountID)": String(inOutMode),
            "csv-out-value-\(accountID)": outValue,
            "flip-amount-\(accountID)-csv": String(flipAmount),
            "import-notes-\(accountID)-csv": String(importNotes),
        ]
    }

    /// `JSON.stringify(fieldMappings)` in the modal's field order. A null
    /// field and a missing field have different fallback behavior.
    private static func mappingJSON(_ mapping: ImportFieldMapping) throws -> String {
        let encoder = JSONEncoder()
        var members: [String] = []
        for field in ImportField.allCases {
            guard let target = mapping.targets[field] else { continue }
            let value: String
            switch target {
            case .null: value = "null"
            // Preserve JS truthiness for non-string targets in edited mappings.
            case .key("0", false): value = "0"
            case .key("false", false): value = "false"
            case .key("", true): value = "[]"
            case .key(let key, _): value = String(decoding: try encoder.encode(key), as: UTF8.self)
            }
            members.append("\"\(field.rawValue)\":\(value)")
        }
        return "{" + members.joined(separator: ",") + "}"
    }

    /// The date format the import uses: the saved one when set (an unknown
    /// value is `null`, which `parseDate` reads as `mm dd yyyy`), else the
    /// guess from the first row.
    func dateFormat(guessing guess: () -> ImportDateFormat) -> ImportDateFormat {
        guard let savedDateFormat else { return guess() }
        return ImportDateFormat(rawValue: savedDateFormat) ?? .mmDDyyyy
    }

    /// `JSON.parse(pref)`. Only `null` (and invalid JSON) breaks Actual's
    /// modal; any other non-object reads like a mapping with no fields.
    private static func mappingSource(json: String) -> MappingSource {
        guard let value = JavaScriptJSONValue.parse(json) else {
            return .unreadable
        }
        switch value {
        case .null:
            return .unreadable
        case .object(let members):
            var targets: [ImportField: ImportMappingTarget] = [:]
            for field in ImportField.allCases {
                guard let member = members[field.rawValue] else { continue }
                targets[field] = member.mappingTarget
            }
            return .saved(ImportFieldMapping(targets))
        case .bool, .number, .string, .array:
            return .saved(ImportFieldMapping())
        }
    }
}

extension JavaScriptJSONValue {
    /// A mapping value as a property key (`String(value)`) with its JS
    /// truthiness.
    var mappingTarget: ImportMappingTarget {
        switch self {
        case .null:
            return .null
        case .bool(let value):
            return .key(value ? "true" : "false", isTruthy: value)
        case .number(let value):
            return .key(JavaScriptText.numberToString(value), isTruthy: value != 0 && !value.isNaN)
        case .string(let value):
            return .column(value)
        case .array(let values):
            // `String([a, b])` joins with commas; an array is always truthy.
            return .key(values.map(\.arrayElementString).joined(separator: ","), isTruthy: true)
        case .object:
            return .key("[object Object]", isTruthy: true)
        }
    }

    private var arrayElementString: String {
        switch self {
        case .null: return ""
        case .bool(let value): return value ? "true" : "false"
        case .number(let value): return JavaScriptText.numberToString(value)
        case .string(let value): return value
        case .array(let values): return values.map(\.arrayElementString).joined(separator: ",")
        case .object: return "[object Object]"
        }
    }
}
