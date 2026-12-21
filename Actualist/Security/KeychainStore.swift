import Foundation
import Security

enum KeychainReadError: LocalizedError, Equatable {
    case unavailable(OSStatus)
    case unreadable

    var errorDescription: String? {
        switch self {
        case .unavailable:
            "Actualist could not read your saved sign-in. Your budget data has not changed. Unlock your device and try again."
        case .unreadable:
            "Actualist could not read your saved sign-in. Your budget data has not changed."
        }
    }

    var diagnosticDescription: String {
        switch self {
        case .unavailable(let status): "Credential access unavailable (OSStatus: \(status))."
        case .unreadable: "Saved credential unreadable."
        }
    }
}

protocol KeychainBackend: Sendable {
    func copyMatching(_ query: CFDictionary, result: UnsafeMutablePointer<AnyObject?>?) -> OSStatus
    func update(_ query: CFDictionary, attributes: CFDictionary) -> OSStatus
    func add(_ query: CFDictionary, result: UnsafeMutablePointer<AnyObject?>?) -> OSStatus
    func delete(_ query: CFDictionary) -> OSStatus
}

struct SystemKeychainBackend: KeychainBackend, Sendable {
    func copyMatching(_ query: CFDictionary, result: UnsafeMutablePointer<AnyObject?>?) -> OSStatus {
        SecItemCopyMatching(query, result)
    }

    func update(_ query: CFDictionary, attributes: CFDictionary) -> OSStatus {
        SecItemUpdate(query, attributes)
    }

    func add(_ query: CFDictionary, result: UnsafeMutablePointer<AnyObject?>?) -> OSStatus {
        SecItemAdd(query, result)
    }

    func delete(_ query: CFDictionary) -> OSStatus {
        SecItemDelete(query)
    }
}

struct KeychainStore: Sendable {
    static let actualist = KeychainStore(
        service: AppInstallationIdentity.current.keychainService, account: "actual-sync-token"
    )
    /// Device-wide SimpleFIN bridge access URL account (device-claim
    /// fallback, bank-sync plan Phase 5). Not budget-scoped: it survives
    /// budget switches and is only wiped with local data (erase) or an
    /// explicit disconnect on the Bank Sync screen. Never logged.
    static let defaultSimpleFINAccessKeyAccount = "simplefin-access-url"
    /// Instance-level so test backends can isolate the device key;
    /// production uses the default constant.
    var simplefinAccessKeyAccount = KeychainStore.defaultSimpleFINAccessKeyAccount

    let service: String
    let account: String
    let backend: any KeychainBackend

    init(
        service: String,
        account: String,
        simplefinAccessKeyAccount: String = KeychainStore.defaultSimpleFINAccessKeyAccount,
        backend: any KeychainBackend = SystemKeychainBackend()
    ) {
        self.service = service
        self.account = account
        self.simplefinAccessKeyAccount = simplefinAccessKeyAccount
        self.backend = backend
    }

    // One item makes a multi-endpoint editor Save atomic, while each endpoint
    // retains its own origin and fields. Accessibility follows the same service.
    private var customHeadersItem: KeychainStore {
        scoped(account: "custom-http-headers")
    }

    func readCustomHTTPHeaders() throws -> CustomHTTPHeaderConfiguration {
        try readCustomHTTPHeadersIfPresent() ?? .init()
    }

    func readCustomHTTPHeadersIfPresent() throws -> CustomHTTPHeaderConfiguration? {
        guard let data = try customHeadersItem.readData() else { return nil }
        guard let configuration = try? JSONDecoder().decode(CustomHTTPHeaderConfiguration.self, from: data) else {
            throw KeychainReadError.unreadable
        }
        return configuration
    }

    func saveCustomHTTPHeaders(_ configuration: CustomHTTPHeaderConfiguration) throws {
        for role in ActualServerEndpointRole.allCases {
            if let endpoint = configuration[role] { _ = try HTTPHeaderFields(endpoint: endpoint) }
        }
        if configuration.primary == nil && configuration.fallback == nil {
            try removeCustomHTTPHeaders()
        } else {
            try customHeadersItem.saveData(JSONEncoder().encode(configuration))
        }
    }

    func removeCustomHTTPHeaders() throws {
        try customHeadersItem.deleteData(operation: "remove custom headers")
    }

