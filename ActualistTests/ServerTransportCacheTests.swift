import Foundation
import Testing
@testable import Actualist

/// `ServerTransportCache` keeps one client per endpoint role and URL until
/// something that can change the connection or its custom headers drops them.
@MainActor
struct ServerTransportCacheTests {
    private let url = URL(string: "https://primary.example")!

    /// The client itself, held so its address cannot be reused by a later
    /// client while the test compares them.
    private func object(_ transport: Any) -> AnyObject {
        transport as AnyObject
    }

    private func makeStore(backend: any KeychainBackend = FakeKeychainBackend()) -> LocalFirstActualStore {
        let keychain = KeychainStore(service: UUID().uuidString, account: "token", backend: backend)
        let root = FileManager.default.temporaryDirectory
            .appending(path: "ServerTransportCache-\(UUID().uuidString)", directoryHint: .isDirectory)
        return LocalFirstActualStore(keychain: keychain, fileManager: BudgetFileManager(applicationSupportURL: root))
    }

    @Test func everyClientIsReusedUntilReset() throws {
        let store = makeStore()
        let sync = try object(store.transports.syncTransport(for: url))
        let enableBanking = try object(store.transports.enableBankingTransport(for: url))
        #expect(try object(store.transports.syncTransport(for: url)) === sync)
        #expect(try object(store.transports.enableBankingTransport(for: url)) === enableBanking)

        store.reset()

        #expect(try object(store.transports.syncTransport(for: url)) !== sync)
        #expect(try object(store.transports.enableBankingTransport(for: url)) !== enableBanking)
    }

    @Test func savingCustomHeadersDropsTheEnableBankingClient() throws {
        let store = makeStore()
        let before = try object(store.transports.enableBankingTransport(for: url))
        try store.saveCustomHTTPHeaders(.init(
            primary: try EndpointCustomHTTPHeaders(url: url, headers: [.init(name: "X-Primary", value: "secret")]),
            fallback: nil
        ))
        #expect(try object(store.transports.enableBankingTransport(for: url)) !== before)
    }

    /// Erase resets the store, waits for commits to drain, then removes the
    /// credentials. A client built in between carries the custom headers that
    /// are about to be removed, so erase must drop it once they are gone.
    @Test func eraseDropsAClientBuiltBeforeTheHeadersWereRemoved() throws {
        let backend = DeleteObservingKeychainBackend()
        let store = makeStore(backend: backend)
        try store.saveCustomHTTPHeaders(.init(
            primary: try EndpointCustomHTTPHeaders(url: url, headers: [.init(name: "X-Primary", value: "secret")]),
            fallback: nil
        ))
        var builtDuringErase: [AnyObject] = []
        backend.onFirstDelete = {
            let built: [Any?] = [
                try? store.transports.syncTransport(for: url),
                try? store.transports.connectionTransport(for: url),
                try? store.transports.simpleFINTransport(for: url),
                try? store.transports.enableBankingTransport(for: url),
            ]
            builtDuringErase = built.compactMap { $0.map(object) }
        }

        try store.eraseLocalDataBeforeFirstSession()

        #expect(builtDuringErase.count == 4)
        let afterErase = try [
            object(store.transports.syncTransport(for: url)),
            object(store.transports.connectionTransport(for: url)),
            object(store.transports.simpleFINTransport(for: url)),
            object(store.transports.enableBankingTransport(for: url)),
        ]
        #expect(!afterErase.contains { after in builtDuringErase.contains { $0 === after } })
    }
}

/// Runs a main-actor closure the first time a Keychain item is deleted, then
/// forwards every call to a `FakeKeychainBackend`. The store deletes
/// credentials synchronously on the main actor.
private final class DeleteObservingKeychainBackend: KeychainBackend, @unchecked Sendable {
    private let fake = FakeKeychainBackend()
    var onFirstDelete: (@MainActor () -> Void)?

    func copyMatching(_ query: CFDictionary, result: UnsafeMutablePointer<AnyObject?>?) -> OSStatus {
        fake.copyMatching(query, result: result)
    }

    func update(_ query: CFDictionary, attributes: CFDictionary) -> OSStatus {
        fake.update(query, attributes: attributes)
    }

    func add(_ query: CFDictionary, result: UnsafeMutablePointer<AnyObject?>?) -> OSStatus {
        fake.add(query, result: result)
    }

    func delete(_ query: CFDictionary) -> OSStatus {
        if let hook = onFirstDelete {
            onFirstDelete = nil
            MainActor.assumeIsolated { hook() }
        }
        return fake.delete(query)
    }
}
