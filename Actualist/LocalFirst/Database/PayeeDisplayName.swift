import Foundation

/// The names a payee reads as.
enum PayeeDisplayName {
    /// The name Actual's screens are given for a payee (`getPayees`): a
    /// transfer payee carries its account's name, whatever it stores, and any
    /// other payee its stored name, untrimmed and possibly empty. Nil means
    /// Actual does not list the payee at all, because it is a transfer whose
    /// account is deleted or missing. Callers pass live payee rows only; a
    /// closed account is still listed.
    static func resolve(storedName: String, isTransfer: Bool, liveAccountName: String?) -> String? {
        isTransfer ? liveAccountName : storedName
    }

    /// The payee name a rule is evaluated with: the stored name, or for a
    /// transfer payee stored without one its account's name, deleted accounts
    /// included. Not a display name.
    static func ruleInput(storedName: String, transferAccountName: String?) -> String {
        storedName.isEmpty ? transferAccountName ?? "" : storedName
    }
}
