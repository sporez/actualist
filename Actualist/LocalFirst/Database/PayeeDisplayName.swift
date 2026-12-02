import Foundation

/// The name a payee shows: its stored name, or, for a transfer payee stored
/// without one, its account's name. Nil when there is neither. Each reader
/// keeps its own text for that case and its own rule for whitespace.
enum PayeeDisplayName {
    static func resolve(storedName: String, transferAccountName: String?) -> String? {
        storedName.isEmpty ? transferAccountName : storedName
    }
}
