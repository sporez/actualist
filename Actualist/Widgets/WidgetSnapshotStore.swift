import Darwin
import Foundation

struct WidgetSnapshotStore: Sendable {
    var directoryURL: URL?
    private static let stagingPrefix = ".WidgetSnapshot-"

    static var live: WidgetSnapshotStore {
        WidgetSnapshotStore(
            directoryURL: FileManager.default.containerURL(
                forSecurityApplicationGroupIdentifier: WidgetAppGroup.identifier
            )
        )
    }

    private var fileURL: URL? {
        directoryURL?.appending(path: "WidgetSnapshot.json")
    }

    func load() -> WidgetSnapshot? {
        guard let fileURL else {
            return nil
        }
        guard let data = try? Data(contentsOf: fileURL) else {
            return nil
        }
        guard let snapshot = try? makeDecoder().decode(WidgetSnapshot.self, from: data) else {
            return nil
        }
        guard snapshot.schemaVersion == WidgetSnapshot.currentSchemaVersion else {
            return nil
        }
        return snapshot
    }

    func save(_ snapshot: WidgetSnapshot) throws {
        let staged = try stage(snapshot)
        defer { staged.discard() }
        try staged.promote()
    }

    struct StagedSnapshot: Sendable {
        fileprivate let temporary: URL
        fileprivate let destination: URL

        func promote() throws {
            // Same directory, so readers see either complete file, even on first publication.
            guard Darwin.rename(temporary.path, destination.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }

        func discard() {
            try? FileManager.default.removeItem(at: temporary)
        }
    }

    @concurrent
    func stageOffMain(_ snapshot: WidgetSnapshot) async throws -> StagedSnapshot {
        try stage(snapshot)
    }

    private func stage(_ snapshot: WidgetSnapshot) throws -> StagedSnapshot {
        guard let directoryURL, let fileURL else {
            throw WidgetSnapshotStoreError.appGroupUnavailable
        }
        try FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        var url = directoryURL.appending(path: Self.stagingPrefix + UUID().uuidString)
        // Never lock a file here: iOS kills an app that is suspended while it holds a
        // lock in the App Group container (0xdead10cc).
        let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        let staged = StagedSnapshot(temporary: url, destination: fileURL)
        do {
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try url.setResourceValues(values)
            #if os(iOS)
            try FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: url.path
            )
            #endif
            try file.write(contentsOf: makeEncoder().encode(snapshot))
            return staged
        } catch {
            staged.discard()
            throw error
        }
    }

    /// Reads and decodes off the main thread; the file is read and JSON-decoded in full.
    @concurrent
    func loadOffMain() async -> WidgetSnapshot? {
        load()
    }

    /// Removes every staging file, including one still being written. Only the app writes
    /// here, and it calls this before its first publication or after a clear has
    /// invalidated the ones in flight, so no file removed here could still be promoted.
    func removeStagingFiles() {
        guard let directoryURL,
              let names = try? FileManager.default.contentsOfDirectory(atPath: directoryURL.path) else { return }
        for name in names where name.hasPrefix(Self.stagingPrefix) {
            let suffix = String(name.dropFirst(Self.stagingPrefix.count))
            guard UUID(uuidString: suffix)?.uuidString == suffix else { continue }
            Darwin.unlink(directoryURL.appending(path: name).path)
        }
    }

    /// Returns whether a saved snapshot existed and was removed.
    @discardableResult
    func clear() -> Bool {
        removeStagingFiles()
        guard let fileURL else {
            return false
        }
        return (try? FileManager.default.removeItem(at: fileURL)) != nil
    }

    private func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

enum WidgetSnapshotStoreError: Error {
    case appGroupUnavailable
}
