import Foundation

/// The file import oracle preserves every Unicode scalar in the raw inputs,
/// including a byte order mark at the beginning of a transaction string.
enum FileImportOracleFixture {
    /// A fixture value with the harness's `{"$js": tag}` encoding for values
    /// JSON cannot carry.
    struct JSValue: CustomStringConvertible {
        let raw: Any?

        init(_ raw: Any?) { self.raw = raw }

        private var tag: String? { (raw as? [String: Any])?["$js"] as? String }
        var isUndefined: Bool { tag == "undefined" }

        var number: Double? {
            if let tag {
                switch tag {
                case "-0": return -0.0
                case "NaN": return .nan
                case "Infinity": return .infinity
                case "-Infinity": return -.infinity
                default: return nil
                }
            }
            // `JSONSerialization` gives 0 and 1 as `NSNumber`s that Swift's
            // `is Bool` also accepts; only the CF boolean type is a JSON bool.
            guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            return number.doubleValue
        }

        var string: String? { raw as? String }

        /// Same value and, for zero, the same sign; `nil` is JS `null`.
        func equalsNumber(_ value: Double?) -> Bool {
            guard let value else { return raw == nil || raw is NSNull }
            guard let number else { return false }
            if number.isNaN { return value.isNaN }
            return number == value && number.sign == value.sign
        }

        var description: String {
            tag.map { "<\($0)>" } ?? String(describing: raw ?? "null")
        }
    }

    static let domain = "FileImport"
    static let fileName = "file-import-contract.json"

    // Invariant: the lazy static initializer runs once, and the Foundation
    // graph it builds is never mutated afterwards, so sharing it between test
    // tasks is safe.
    nonisolated(unsafe) private static let contract: Result<[String: Any], Error> = Result {
        let url = try ParityOraclePin.fixtureURL(domain).appending(path: fileName)
        let decoded = try JSONDecoder().decode(FixtureJSON.self, from: Data(contentsOf: url))
        return try OracleJSON.object(decoded.foundationValue, fileName)
    }

    static func header() throws -> [String: Any] {
        try Self.contract.get()
    }

    static func cases(_ function: String) throws -> [(id: String, input: [String: Any], output: Any?)] {
        let root = try header()
        guard let list = root["cases"] as? [[String: Any]] else {
            throw OracleReplayError.malformedFixture("no cases array")
        }
        let selected = try list.filter { ($0["function"] as? String) == function }.map { entry in
            (
                id: try OracleJSON.string(entry, "id"),
                input: try OracleJSON.object(entry["input"], "input"),
                output: entry["output"]
            )
        }
        guard !selected.isEmpty else { throw OracleReplayError.malformedFixture("no \(function) cases") }
        return selected
    }
}

/// A fixture value decoded with `JSONDecoder`. `JSONSerialization` drops a
/// leading U+FEFF from every string it decodes, which would change the very
/// inputs and outputs this oracle pins. Converted to the Foundation shapes
/// `OracleJSON` reads (`NSNumber` for numbers and booleans, `NSNull`).
private enum FixtureJSON: Decodable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([FixtureJSON])
    case object([String: FixtureJSON])

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Double.self) {
            self = .number(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([FixtureJSON].self) {
            self = .array(value)
        } else {
            self = .object(try container.decode([String: FixtureJSON].self))
        }
    }

    var foundationValue: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let value): return NSNumber(value: value)
        case .number(let value): return NSNumber(value: value)
        case .string(let value): return value
        case .array(let values): return values.map(\.foundationValue)
        case .object(let values): return values.mapValues(\.foundationValue)
        }
    }
}
