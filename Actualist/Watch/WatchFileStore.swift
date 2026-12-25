import Foundation

/// The watch's saved state and outbox. Both are in the watch's App Group container, so
/// complications read the state without opening the app.
struct WatchFileStore: Sendable {
    let directoryURL: URL?

    static var live: WatchFileStore {
        WatchFileStore(directoryURL: FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: AppInstallationIdentity.current.appGroupIdentifier
        ))
    }

    func loadState() -> WatchBudgetState? {
        let state: WatchBudgetState? = load("WatchState.json")
        return state?.schemaVersion == WatchBudgetState.currentSchemaVersion ? state : nil
    }

    func save(_ state: WatchBudgetState) throws {
        try save(state, as: "WatchState.json")
    }

    func loadOutbox() -> WatchOutbox {
        load("WatchOutbox.json") ?? WatchOutbox()
    }

    func save(_ outbox: WatchOutbox) throws {
        try save(outbox, as: "WatchOutbox.json")
    }

    private func load<Value: Decodable>(_ name: String) -> Value? {
        guard let url = directoryURL?.appending(path: name), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    private func save(_ value: some Encodable, as name: String) throws {
        guard let directoryURL else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        var url = directoryURL.appending(path: name)
        try JSONEncoder().encode(value).write(
            to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }
}
