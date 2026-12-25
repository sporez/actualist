import Foundation

/// The phone and watch apps' one message format, for every WatchConnectivity channel.
enum WatchMessage: Equatable, Sendable {
    case state(WatchBudgetState)
    /// The watch asks for the current state. The phone answers with `state`.
    case refresh
    case transaction(WatchTransactionRequest)
    case result(WatchTransactionResult)

    private static let kindKey = "kind"
    private static let bodyKey = "body"

    private enum Kind: String {
        case state, refresh, transaction, result
    }

    /// Bodies are compressed: a budget with many categories would otherwise come close to
    /// WatchConnectivity's 65 KB message limit.
    func dictionary() throws -> [String: Any] {
        let kind: Kind
        let body: Data?
        switch self {
        case .state(let state): (kind, body) = (.state, try Self.encode(state))
        case .refresh: (kind, body) = (.refresh, nil)
        case .transaction(let request): (kind, body) = (.transaction, try Self.encode(request))
        case .result(let result): (kind, body) = (.result, try Self.encode(result))
        }
        var dictionary: [String: Any] = [Self.kindKey: kind.rawValue]
        dictionary[Self.bodyKey] = body
        return dictionary
    }

    /// Nil for anything this version does not read, as from a newer app on the other device.
    init?(dictionary: [String: Any]) {
        guard let kind = (dictionary[Self.kindKey] as? String).flatMap(Kind.init(rawValue:)) else { return nil }
        let body = dictionary[Self.bodyKey] as? Data
        switch kind {
        case .state:
            guard let state: WatchBudgetState = Self.decode(body),
                  state.schemaVersion == WatchBudgetState.currentSchemaVersion else { return nil }
            self = .state(state)
        case .refresh:
            self = .refresh
        case .transaction:
            guard let request: WatchTransactionRequest = Self.decode(body) else { return nil }
            self = .transaction(request)
        case .result:
            guard let result: WatchTransactionResult = Self.decode(body) else { return nil }
            self = .result(result)
        }
    }

    private static func encode(_ value: some Encodable) throws -> Data {
        try (JSONEncoder().encode(value) as NSData).compressed(using: .lzfse) as Data
    }

    private static func decode<Value: Decodable>(_ data: Data?) -> Value? {
        guard let data, let json = try? (data as NSData).decompressed(using: .lzfse) as Data else { return nil }
        return try? JSONDecoder().decode(Value.self, from: json)
    }
}
