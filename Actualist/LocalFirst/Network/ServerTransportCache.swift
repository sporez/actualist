import Foundation

/// The clients the store talks to an Actual server through: sync, connection
/// and bank-sync routes, one per endpoint role and URL.
///
/// Keeping a client keeps `ActualServerSyncClient.hasConnected` and its URL
/// session's connection pool across syncs. That is what makes an established
/// server fail fast when it later becomes unreachable: the one-time Local
/// Network permission retry loop only runs before the first successful
/// connection, so failover to the fallback is not delayed by about ten seconds
/// on every sync.
///
/// A client carries the custom headers it was built with; Keychain is read
/// only on a miss. So `invalidate()` drops every client whenever the headers
/// or the connection may have changed: a header save, `reset()`, and erase
/// after the credentials are gone.
@MainActor
final class ServerTransportCache {
    /// Test replacements for the production clients. A factory's client is
    /// cached like a real one.
    struct Factories {
        var sync: (@Sendable (URL) -> any ActualSyncTransport)?
        var connection: (@Sendable (URL) -> any ActualServerConnectionTransport)?
        var simpleFIN: (@Sendable (URL) -> any SimpleFINServerTransport)?
        var enableBanking: (@Sendable (URL) -> any EnableBankingServerTransport)?
        var goCardless: (@Sendable (URL) -> any GoCardlessServerTransport)?
    }

    /// The URL session every production client uses; nil gives each client
    /// its own secure session. Tests inject one to record requests.
    let session: URLSession?
    /// The URL session of the direct SimpleFIN bridge client; nil gives it its
    /// own secure session. The bridge is not an Actual server: its client is
    /// built from the key in the Keychain on each use and is not cached here.
    let simpleFINBridgeSession: URLSession?
    private let keychain: KeychainStore
    private let factories: Factories

    private struct Key: Hashable {
        let role: ActualServerEndpointRole
        let url: String
    }

    private var syncTransports: [Key: any ActualSyncTransport] = [:]
    private var connectionTransports: [Key: any ActualServerConnectionTransport] = [:]
    private var simpleFINTransports: [Key: any SimpleFINServerTransport] = [:]
    private var goCardlessTransports: [Key: any GoCardlessServerTransport] = [:]
    private var enableBankingTransports: [Key: any EnableBankingServerTransport] = [:]

    init(keychain: KeychainStore, session: URLSession?, simpleFINBridgeSession: URLSession?, factories: Factories) {
        self.keychain = keychain
        self.session = session
        self.simpleFINBridgeSession = simpleFINBridgeSession
        self.factories = factories
    }

    func invalidate() {
        syncTransports = [:]
        connectionTransports = [:]
        simpleFINTransports = [:]
        enableBankingTransports = [:]
        goCardlessTransports = [:]
    }

    func syncTransport(for url: URL, role: ActualServerEndpointRole = .primary) throws -> any ActualSyncTransport {
        try transport(\.syncTransports, url: url, role: role) { headers in
            factories.sync?(url) ?? ActualServerSyncClient(baseURL: url, customHeaders: headers, session: session)
        }
    }

    func connectionTransport(
        for url: URL,
        role: ActualServerEndpointRole = .primary
    ) throws -> any ActualServerConnectionTransport {
        try transport(\.connectionTransports, url: url, role: role) { headers in
            factories.connection?(url) ?? ActualServerSyncClient(baseURL: url, customHeaders: headers, session: session)
        }
    }

    func simpleFINTransport(
        for url: URL,
        role: ActualServerEndpointRole = .primary
    ) throws -> any SimpleFINServerTransport {
        try transport(\.simpleFINTransports, url: url, role: role) { headers in
            factories.simpleFIN?(url) ?? ActualServerSimpleFINClient(baseURL: url, customHeaders: headers, session: session)
        }
    }

    func enableBankingTransport(
        for url: URL,
        role: ActualServerEndpointRole = .primary
    ) throws -> any EnableBankingServerTransport {
        try transport(\.enableBankingTransports, url: url, role: role) { headers in
            factories.enableBanking?(url)
                ?? ActualServerEnableBankingClient(baseURL: url, customHeaders: headers, session: session)
        }
    }

    func goCardlessTransport(for url: URL, role: ActualServerEndpointRole) throws -> any GoCardlessServerTransport {
        try transport(\.goCardlessTransports, url: url, role: role) { headers in
            factories.goCardless?(url)
                ?? ActualServerGoCardlessClient(baseURL: url, customHeaders: headers, session: session)
        }
    }

    private func transport<Transport>(
        _ cache: ReferenceWritableKeyPath<ServerTransportCache, [Key: Transport]>,
        url: URL,
        role: ActualServerEndpointRole,
        make: (HTTPHeaderFields) -> Transport
    ) throws -> Transport {
        let key = Key(role: role, url: url.absoluteString)
        if let cached = self[keyPath: cache][key] { return cached }
        let transport = make(try keychain.readCustomHTTPHeaders().fields(for: role, url: url))
        self[keyPath: cache][key] = transport
        return transport
    }
}
