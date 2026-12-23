import Foundation
import Testing
@testable import Actualist

/// Replays the FileImport oracle fixture (`scripts/parity/file-import-oracle/`):
/// every case is what the pinned Actual returned, and each Swift port must
/// return exactly the same. One test per function walks all of its cases and
/// reports the first mismatches. The fixture is read with `JSONDecoder`, not
/// `JSONSerialization` (see `FixtureJSON`). The tests build no database, so
/// they do not take `TestFixtureGate`; a replay that builds one must.
struct FileImportOracleReplayTests {
    private typealias Fixture = FileImportOracleFixture
    private typealias JSValue = FileImportOracleFixture.JSValue
    private static let mismatchReportLimit = 20
    /// Known divergences, by fixture case (`config/parity/known-divergences.json`).
    private static let op91Cases: Set<String> = ["pipeline/posting-date-plus-date"]
    private static let op92Cases: Set<String> = [
        "parseAmountFields/values/amount-true", "parseAmountFields/values/outflow-true",
        "parseAmountFields/values/inflow-true", "parseAmountFields/values/amount-true-inout",
        "pipeline/saved/mapping-saved-selected-amount",
    ]

    // MARK: - Fixture structure

    @Test
    func fixtureMatchesThePinnedOracle() throws {
        let pin = try ParityOraclePin.load()
        let oracle = try OracleJSON.object(try Fixture.header()["oracle"], "oracle")
        #expect(oracle["tag"] as? String == pin.tag)
        #expect(oracle["commit"] as? String == pin.commit)
        #expect(oracle["packageVersion"] as? String == pin.packageVersion)
    }

    @Test
    func fixtureIsSyntheticAndSeeded() throws {
        let header = try Fixture.header()
        let synthetic = try OracleJSON.object(header["syntheticData"], "syntheticData")
        #expect(synthetic["only"] as? Bool == true)
        #expect(OracleJSON.int(header["seed"]) != nil)
    }

    @Test
    func everyRecordedFunctionHasCases() throws {
        let cases = try OracleFixtureCases(domain: Fixture.domain, fileName: Fixture.fileName, outputKey: "output")
        let sections = try OracleJSON.object(try Fixture.header()["functions"], "functions")
        var total = 0
        for (name, value) in sections {
            let section = try OracleJSON.object(value, name)
            let recorded = OracleJSON.int(section["caseCount"]) ?? 0
            let ids = cases.ids.filter { $0.hasPrefix("\(name)/") }
            #expect(recorded > 0, "\(name) has no cases")
            #expect(ids.count == recorded, "\(name) records \(recorded) cases but the fixture holds \(ids.count)")
            total += ids.count
        }
        #expect(total == cases.ids.count, "a fixture case belongs to no recorded function")
    }

    // MARK: - Amounts

    @Test
    func looselyParseAmountMatchesActual() throws {
        var mismatches: [String] = []
        for testCase in try Fixture.cases("looselyParseAmount") {
            let text = try OracleJSON.string(testCase.input, "text")
            let ours = ImportAmountParsing.looselyParseAmount(text)
            let theirs = JSValue(testCase.output)
            if !theirs.equalsNumber(ours) {
                mismatches.append("\(testCase.id): \(text.debugDescription) → ours \(String(describing: ours)), Actual \(theirs)")
            }
        }
        report(mismatches)
    }

    @Test
    func amountToIntegerMatchesActual() throws {
        var mismatches: [String] = []
        for testCase in try Fixture.cases("amountToInteger") {
            guard let amount = JSValue(testCase.input["amount"]).number else {
                throw OracleReplayError.malformedFixture("\(testCase.id): amount is not a number")
            }
            let places = OracleJSON.int(testCase.input["decimalPlaces"]) ?? 2
            let ours = ImportAmountParsing.amountToInteger(amount, decimalPlaces: places)
            let theirs = JSValue(testCase.output)
            if !theirs.equalsNumber(ours) {
                mismatches.append("\(testCase.id): \(amount) → ours \(ours), Actual \(theirs)")
            }
        }
        report(mismatches)
    }