    func readActualSyncToken(emptyAsAbsent: Bool = false) throws -> String? {
        guard let data = try readData() else { return nil }
        if emptyAsAbsent && data.isEmpty { return nil }
        guard let value = String(data: data, encoding: .utf8),
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw KeychainReadError.unreadable
        }
        return value
    }

    func saveActualSyncToken(_ token: String) throws {
        try saveData(Data(token.trimmingCharacters(in: .whitespacesAndNewlines).utf8))
    }

    func removeActualSyncToken() throws {
        try deleteData(operation: "remove the sync token")
    }

    func readSimpleFINAccessURL() throws -> String? {
        guard let data = try scoped(account: simplefinAccessKeyAccount).readData() else { return nil }
        guard let value = String(data: data, encoding: .utf8),
              !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw KeychainReadError.unreadable
        }
        guard (try? SimpleFINBridgeCredentials.accessCredentials(fromClaimBody: value)) != nil,
              (try? SimpleFINBridgeCredentials.baseURL(fromClaimBody: value)) != nil else {
            throw KeychainReadError.unreadable
        }
        return value
    }

    func saveSimpleFINAccessURL(_ value: String) throws {
        try scoped(account: simplefinAccessKeyAccount).saveData(Data(value.utf8))
    }

    func removeSimpleFINAccessURL() throws {
        try scoped(account: simplefinAccessKeyAccount)
            .deleteData(operation: "remove the SimpleFIN access key")
    }

    func readLocalFirstEncryptionKey(fileID: String, keyID: String) throws -> Data? {
        guard let data = try scoped(account: Self.encryptionKeyAccount(fileID: fileID, keyID: keyID)).readData() else {
            return nil
        }
        guard data.count == 32 else { throw KeychainReadError.unreadable }
        return data
    }

    func saveLocalFirstEncryptionKey(_ keyData: Data, fileID: String, keyID: String) throws {
        try scoped(account: Self.encryptionKeyAccount(fileID: fileID, keyID: keyID)).saveData(keyData)
    }

    func removeLocalFirstEncryptionKey(fileID: String, keyID: String) throws {
        try scoped(account: Self.encryptionKeyAccount(fileID: fileID, keyID: keyID))
            .deleteData(operation: "remove the budget encryption key")
    }

    func removeAllLocalFirstEncryptionKeys() throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitAll
        ]

        var result: AnyObject?
        let status = backend.copyMatching(query as CFDictionary, result: &result)
        if status == errSecItemNotFound {
            return
        }
        guard status == errSecSuccess else {
            throw LocalFirstError.keychainFailure("list budget encryption keys", status)
        }

        let items = result as? [[String: Any]] ?? []
        for item in items {
            guard let account = item[kSecAttrAccount as String] as? String,
                  account.hasPrefix(Self.encryptionKeyAccountPrefix) else {
                continue
            }
            try scoped(account: account).deleteData(operation: "remove budget encryption keys")
        }
    }

    func promoteAllItemsForBackgroundRefresh() throws {
        let attributes = [
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        // Promote every item in one Keychain operation.
        let status = backend.update(
            allServiceItemsQuery() as CFDictionary,
            attributes: attributes as CFDictionary
        )
        guard status == errSecSuccess else {
            throw LocalFirstError.keychainFailure(
                "promote credentials for background refresh",
                status
            )
        }
    }

    private func scoped(account: String) -> KeychainStore {
        KeychainStore(service: service, account: account, backend: backend)
    }

    private static let encryptionKeyAccountPrefix = "actual-encryption-key:"

    private static func encryptionKeyAccount(fileID: String, keyID: String) -> String {
        "\(encryptionKeyAccountPrefix)\(fileID):\(keyID)"
    }

    private func readData() throws -> Data? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: AnyObject?
        let status = backend.copyMatching(query as CFDictionary, result: &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainReadError.unavailable(status) }
        guard let data = result as? Data else { throw KeychainReadError.unreadable }
        return data
    }

    private func saveData(_ data: Data) throws {
        let query = baseQuery()
        let attributes: [String: Any] = [
            kSecValueData as String: data
        ]

        let status = backend.update(query as CFDictionary, attributes: attributes as CFDictionary)
        if status == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = try accessibilityForNewItem()
            let addStatus = backend.add(addQuery as CFDictionary, result: nil)
            guard addStatus == errSecSuccess else {
                throw LocalFirstError.keychainFailure("save Keychain data", addStatus)
            }
            return
        }

        guard status == errSecSuccess else {
            throw LocalFirstError.keychainFailure("save Keychain data", status)
        }
    }

    private func deleteData(operation: String) throws {
        let status = backend.delete(baseQuery() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw LocalFirstError.keychainFailure(operation, status)
        }
    }

    private func accessibilityForNewItem() throws -> CFString {
        var query = allServiceItemsQuery()
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitAll

        var result: AnyObject?
        let status = backend.copyMatching(query as CFDictionary, result: &result)
        if status == errSecItemNotFound {
            return kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        }
        guard status == errSecSuccess else {
            throw LocalFirstError.keychainFailure(
                "inspect credential accessibility",
                status
            )
        }

        let items = result as? [[String: Any]] ?? []
        let promotedAccessibility = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String
        // Synchronizable promotion is one-way for this service.
        if items.contains(where: {
            ($0[kSecAttrAccessible as String] as? String) == promotedAccessibility
        }) {
            return kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        }
        return kSecAttrAccessibleWhenUnlockedThisDeviceOnly
    }

    private func allServiceItemsQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrSynchronizable as String: false
        ]
    }

    private func baseQuery() -> [String: Any] {
        var query = allServiceItemsQuery()
        query[kSecAttrAccount as String] = account
        return query
    }
}
