import Foundation

/// Transactions logged on the watch that the phone has not confirmed. An entry leaves only
/// when the phone reports it saved or the person discards it.
struct WatchOutbox: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Identifiable, Sendable {
        let request: WatchTransactionRequest
        /// What the entry shows while it waits, kept because the budget it came from may
        /// have been replaced since.
        let amountText: String
        let title: String
        var status: Status

        var id: UUID { request.id }
    }

    enum Status: Codable, Equatable, Sendable {
        case waiting
        /// The phone answered that it cannot save the entry. Nothing resends it but the person.
        case refused(String)
    }

    private(set) var entries: [Entry] = []

    var waiting: [WatchTransactionRequest] {
        entries.filter { $0.status == .waiting }.map(\.request)
    }

    mutating func add(_ request: WatchTransactionRequest, amountText: String, title: String) {
        guard !entries.contains(where: { $0.id == request.id }) else { return }
        entries.append(Entry(request: request, amountText: amountText, title: title, status: .waiting))
    }

    /// Late and repeated answers are normal: the same entry can travel on two channels.
    mutating func apply(_ result: WatchTransactionResult) {
        guard let index = entries.firstIndex(where: { $0.id == result.requestID }) else { return }
        switch result.outcome {
        case .saved: entries.remove(at: index)
        case .refused(let reason): entries[index].status = .refused(reason)
        // Answers can arrive out of order. A refusal stands until the person retries.
        case .postponed: break
        }
    }

    mutating func retry(_ id: UUID) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return }
        entries[index].status = .waiting
    }

    mutating func discard(_ id: UUID) {
        entries.removeAll { $0.id == id }
    }
}