    @Test
    func parseAmountFieldsMatchesActual() throws {
        var mismatches: [String] = []
        for testCase in try Fixture.cases("parseAmountFields") {
            let trans = try OracleJSON.object(testCase.input["trans"], "trans")
            let modes = ImportAmountParsing.AmountModes(
                splitMode: testCase.input["splitMode"] as? Bool ?? false,
                inOutMode: testCase.input["inOutMode"] as? Bool ?? false,
                outValue: testCase.input["outValue"] as? String ?? "",
                flipAmount: testCase.input["flipAmount"] as? Bool ?? false,
                multiplier: testCase.input["multiplierAmount"] as? String ?? ""
            )
            let row = MappedImportRow(
                amount: trans["amount"] as? String,
                inOut: trans["inOut"] as? String,
                outflow: trans["outflow"] as? String,
                inflow: trans["inflow"] as? String
            )
            let ours = ImportAmountParsing.parseAmountFields(row, modes: modes)
            let output = try OracleJSON.object(testCase.output, "output")
            let same = JSValue(output["amount"]).equalsNumber(ours.amount)
                && JSValue(output["outflow"]).equalsNumber(ours.outflow)
                && JSValue(output["inflow"]).equalsNumber(ours.inflow)
            if Self.op92Cases.contains(testCase.id) {
                withKnownIssue("OP-92: a saved column mapping that names the modal's internal `selected` flag reads nothing, where Actual reads the boolean true") {
                    #expect(same, "\(testCase.id): ours \(ours), Actual \(output)")
                }
            } else if !same {
                mismatches.append("\(testCase.id): ours \(ours), Actual \(output)")
            }
        }
        report(mismatches)
    }

    @Test
    func decodeCsvBytesMatchesActual() throws {
        var mismatches: [String] = []
        for testCase in try Fixture.cases("decodeCsvBytes") {
            let base64 = try OracleJSON.string(testCase.input, "bytesBase64")
            guard let bytes = Data(base64Encoded: base64) else {
                throw OracleReplayError.malformedFixture("\(testCase.id): bad bytesBase64")
            }
            let encoding = testCase.input["encoding"] as? String ?? "auto"
            let output = try OracleJSON.object(testCase.output, "output")
            let ours = try? ImportFileDecoding.decode([UInt8](bytes), encoding: encoding)
            switch (ours, output["text"] as? String) {
            case (nil, nil):
                continue
            case (let ours?, let theirs?) where ours.elementsEqual(theirs.unicodeScalars):
                continue
            default:
                let oursText = ours.map { JavaScriptText.string($0).unicodeScalars.map { String($0.value, radix: 16) } }
                mismatches.append("\(testCase.id) [\(encoding)]: ours \(String(describing: oursText)), Actual \(String(describing: output["text"] ?? output["error"]))")
            }
        }
        report(mismatches)
    }

    // MARK: - Dates

    @Test
    func parseDateMatchesActual() throws {
        var mismatches: [String] = []
        for testCase in try Fixture.cases("parseDate") {
            let text = testCase.input["text"] as? String
            let format = try dateFormat(testCase.input["format"])
            let ours = ImportDateParsing.parseDate(text, format: format)
            let theirs = testCase.output as? String
            if ours != theirs {
                mismatches.append("\(testCase.id): \(String(describing: text)) as \(format.rawValue) → ours \(String(describing: ours)), Actual \(String(describing: theirs))")
            }
        }
        report(mismatches)
    }

    @Test
    func getInitialDateFormatMatchesActual() throws {
        var mismatches: [String] = []
        for testCase in try Fixture.cases("getInitialDateFormat") {
            let sources = try sourceRows(testCase.input)
            let mapping = try testCase.input["mappings"].map(fieldMapping)
                ?? ImportFieldMappingRules.initialMappings(sources) ?? ImportFieldMapping()
            let ours = ImportFieldMappingRules.initialDateFormat(sources, mapping: mapping)
            let theirs = testCase.output as? String
            if ours.rawValue != theirs {
                mismatches.append("\(testCase.id): ours \(ours.rawValue), Actual \(String(describing: theirs))")
            }
        }
        report(mismatches)
    }

    // MARK: - Columns

    @Test
    func getInitialMappingsMatchesActual() throws {
        var mismatches: [String] = []
        for testCase in try Fixture.cases("getInitialMappings") {
            let ours = ImportFieldMappingRules.initialMappings(try sourceRows(testCase.input))
            let output = try OracleJSON.object(testCase.output, "output")
            let theirs: ImportFieldMapping? = output.isEmpty ? nil : try fieldMapping(output)
            if !sameMapping(ours, theirs) {
                mismatches.append("\(testCase.id): ours \(String(describing: ours)), Actual \(String(describing: theirs))")
            }
        }
        report(mismatches)
    }

