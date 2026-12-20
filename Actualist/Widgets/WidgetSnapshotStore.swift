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
        fileprivate let lease: FileHandle

        func promote() throws {
            // Same directory, so readers see either complete file, even on first publication.
            guard Darwin.rename(temporary.path, destination.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }

        func discard() {
            try? FileManager.default.removeItem(at: temporary)
            try? lease.close()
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
        // Lock the inode at creation and keep it through promotion or discard.
        // Process death releases the lock even if the file survives.
        let fd = Darwin.open(url.path, O_WRONLY | O_CREAT | O_EXCL | O_EXLOCK, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let lease = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        let staged = StagedSnapshot(temporary: url, destination: fileURL, lease: lease)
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
            try lease.write(contentsOf: makeEncoder().encode(snapshot))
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

    func removeAbandonedStages() {
        guard let directoryURL,
              let names = try? FileManager.default.contentsOfDirectory(atPath: directoryURL.path) else { return }
        for name in names where name.hasPrefix(Self.stagingPrefix) {
            let suffix = String(name.dropFirst(Self.stagingPrefix.count))
            guard UUID(uuidString: suffix)?.uuidString == suffix else { continue }
            let path = directoryURL.appending(path: name).path
            let fd = Darwin.open(path, O_RDONLY | O_EXLOCK | O_NONBLOCK | O_NOFOLLOW)
            guard fd >= 0 else { continue }
            defer { Darwin.close(fd) }
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else { continue }
            Darwin.unlink(path)
        }
    }

    /// Returns whether a saved snapshot existed and was removed.
    @discardableResult
    func clear() -> Bool {
        removeAbandonedStages()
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
