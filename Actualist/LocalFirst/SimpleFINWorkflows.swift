import Foundation

/// SimpleFIN on the store: whether the open budget's server has SimpleFIN set
/// up (`POST /simplefin/status`), the SimpleFIN-side accounts for linking, the
/// device-claimed bridge key, and which of the two a download goes through.
/// The store owns it; the session cache stays on the store. Enable Banking has
/// its own collaborator, and `BankSyncWorkflows` holds what every provider
/// shares.
@MainActor
final class SimpleFINWorkflows {
    // The store creates this lazily and keeps it for its whole life, so the
    // store outlives every holder of it.
    private unowned let store: LocalFirstActualStore

    init(store: LocalFirstActualStore) {
        self.store = store
    }

    // MARK: - Server support

    /// The last answer for the open server and budget, for the screen's
    /// optimistic first draw.
    func cachedSupport() -> BankSyncServerSupport? {
        guard let serverURL = store.openedServerURLString, let fileID = store.openedCloudFileID else {
            return nil
        }
        return store.bankSyncSessionCache.simpleFINSupport(for: serverURL, fileID: fileID)
    }

    func cachedRemoteAccounts() -> [SimpleFINRemoteAccount]? {
        guard let serverURL = store.openedServerURLString, let fileID = store.openedCloudFileID else {
            return nil
        }
        return store.bankSyncSessionCache.simpleFINRemoteAccounts(for: serverURL, fileID: fileID)
    }

    func support(budgetID: String) async throws -> BankSyncServerSupport {
        let database = try store.requireDatabase(for: budgetID)
        let generation = store.budgetSessionGeneration
        let support = try await probeServer(budgetID: budgetID).support
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
        rememberSupport(support)
        return support
    }

    /// The server's SimpleFIN status, asked through the sync failover: the
    /// primary URL and then, when it cannot be reached, the fallback. The
    /// context is the endpoint that answered.
    private func probeServer(
        budgetID: String
    ) async throws -> (support: BankSyncServerSupport, context: ServerContext) {
        let endpoint = try store.bankSync.bankSyncServerEndpoint(budgetID: budgetID)
        guard let serverURLString = store.openedServerURLString else {
            throw LocalFirstError.missingServerURL
        }
        return try await store.withFailover(
            serverURLString: serverURLString,
            resolveTransport: store.transports.simpleFINTransport(for:role:),
            onEndpoint: { _ in }
        ) { transport in
            let support = try await transport.simpleFINStatus(fileID: endpoint.fileID, token: endpoint.token)
            return (support, ServerContext(transport: transport, fileID: endpoint.fileID, token: endpoint.token))
        }
    }

    // MARK: - Provider

    /// One open budget's call identity for the server's SimpleFIN routes.
    struct ServerContext {
        let transport: any SimpleFINServerTransport
        let fileID: String
        let token: String
    }

    /// Where downloads come from: the Actual server's SimpleFIN routes, or
    /// (fallback) the SimpleFIN bridge directly with a device-claimed key.
    enum Provider {
        case server(ServerContext)
        case device(SimpleFINBridgeClient)

        var isDevice: Bool {
            if case .device = self { return true }
            return false
        }

        func remoteAccounts() async throws -> [SimpleFINRemoteAccount] {
            switch self {
            case .server(let context):
                return try await context.transport.simpleFINAccounts(
                    fileID: context.fileID,
                    token: context.token
                ) ?? []
            case .device(let client):
                return try await client.remoteAccounts()
            }
        }

        func transactions(
            accountIDs: [String],
            startDates: [String]
        ) async throws -> SimpleFINTransactionsResponse {
            switch self {
            case .server(let context):
                guard let response = try await context.transport.simpleFINTransactions(
                    fileID: context.fileID,
                    token: context.token,
                    accountIDs: accountIDs,
                    startDates: startDates
                ) else { throw BankSyncWorkflows.BankSyncStoreError.notConfigured }
                return response
            case .device(let client):
                return try await client.transactions(accountIDs: accountIDs, startDates: startDates)
            }
        }
    }

    /// Whether a device-claimed key may take over after the server's status
    /// probe failed: the server could not be reached, or only a gateway in
    /// front of it answered. Any other failure is reported. The provider and
    /// the Bank Sync screen both ask here.
    static func usesDeviceKey(after error: any Error) -> Bool {
        guard let apiError = error as? ActualAPIError, !apiError.isCancellation else { return false }
        switch apiError {
        case .transport, .localNetworkDenied:
            return true
        case .httpStatus(let status):
            return LocalFirstActualStore.gatewayFailureStatuses.contains(status)
        case .serverRejected(let status?, _):
            return LocalFirstActualStore.gatewayFailureStatuses.contains(status)
        default:
            return false
        }
    }