    @Test
    func applyFieldMappingsMatchesActual() throws {
        var mismatches: [String] = []
        for testCase in try Fixture.cases("applyFieldMappings") {
            let mapping = try fieldMapping(testCase.input["mappings"] as Any)
            let ours = try sourceRows(testCase.input).map { ImportFieldMappingRules.apply(mapping, to: $0) }
            guard let rows = testCase.output as? [Any] else {
                throw OracleReplayError.malformedFixture("\(testCase.id): output is not an array")
            }
            let theirs = try rows.map { value -> MappedImportRow in
                let row = try OracleJSON.object(value, "row")
                return MappedImportRow(
                    date: JSValue(row["date"]).string,
                    amount: JSValue(row["amount"]).string,
                    payeeName: JSValue(row["payee_name"]).string,
                    notes: JSValue(row["notes"]).string,
                    inOut: JSValue(row["inOut"]).string,
                    category: JSValue(row["category"]).string,
                    outflow: JSValue(row["outflow"]).string,
                    inflow: JSValue(row["inflow"]).string
                )
            }
            if !sameMappedRows(ours, theirs) {
                mismatches.append("\(testCase.id): ours \(ours), Actual \(theirs)")
            }
        }
        report(mismatches)
    }

    @Test
    func parseCategoryFieldsMatchesActual() throws {
        var mismatches: [String] = []
        for testCase in try Fixture.cases("parseCategoryFields") {
            let matcher = ImportCategoryMatcher(categories: try categories(testCase.input["categories"]))
            let text = testCase.input["category"] as? String
            let ours = matcher.categoryID(forText: text)
            let theirs = testCase.output as? String
            if !sameText(ours, theirs) {
                mismatches.append("\(testCase.id): \(String(describing: text)) → ours \(String(describing: ours)), Actual \(String(describing: theirs))")
            }
        }
        report(mismatches)
    }

    // MARK: - CSV parsing

    /// Actual's `parseFile` on a CSV: the records (arrays for a headerless
    /// file, `Object.entries` for a header row) or a refusal.
    @Test
    func parseCsvRecordsMatchesActual() throws {
        var mismatches: [String] = []
        for testCase in try Fixture.cases("parseCsvRecords") {
            let output = try OracleJSON.object(testCase.output, "output")
            let table: TransactionCSVParser.Table
            do {
                table = try self.table(testCase.input)
            } catch is TransactionCSVParser.ParseError {
                if output["error"] == nil {
                    mismatches.append("\(testCase.id): ours refused the file, Actual read it")
                }
                continue
            }
            guard let records = output["records"] as? [Any] else {
                mismatches.append("\(testCase.id): ours read the file, Actual refused \(String(describing: output["error"]))")
                continue
            }
            let hasHeaderRow = testCase.input["hasHeaderRow"] as? Bool ?? true
            let ours: [[[String]]]
            let theirs: [[[String]]]
            if hasHeaderRow {
                ours = ImportFieldMappingRules.records(from: table).map { $0.entries.map { [$0.key, $0.value] } }
                theirs = try records.map { record in
                    let object = try OracleJSON.object(record, "record")
                    guard let entries = object["entries"] as? [[String]] else {
                        throw OracleReplayError.malformedFixture("\(testCase.id): record without entries")
                    }
                    return entries
                }
            } else {
                ours = table.rows.map { $0.map { [$0] } }
                guard let arrays = records as? [[String]] else {
                    throw OracleReplayError.malformedFixture("\(testCase.id): records are not string arrays")
                }
                theirs = arrays.map { $0.map { [$0] } }
            }
            if !sameNested(ours, theirs) {
                mismatches.append("\(testCase.id):\n  ours   \(ours)\n  Actual \(theirs)")
            }
        }
        report(mismatches)
    }

    // MARK: - Whole files

