import Darwin
import Foundation

/// The files of the watch connection, in each device's App Group container. On the watch they
/// are the saved state, which complications read without opening the app, and the outbox. The
/// phone keeps only its count of the states it sent.
struct WatchFileStore: Sendable {
    let directoryURL: URL?
    private static let stateName = "WatchState.json"
    private static let outboxName = "WatchOutbox.json"

    static var live: WatchFileStore {
        WatchFileStore(directoryURL: FileManager.default.containerURL(
            forSecurityApplicationGroupIdentifier: AppInstallationIdentity.current.appGroupIdentifier
        ))
    }

    func loadState() -> WatchBudgetState? {
        let state: WatchBudgetState? = load(Self.stateName)
        return state?.schemaVersion == WatchBudgetState.currentSchemaVersion ? state : nil
    }

    func save(_ state: WatchBudgetState) throws {
        try save(state, as: Self.stateName)
    }

    /// Complications then ask for the phone instead of showing numbers that no longer apply.
    func removeState() { remove(Self.stateName) }

    /// Empty when nothing was saved. Throws when the file is there but cannot be read, as
    /// before the watch's first unlock, so the caller never replaces entries it did not see.
    /// A file that no longer decodes is kept under another name, because nothing here could
    /// read it again. Files are replaced whole, so a crash cannot leave such a file behind.
    func loadOutbox() throws -> WatchOutbox {
        guard let url = directoryURL?.appending(path: Self.outboxName) else { throw CocoaError(.fileNoSuchFile) }
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return WatchOutbox()
        }
        do {
            return try JSONDecoder().decode(WatchOutbox.self, from: data)
        } catch {
            try FileManager.default.moveItem(at: url, to: url.appendingPathExtension(UUID().uuidString))
            return WatchOutbox()
        }
    }

    func save(_ outbox: WatchOutbox) throws {
        try save(outbox, as: Self.outboxName)
    }

    func remove(_ name: String) {
        guard let url = directoryURL?.appending(path: name) else { return }
        try? FileManager.default.removeItem(at: url)
    }

    func load<Value: Decodable>(_ name: String) -> Value? {
        guard let url = directoryURL?.appending(path: name), let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Value.self, from: data)
    }

    /// Either the old file stays or the new one is complete, so a thrown error always means
    /// that nothing changed.
    func save(_ value: some Encodable, as name: String) throws {
        guard let directoryURL else { throw CocoaError(.fileNoSuchFile) }
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        var staged = directoryURL.appending(path: "\(name).staged")
        try JSONEncoder().encode(value).write(
            to: staged, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        )
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try staged.setResourceValues(values)
        guard Darwin.rename(staged.path, directoryURL.appending(path: name).path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}