    /// `makeBankSyncProvider`: server `configured == true` wins; otherwise a
    /// device-claimed bridge key; otherwise a device-local configuration error.
    /// A failed status probe falls back to the device key when one exists and
    /// `usesDeviceKey(after:)` allows it, and rethrows otherwise. The
    /// background path passes `deviceFallback: false` — the Phase 5 device
    /// key is never used there.
    func provider(
        budgetID: String,
        deviceFallback: Bool = true
    ) async throws -> Provider {
        let database = try store.requireDatabase(for: budgetID)
        let generation = store.budgetSessionGeneration
        do {
            let (support, context) = try await probeServer(budgetID: budgetID)
            try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
            rememberSupport(support)
            return try resolvedProvider(
                support: support,
                context: context,
                deviceFallback: deviceFallback
            )
        } catch let error as ActualAPIError {
            try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
            if deviceFallback, Self.usesDeviceKey(after: error),
               let device = try deviceClientIfPresent() {
                return .device(device)
            }
            throw error
        }
    }

    /// Uses a just-probed or cached status so `/simplefin/accounts` does not
    /// repeat the capability probe from the same open.
    private func resolvedProvider(
        support: BankSyncServerSupport,
        context: ServerContext,
        deviceFallback: Bool
    ) throws -> Provider {
        if support == .configured {
            return .server(context)
        }
        if !deviceFallback {
            throw BankSyncWorkflows.BankSyncStoreError.serverCannotBankSync
        }
        if let device = try deviceClientIfPresent() {
            return .device(device)
        }
        throw BankSyncWorkflows.BankSyncStoreError.notConfigured
    }

    // MARK: - Device key

    /// Whether a device-claimed SimpleFIN access key is stored. Device-wide:
    /// not budget-scoped, survives budget switches, cleared only by erase
    /// (sign-out) or an explicit disconnect on the Bank Sync screen.
    func hasDeviceKey() throws -> Bool {
        try store.keychain.readSimpleFINAccessURL() != nil
    }

    /// Claims a pasted setup token once and stores the access key in the
    /// Keychain. The key is never returned to callers or logged.
    func claimDeviceToken(_ setupToken: String) async throws {
        let claimed = try await SimpleFINBridgeClient.claim(setupToken: setupToken)
        let base = claimed.baseURL.absoluteString
        let scheme = "https://"
        let hostAndPath = base.lowercased().hasPrefix(scheme) ? base.dropFirst(scheme.count) : base[...]
        let accessURL = "https://\(claimed.username):\(claimed.password)@\(hostAndPath)"
        try store.keychain.saveSimpleFINAccessURL(accessURL)
        store.bankSyncSessionCache.clearSimpleFINRemoteAccounts()
    }

    /// Disconnect forgets the device key only. Links and transactions stay.
    func forgetDeviceKey() throws {
        try store.keychain.removeSimpleFINAccessURL()
        store.bankSyncSessionCache.clearSimpleFINRemoteAccounts()
    }

    private func deviceClientIfPresent() throws -> SimpleFINBridgeClient? {
        guard let stored = try store.keychain.readSimpleFINAccessURL() else { return nil }
        let credentials = try SimpleFINBridgeCredentials.accessCredentials(fromClaimBody: stored)
        let baseURL = try SimpleFINBridgeCredentials.baseURL(fromClaimBody: stored)
        return SimpleFINBridgeClient(
            baseURL: baseURL,
            username: credentials.username,
            password: credentials.password
        )
    }

    // MARK: - Remote accounts

    /// Remote SimpleFIN-side accounts through the resolved provider
    /// (server first, device-claimed bridge fallback).
    func remoteAccounts(budgetID: String) async throws -> [SimpleFINRemoteAccount] {
        let database = try store.requireDatabase(for: budgetID)
        let generation = store.budgetSessionGeneration
        let context = try serverContext(budgetID: budgetID)
        let provider: Provider
        if let cached = cachedSupport() {
            provider = try resolvedProvider(
                support: cached,
                context: context,
                deviceFallback: true
            )
        } else {
            provider = try await self.provider(budgetID: budgetID)
        }
        let accounts = try await provider.remoteAccounts()
        try store.requireSyncSession(database: database, budgetID: budgetID, generation: generation)
        rememberRemoteAccounts(accounts)
        return accounts
    }

    // MARK: - Context

    private func serverContext(budgetID: String) throws -> ServerContext {
        let endpoint = try store.bankSync.bankSyncServerEndpoint(budgetID: budgetID)
        return ServerContext(
            transport: try store.transports.simpleFINTransport(for: endpoint.url, role: endpoint.role),
            fileID: endpoint.fileID,
            token: endpoint.token
        )
    }

    private func rememberSupport(_ support: BankSyncServerSupport) {
        guard let serverURL = store.openedServerURLString, let fileID = store.openedCloudFileID else {
            return
        }
        store.bankSyncSessionCache.rememberSimpleFINSupport(support, for: serverURL, fileID: fileID)
    }

    private func rememberRemoteAccounts(_ accounts: [SimpleFINRemoteAccount]) {
        guard let serverURL = store.openedServerURLString, let fileID = store.openedCloudFileID else {
            return
        }
        store.bankSyncSessionCache.rememberSimpleFINRemoteAccounts(accounts, for: serverURL, fileID: fileID)
    }
}