    /// Actual's parseFile, followed by the modal's date cutoff, order and amount conversion.
    @Test
    func parseOFXMatchesActual() throws {
        var mismatches: [String] = []
        for testCase in try Fixture.cases("parseOFX") {
            let input = testCase.input
            let output = try OracleJSON.object(testCase.output, "output")
            let settings = ImportSettings(
                importNotes: input["importNotes"] as? Bool ?? true,
                clearTransactions: input["clearTransactions"] as? Bool ?? true,
                startDate: input["startDate"] as? String,
                format: TransactionImportFormat(fileName: try OracleJSON.string(input, "fileName")),
                fallbackMissingPayeeToMemo: input["fallbackMissingPayeeToMemo"] as? Bool ?? true,
                swapPayeeAndMemo: input["swapPayeeAndMemo"] as? Bool ?? false
            )
            let data = try inputData(input)
            let result = Result {
                try ImportOFXParser.rows(from: data, settings: settings, maxRows: TransactionCSVImportLimits.maxRows)
            }
            if testCase.id == "parseOFX/missing-date" {
                #expect(throws: TransactionCSVImportError.invalidRow(line: 1, reason: .missingDate)) {
                    _ = try result.get()
                }
                withKnownIssue("OP-268: Actual assigns the Unix epoch to a missing posting date") {
                    #expect((try? result.get())?.count == (output["transactions"] as? [Any])?.count)
                }
                continue
            }
            if output["error"] != nil {
                #expect(throws: TransactionCSVImportError.unreadableStatement, "\(testCase.id)") {
                    _ = try result.get()
                }
                continue
            }
            guard let expected = output["transactions"] as? [[String: Any]],
                  case .success(let rows) = result, rows.count == expected.count else {
                mismatches.append("\(testCase.id): Actual returned \(String(describing: output["transactions"])), ours \(result)")
                continue
            }
            for (row, record) in zip(rows, expected) {
                let warning: TransactionCSVImportAmountWarning? = record["unreadable"] as? Bool == true ? .unreadable : nil
                guard OracleJSON.int(record["sourceIndex"]) == row.sourceLine - 1, row.id == "ofx-row-\(row.sourceLine)",
                      row.dateText == record["date"] as? String, Double(row.amountMinorUnits) == JSValue(record["amount"]).number,
                      sameText(row.payeeName, record["payee_name"] as? String ?? ""), sameText(row.notes, record["notes"] as? String),
                      sameText(row.importedID, record["imported_id"] as? String), row.categoryName == nil,
                      row.cleared == record["cleared"] as? Bool, row.amountWarning == warning else {
                    mismatches.append("\(testCase.id): ours \(row), Actual \(record)")
                    break
                }
            }
        }
        report(mismatches)
    }

    @Test
    func parseQIFMatchesActual() throws {
        var mismatches: [String] = []
        for (id, input, result) in try Fixture.cases("parseQIF") {
            let output = try OracleJSON.object(result, "output")
            let failure = (output["error"] as? [String: Any])?["kind"] as? String
            var settings = try ImportSettings.saved(
                preferences: pipelinePreferences(input), accountID: OracleJSON.string(input, "accountId"),
                fileName: OracleJSON.string(input, "fileName")
            )
            settings.startDate = input["startDate"] as? String
            settings.multiplier = try OracleJSON.string(input, "multiplier")
            settings.importNotes = input["importNotes"] as? Bool ?? true
            settings.clearTransactions = input["clearTransactions"] as? Bool ?? true
            let data = try inputData(input)
            let rows: [TransactionCSVImportRow]
            do {
                let prepared = try ImportQIFParser.prepare(from: data, settings: settings, generation: 1, maxRows: TransactionCSVImportLimits.maxRows)
                rows = prepared.rows
                #expect(prepared.configuration.settings.savedDateFormat == output["format"] as? String, "\(id)")
            } catch TransactionCSVImportError.unreadableQIF where failure == "parse" {
                continue
            } catch TransactionCSVImportError.needsSettings(let config) where failure == "date" {
                #expect(config.problem != nil && config.settings.savedDateFormat == output["format"] as? String, "\(id)")
                continue
            } catch {
                mismatches.append("\(id): ours refused (\(error)), Actual \(failure ?? "imported")")
                continue
            }
            guard let expected = output["transactions"] as? [[String: Any]], rows.count == expected.count else {
                mismatches.append("\(id): ours imported \(rows.count) rows, Actual \(output)")
                continue
            }
            let matcher = ImportCategoryMatcher(categories: try categories(input["categories"]))
            for (row, record) in zip(rows, expected) {
                let ours = PipelineRow(ours: row, matcher: matcher)
                let theirs = try PipelineRow(actual: record)
                #expect(row.id == "qif-row-\(row.sourceLine)" && row.importedID == nil && row.amountWarning == nil, "\(id)")
                #expect(sameText(row.categoryName, record["categoryName"] as? String) && sameText(row.statementPayee, theirs.payee), "\(id)")
                if id == "parseQIF/csv-in-out-mode" {
                    #expect(ours.amount == -475 && ours.sameFieldsExceptAmount(theirs))
                    withKnownIssue("OP-269: Actual applies a saved CSV in/out setting to a signed QIF amount") {
                        #expect(ours.amount == theirs.amount)
                    }
                } else if ours != theirs {
                    mismatches.append("\(id): ours \(ours), Actual \(theirs)")
                }
            }
        }
        report(mismatches)
    }

    // Oracle gap: the XML reader must identify a malformed transaction before offering to import the file.
    @Test
    func parseCAMTMatchesActual() throws {
        let malformed: [String: TransactionCSVImportRowError] = [
            "parseCAMT/missing-date": .invalidCAMTDate,
            "parseCAMT/missing-debit-amount": .invalidCAMTAmount,
            "parseCAMT/bad-credit-amount": .invalidCAMTAmount,
            "parseCAMT/negative-debit": .invalidCAMTAmount,
            "parseCAMT/missing-direction": .invalidCAMTDirection,
        ]
        let matcher = ImportCategoryMatcher(categories: [])
        var mismatches: [String] = []
        for (id, input, value) in try Fixture.cases("parseCAMT") {
            let output = try OracleJSON.object(value, "output")
            var settings = try ImportSettings.saved(
                preferences: pipelinePreferences(input), accountID: OracleJSON.string(input, "accountId"),
                fileName: OracleJSON.string(input, "fileName")
            )
            #expect(settings.format == .camt, "\(id)")
            settings.startDate = input["startDate"] as? String
            settings.importNotes = input["importNotes"] as? Bool ?? true
            settings.clearTransactions = input["clearTransactions"] as? Bool ?? true
            let data = try inputData(input)
            let result = Result {
                try ImportCAMTParser.rows(from: data, settings: settings, maxRows: TransactionCSVImportLimits.maxRows)
            }
            if id == "parseCAMT/contradiction" {
                #expect(throws: TransactionCSVImportError.self) { _ = try result.get() }
                withKnownIssue("OP-274: Actual accepts a batch with a contradictory total") {
                    #expect((try? result.get())?.count == (output["transactions"] as? [Any])?.count)
                }
                continue
            }
            if let reason = malformed[id] {
                #expect(throws: TransactionCSVImportError.invalidRow(line: 1, reason: reason), "\(id)") { _ = try result.get() }
                withKnownIssue("OP-270: Actual accepts a CAMT statement with a missing or invalid transaction field") {
                    #expect((try? result.get())?.count == (output["transactions"] as? [Any])?.count, "\(id)")
                }
                continue
            }
            if output["error"] != nil {
                #expect(throws: TransactionCSVImportError.unreadableCAMT, "\(id)") { _ = try result.get() }
                continue
            }
            guard let expected = output["transactions"] as? [[String: Any]],
                  case .success(let rows) = result, rows.count == expected.count else {
                mismatches.append("\(id): Actual returned \(output), ours \(result)")
                continue
            }
            for (row, record) in zip(rows, expected) {
                let ours = PipelineRow(ours: row, matcher: matcher)
                let theirs = try PipelineRow(actual: record)
                #expect(row.id == "camt-row-\(row.sourceLine)" && row.categoryName == nil && row.amountWarning == nil, "\(id)")
                #expect(sameText(row.importedID, record["imported_id"] as? String), "\(id)")
                #expect(sameText(row.statementPayee, (record["imported_payee"] as? String).map(JavaScriptText.trim)), "\(id)")
                if id == "parseCAMT/booked", row.sourceLine == 1 {
                    #expect(ours.amount == -125 && ours.sameFieldsExceptAmount(theirs))
                    withKnownIssue("OP-274: Actual uses the first amount even for a foreign instruction") {
                        #expect(ours.amount == theirs.amount)
                    }
                } else if id == "parseCAMT/csv-in-out-mode" {
                    #expect(ours.amount == -475 && ours.sameFieldsExceptAmount(theirs))
                    withKnownIssue("OP-269: Actual applies a saved CSV in/out setting to a signed CAMT amount") {
                        #expect(ours.amount == theirs.amount)
                    }
                } else if ours != theirs {
                    mismatches.append("\(id): ours \(ours), Actual \(theirs)")
                }
            }
        }
        report(mismatches)
    }

    /// A CSV file through Actual's import: parse, resolve saved or guessed
    /// columns and date format, filter by start date, sort, then each row as
    /// `onImport` sends it. Payee and notes are compared after the server's
    /// own normalization (trim; empty is none), which the bank-sync oracle
    /// covers.
    @Test
    func pipelineMatchesActual() throws {
        var mismatches: [String] = []
        let files = try Fixture.cases("pipeline")
        let defaultsCase = try #require(files.first { $0.id == "pipeline/saved/every-pref-defaults" })
        let defaults = try pipelinePreferences(defaultsCase.input)
        for testCase in files {
            let output = try OracleJSON.object(testCase.output, "output")
            let matcher = ImportCategoryMatcher(categories: try categories(testCase.input["categories"]))
            let preferences = try pipelinePreferences(testCase.input)
            let accountID = try OracleJSON.string(testCase.input, "accountId")
            let fileName = try OracleJSON.string(testCase.input, "fileName")
            var settings = ImportSettings.saved(preferences: preferences, accountID: accountID, fileName: fileName)
            settings.startDate = testCase.input["startDate"] as? String
            let failure = output["error"] as? [String: Any]
            let theirError = failure?["kind"] as? String
            let result: TransactionCSVImportMapper.Result
            let parsed: TransactionCSVParser.Table
            do {
                parsed = try TransactionCSVParser(options: settings.fileOptions).parse(try inputData(testCase.input))
                result = try TransactionCSVImportMapper.map(parsed, settings: settings)
            } catch {
                let ourError: String
                switch error {
                case TransactionCSVImportError.invalidRow(let line, _):
                    ourError = "date"
                    if let index = OracleJSON.int(failure?["sourceIndex"]), line != index + 1 {
                        mismatches.append("\(testCase.id): invalid date reported on row \(line) instead of \(index + 1)")
                    }
                case TransactionCSVImportError.unreadableSavedMapping: ourError = "mappings-json"
                case is TransactionCSVParser.ParseError: ourError = "parse"
                default: throw error
                }
                if ourError != theirError {
                    mismatches.append("\(testCase.id): ours refused (\(ourError): \(error)), Actual \(theirError ?? "imported")")
                }
                continue
            }
            guard let transactions = output["transactions"] as? [Any] else {
                mismatches.append("\(testCase.id): ours imported, Actual refused \(String(describing: output["error"]))")
                continue
            }
            let theirs = try transactions.map { try PipelineRow(actual: OracleJSON.object($0, "transaction")) }
            let ours = result.rows.map { PipelineRow(ours: $0, matcher: matcher) }
            if settings.startDate != nil, result.rows.contains(where: { $0.id != "csv-row-\($0.sourceLine)" }) {
                mismatches.append("\(testCase.id): filtered row lost its original identity")
            }
            let engineDefinedOrder = output["engineDefinedOrder"] as? Bool == true
            if result.orderIsEngineDefined != engineDefinedOrder {
                mismatches.append("\(testCase.id): engine-defined order ours \(result.orderIsEngineDefined), Actual \(engineDefinedOrder)")
            }
            if Self.op91Cases.contains(testCase.id) {
                // The rows themselves must agree; only their order is the engine's.
                if ours.sorted(by: { $0.sourceIndex < $1.sourceIndex }) != theirs.sorted(by: { $0.sourceIndex < $1.sourceIndex }) {
                    mismatches.append("\(testCase.id): rows differ\n  ours   \(ours)\n  Actual \(theirs)")
                }
                withKnownIssue("OP-91: rows whose lowercase date column mixes readable and unreadable dates keep file order, where Actual's order is engine-defined") {
                    #expect(ours == theirs, "\(testCase.id): order differs")
                }
            } else if Self.op92Cases.contains(testCase.id) {
                withKnownIssue("OP-92: a saved column mapping that names the modal's internal `selected` flag reads nothing, where Actual reads the boolean true") {
                    #expect(ours == theirs, "\(testCase.id): differs")
                }
            } else if ours != theirs {
                mismatches.append("\(testCase.id):\n  ours   \(ours)\n  Actual \(theirs)")
            }

            guard !transactions.isEmpty else { continue }
            let resolved = TransactionCSVImportMapper.Input(parsed, settings: settings)
            var saving = resolved.settings
            saving.mergeExisting = false
            let emitted = try saving.preferences(accountID: accountID)
            let reopened = ImportSettings.saved(preferences: emitted, accountID: accountID, fileName: fileName)
            var expected = resolved.settings
            expected.startDate = nil
            guard case .saved(let mapping) = reopened.mapping,
                  sameMapping(mapping, resolved.mapping), reopened == expected else {
                mismatches.append("\(testCase.id): reopening the saved settings changed the import")
                continue
            }
            // The configured CSVs supply both mappings and date format.
            // Fill only omitted keys from the fixture's complete set of defaults.
            if testCase.id.hasSuffix("/configured") || testCase.id == defaultsCase.id {
                // For headers containing a slash the generator also ran Actual
                // against the exact JSON spelling emitted by Foundation.
                let wire = files.first { $0.id == testCase.id + "/escaped" } ?? testCase
                let actual = defaults.merging(try pipelinePreferences(wire.input)) { _, value in value }
                if emitted.count != actual.count || emitted.contains(where: { !sameText($0.value, actual[$0.key]) }) {
                    mismatches.append("\(testCase.id): saved preferences differ from Actual's parse inputs")
                }
            }
        }
        report(mismatches)
    }

    /// The pipeline's starting settings, from the account's synced prefs.
    private func pipelinePreferences(_ input: [String: Any]) throws -> [String: String] {
        guard let pairs = input["prefs"] as? [[Any]] else {
            throw OracleReplayError.malformedFixture("pipeline case without prefs")
        }
        var preferences: [String: String] = [:]
        for pair in pairs {
            guard pair.count == 2, let key = pair[0] as? String, let value = pair[1] as? String else {
                throw OracleReplayError.malformedFixture("bad pref pair")
            }
            preferences[key] = value
        }
        return preferences
    }

    // MARK: - Helpers

    private struct PipelineRow: Equatable, CustomStringConvertible {
        let sourceIndex: Int
        let date: String
        let amount: Int
        let payee: String?
        let notes: String?
        let category: String?
        let cleared: Bool

        init(ours row: TransactionCSVImportRow, matcher: ImportCategoryMatcher) {
            sourceIndex = row.sourceLine - 1
            date = row.dateText
            amount = row.amountMinorUnits
            payee = row.payeeName.isEmpty ? nil : row.payeeName
            notes = row.notes
            category = matcher.categoryID(forText: row.categoryName)
            cleared = row.cleared == true
        }

        init(actual: [String: Any]) throws {
            guard let index = OracleJSON.int(actual["sourceIndex"]),
                  let amount = JSValue(actual["amount"]).number else {
                throw OracleReplayError.malformedFixture("pipeline transaction without sourceIndex or amount")
            }
            sourceIndex = index
            date = try OracleJSON.string(actual, "date")
            self.amount = Int(amount)
            let payeeText = JSValue(actual["payee_name"]).string.map(JavaScriptText.trim)
            payee = payeeText?.isEmpty == false ? payeeText : nil
            let notesText = JSValue(actual["notes"]).string
            notes = notesText?.isEmpty == false ? notesText : nil
            category = actual["category"] as? String
            cleared = actual["cleared"] as? Bool == true
        }

        static func == (lhs: PipelineRow, rhs: PipelineRow) -> Bool {
            lhs.amount == rhs.amount && lhs.sameFieldsExceptAmount(rhs)
        }

        func sameFieldsExceptAmount(_ other: PipelineRow) -> Bool {
            sourceIndex == other.sourceIndex && date == other.date && cleared == other.cleared
                && sameText(payee, other.payee) && sameText(notes, other.notes) && sameText(category, other.category)
        }

        var description: String {
            "#\(sourceIndex) \(date) \(amount) \(payee ?? "∅") | \(notes ?? "∅") | \(category ?? "∅") \(cleared ? "C" : "-")"
        }
    }

    private func report(_ mismatches: [String], sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(
            mismatches.isEmpty,
            "\(mismatches.count) case(s) differ from Actual:\n\(mismatches.prefix(Self.mismatchReportLimit).joined(separator: "\n"))",
            sourceLocation: sourceLocation
        )
    }

    private func dateFormat(_ value: Any?) throws -> ImportDateFormat {
        // A `null` format takes `parseDate`'s `default:` branch, which reads
        // `mm dd yyyy`. The modal passes null for an invalid saved format;
        // Phase 2's saved-settings reading maps that case the same way.
        if value == nil || value is NSNull { return .mmDDyyyy }
        guard let raw = value as? String, let format = ImportDateFormat(rawValue: raw) else {
            throw OracleReplayError.malformedFixture("unknown date format \(String(describing: value))")
        }
        return format
    }

    private func inputData(_ input: [String: Any]) throws -> Data {
        if let base64 = input["bytesBase64"] as? String {
            guard let decoded = Data(base64Encoded: base64) else {
                throw OracleReplayError.malformedFixture("bad bytesBase64")
            }
            return decoded
        }
        return Data(try OracleJSON.string(input, "csv").utf8)
    }

    private func table(_ input: [String: Any]) throws -> TransactionCSVParser.Table {
        let options = TransactionCSVParser.Options(
            delimiter: input["delimiter"] as? String ?? ",",
            hasHeaderRow: input["hasHeaderRow"] as? Bool ?? true,
            encoding: input["encoding"] as? String ?? "auto",
            skipStartLines: OracleJSON.int(input["skipStartLines"]) ?? 0,
            skipEndLines: OracleJSON.int(input["skipEndLines"]) ?? 0
        )
        return try TransactionCSVParser(options: options).parse(inputData(input))
    }

    private func sourceRows(_ input: [String: Any]) throws -> [ImportSourceRow] {
        ImportFieldMappingRules.sourceRows(from: try table(input))
    }

    private func categories(_ value: Any?) throws -> [ImportCategoryMatcher.Category] {
        guard let list = value as? [[String: Any]] else { return [] }
        return try list.map {
            ImportCategoryMatcher.Category(id: try OracleJSON.string($0, "id"), name: try OracleJSON.string($0, "name"))
        }
    }

    /// A mapping object from the fixture, given as an object or as
    /// `[[key, value], ...]` pairs, read the way the import reads a saved one.
    private func fieldMapping(_ value: Any) throws -> ImportFieldMapping {
        var members: [(String, JavaScriptJSONValue)] = []
        if let pairs = value as? [[Any]] {
            for pair in pairs {
                guard pair.count == 2, let key = pair[0] as? String else {
                    throw OracleReplayError.malformedFixture("bad mapping pair")
                }
                members.append((key, javaScriptJSON(pair[1])))
            }
        } else if let object = value as? [String: Any] {
            members = object.map { ($0.key, javaScriptJSON($0.value)) }
        } else {
            throw OracleReplayError.malformedFixture("mapping is neither pairs nor an object")
        }
        var targets: [ImportField: ImportMappingTarget] = [:]
        for (key, member) in members {
            if let field = ImportField(rawValue: key) { targets[field] = member.mappingTarget }
        }
        return ImportFieldMapping(targets)
    }

    private func javaScriptJSON(_ value: Any?) -> JavaScriptJSONValue {
        switch value {
        case nil, is NSNull:
            return .null
        case let number as NSNumber where CFGetTypeID(number) == CFBooleanGetTypeID():
            return .bool(number.boolValue)
        case let number as NSNumber:
            return .number(number.doubleValue)
        case let string as String:
            return .string(string)
        case let array as [Any]:
            return .array(array.map(javaScriptJSON))
        case let object as [String: Any]:
            return .object(object.mapValues(javaScriptJSON))
        default:
            return .null
        }
    }

    private func sameMapping(_ lhs: ImportFieldMapping?, _ rhs: ImportFieldMapping?) -> Bool {
        guard let lhs, let rhs else { return lhs == nil && rhs == nil }
        guard Set(lhs.targets.keys) == Set(rhs.targets.keys) else { return false }
        return lhs.targets.allSatisfy { field, target in
            switch (target, rhs.targets[field]) {
            case (.null, .null?): return true
            case (.key(let left, let leftTruthy), .key(let right, let rightTruthy)?):
                return leftTruthy == rightTruthy && JavaScriptText.identical(left, right)
            default: return false
            }
        }
    }

    private func sameMappedRows(_ lhs: [MappedImportRow], _ rhs: [MappedImportRow]) -> Bool {
        lhs.count == rhs.count && zip(lhs, rhs).allSatisfy { left, right in
            sameText(left.date, right.date) && sameText(left.amount, right.amount)
                && sameText(left.payeeName, right.payeeName) && sameText(left.notes, right.notes)
                && sameText(left.inOut, right.inOut) && sameText(left.category, right.category)
                && sameText(left.outflow, right.outflow) && sameText(left.inflow, right.inflow)
        }
    }
}

/// Records compared field by field with JS `===`.
private func sameNested(_ lhs: [[[String]]], _ rhs: [[[String]]]) -> Bool {
    guard lhs.count == rhs.count else { return false }
    for (left, right) in zip(lhs, rhs) {
        guard left.count == right.count else { return false }
        for (leftField, rightField) in zip(left, right) {
            guard leftField.count == rightField.count else { return false }
            for (a, b) in zip(leftField, rightField) where !JavaScriptText.identical(a, b) {
                return false
            }
        }
    }
    return true
}

/// JS `===` for optional strings: same code units, no canonical equivalence.
private func sameText(_ lhs: String?, _ rhs: String?) -> Bool {
    guard let lhs, let rhs else { return lhs == nil && rhs == nil }
    return JavaScriptText.identical(lhs, rhs)
}
