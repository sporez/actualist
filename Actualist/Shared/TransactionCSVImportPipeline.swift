import Foundation

extension ImportSettings {
    var fileOptions: TransactionCSVParser.Options {
        .init(delimiter: delimiter, hasHeaderRow: hasHeaderRow, encoding: encoding,
              skipStartLines: skipStartLines, skipEndLines: skipEndLines)
    }
}

/// Bound the input bytes before parsing and the transaction count after filtering.
enum TransactionCSVImportLimits {
    static let maxFileBytes = 10 * 1024 * 1024
    static let maxRows = 2_500
}

/// File read, parse and map stages that do not touch the store. Each is
/// `@concurrent` to state that a large file never runs on the main actor. The
/// app target does not enable approachable concurrency (only the UI-test
/// target does), so a plain `nonisolated async` function would also leave the
/// caller's actor; the attribute keeps that true if the setting is ever added.
enum TransactionCSVImportPipeline {
    /// Reads the file with security-scoped access held open for the whole
    /// read. The size is checked before any bytes are read, and again on the
    /// bytes in case the file grew in between.
    @concurrent
    static func readFile(
        at url: URL,
        maxBytes: Int = TransactionCSVImportLimits.maxFileBytes
    ) async throws -> Data {
        let secured = url.startAccessingSecurityScopedResource()
        defer {
            if secured {
                url.stopAccessingSecurityScopedResource()
            }
        }
        if let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size > maxBytes {
            throw TransactionCSVImportError.fileTooLarge
        }
        let data = try Data(contentsOf: url)
        guard data.count <= maxBytes else {
            throw TransactionCSVImportError.fileTooLarge
        }
        return data
    }

    /// The optional parser bound counts raw records. Only the mapped,
    /// date-filtered transactions count against the review limit.
    @concurrent
    static func rows(
        from data: Data,
        settings: ImportSettings = ImportSettings(),
        maxBytes: Int = TransactionCSVImportLimits.maxFileBytes,
        maxRows: Int = .max
    ) async throws -> [TransactionCSVImportRow] {
        if settings.format != .csv {
            try Task.checkCancellation()
            guard data.count <= maxBytes else { throw TransactionCSVImportError.fileTooLarge }
            if settings.format == .qif {
                return try ImportQIFParser.prepare(from: data, settings: settings, generation: 0, maxRows: maxRows).rows
            }
            if settings.format == .camt {
                return try ImportCAMTParser.rows(from: data, settings: settings, maxRows: maxRows)
            }
            return try ImportOFXParser.rows(from: data, settings: settings, maxRows: maxRows)
        }
        let table = try parse(data, settings: settings, maxBytes: maxBytes, maxRows: maxRows)
        return try TransactionCSVImportMapper.map(table, settings: settings).rows
    }

    /// Refresh the column pickers without running rules or matching rows.
    @concurrent
    static func sample(
        from data: Data, settings: ImportSettings, generation: Int
    ) async throws -> TransactionCSVConfiguration {
        do {
            let table = try parse(data, settings: settings)
            let first = TransactionCSVParser.Table(headers: table.headers, rows: Array(table.rows.prefix(1)))
            return TransactionCSVImportMapper.Input(first, settings: settings).configuration(generation)
        } catch let error as TransactionCSVImportError {
            return .init(settings: settings, sample: nil, problem: error.message, sessionGeneration: generation)
        }
    }

    @concurrent
    static func prepare(
        from data: Data, settings: ImportSettings, generation: Int
    ) async throws -> (rows: [TransactionCSVImportRow], configuration: TransactionCSVConfiguration) {
        let result = try await parseFile(from: data, settings: settings, generation: generation)
        guard result.rows.count <= TransactionCSVImportLimits.maxRows else {
            var configuration = result.configuration
            configuration.excessTransactionCount = result.rows.count
            throw TransactionCSVImportError.needsSettings(configuration)
        }
        return result
    }

    private static func parseFile(
        from data: Data, settings: ImportSettings, generation: Int
    ) async throws -> (rows: [TransactionCSVImportRow], configuration: TransactionCSVConfiguration) {
        if settings.format == .qif {
            return try ImportQIFParser.prepare(
                from: data, settings: settings, generation: generation, maxRows: .max
            )
        }
        if settings.format.hasStatementDates {
            let parsed = try await rows(from: data, settings: settings)
            try Task.checkCancellation()
            return (parsed, .init(settings: settings, sample: nil, problem: nil, sessionGeneration: generation))
        }
        let table: TransactionCSVParser.Table
        do {
            table = try parse(data, settings: settings)
        } catch let error as TransactionCSVImportError {
            switch error {
            case .unreadableFile, .invalidDelimiter:
                throw TransactionCSVImportError.needsSettings(.init(
                    settings: settings, sample: nil, problem: error.message, sessionGeneration: generation
                ))
            default: throw error
            }
        }
        let input = TransactionCSVImportMapper.Input(table, settings: settings)
        if case .unreadable = settings.mapping {
            throw TransactionCSVImportError.needsSettings(input.configuration(
                generation, problem: TransactionCSVImportError.unreadableSavedMapping.message
            ))
        }
        do {
            return (try TransactionCSVImportMapper.map(input).rows, input.configuration(generation))
        } catch let error as TransactionCSVImportError {
            throw TransactionCSVImportError.needsSettings(input.configuration(generation, problem: error.message))
        }
    }

    private static func parse(
        _ data: Data, settings: ImportSettings,
        maxBytes: Int = TransactionCSVImportLimits.maxFileBytes,
        maxRows: Int = .max
    ) throws -> TransactionCSVParser.Table {
        try Task.checkCancellation()
        guard data.count <= maxBytes else {
            throw TransactionCSVImportError.fileTooLarge
        }
        let table: TransactionCSVParser.Table
        do {
            table = try TransactionCSVParser(options: settings.fileOptions).parse(data)
        } catch TransactionCSVParser.ParseError.invalidDelimiter {
            throw TransactionCSVImportError.invalidDelimiter
        } catch let error as TransactionCSVParser.ParseError {
            throw TransactionCSVImportError.unreadableFile(error)
        }
        guard table.rows.count <= maxRows else {
            throw TransactionCSVImportError.tooManyRows
        }
        try Task.checkCancellation()
        return table
    }
}

private extension TransactionCSVImportMapper.Input {
    func configuration(_ generation: Int, problem: String? = nil) -> TransactionCSVConfiguration {
        TransactionCSVConfiguration(
            settings: settings, sample: sources.first, problem: problem, sessionGeneration: generation
        )
    }
}
