import Foundation

/// Defensive decoders for the SimpleFIN download and account list
/// (`SimpleFINDownloadDecoder`) and the values custom field mappings read.
/// Payloads ship numbers as strings, numbers, or nulls depending on version;
/// these never guess into data.

/// A value that may arrive as a JSON string or number; surfaced as text.
struct FlexibleString: Decodable, Sendable {
    let text: String?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(String.self) {
            text = value
        } else if let value = try? container.decode(Double.self) {
            text = String(value)
        } else {
            text = nil
        }
    }
}

/// A boolean that may arrive as `true`, `1`, or `"true"`. `nil` when absent
/// or unreadable so callers can distinguish "did not say" from `false`.
struct SimpleFINFlexibleBool: Decodable, Sendable {
    let value: Bool?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let boolValue = try? container.decode(Bool.self) {
            value = boolValue
        } else if let number = try? container.decode(Int.self) {
            value = number != 0
        } else if let text = try? container.decode(String.self) {
            value = ["1", "true", "yes"].contains(text.lowercased())
        } else {
            value = nil
        }
    }
}

/// A transaction date arriving as UNIX seconds (number/numeric string) or as
/// the sync-server's normalized `YYYY-MM-DD` day string.
struct FlexibleUnixSeconds: Decodable, Sendable {
    let seconds: Int64?

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let value = try? container.decode(Int64.self) {
            seconds = value
        } else if let value = try? container.decode(Double.self) {
            seconds = Int64(value)
        } else if let text = try? container.decode(String.self) {
            if let value = Double(text) {
                seconds = Int64(value)
            } else {
                seconds = Self.unixSeconds(fromDay: text)
            }
        } else {
            seconds = nil
        }
    }

    static func unixSeconds(fromDay day: String) -> Int64? {
        guard let date = ActualDateOnly.date(from: day, timeZone: ActualDateOnly.utc) else {
            return nil
        }
        return Int64(date.timeIntervalSince1970)
    }
}
