import Foundation

/// One transaction logged on the watch. `id` becomes the transaction's ID, so the phone may
/// receive the same request any number of times and still write it once.
struct WatchTransactionRequest: Codable, Equatable, Identifiable, Sendable {
    enum Direction: String, Codable, Sendable {
        case expense
        case income
    }

    let id: UUID
    /// The budget shown when the entry was made. The phone refuses it for any other.
    let budgetID: String
    /// Finds the same budget again after a sync reset changed its ID.
    let budgetFileID: String?
    let direction: Direction
    /// A magnitude in stored minor units, at most `WatchEntryDraft.maximumMinorUnits`.
    let amountMinorUnits: Int
    /// Nil uses the phone's default account.
    let accountID: String?
    let payeeID: String?
    let payeeName: String?
    /// Nil lets the budget's rules choose.
    let categoryID: String?
    let createdAt: Date
    /// Where the entry was made. With `createdAt` it fixes the transaction's calendar day,
    /// however late the phone receives it.
    let timeZoneIdentifier: String
}

struct WatchTransactionResult: Codable, Equatable, Sendable {
    enum Outcome: Codable, Equatable, Sendable {
        /// In the budget, now or from an earlier delivery.
        case saved(categoryName: String?)
        /// The phone cannot write it as it is. The sentence says why.
        case refused(String)
        /// The phone could not open the budget yet. The watch keeps the entry and tries again.
        case postponed(String)
    }

    let requestID: UUID
    let outcome: Outcome
}
