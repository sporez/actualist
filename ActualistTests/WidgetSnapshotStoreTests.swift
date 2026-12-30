import Darwin
import Foundation
import Testing
@testable import Actualist

struct WidgetSnapshotStoreTests {
    @Test func roundTripsAndClearsSnapshot() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "WidgetSnapshotStoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WidgetSnapshotStore(directoryURL: directory)
        let snapshot = makeSnapshot()

        try store.save(snapshot)

        #expect(store.load() == snapshot)
        let other = WidgetSnapshotStore(directoryURL: directory)
        let abandoned = directory.appending(path: ".WidgetSnapshot-\(UUID().uuidString)")
        let unrelated = directory.appending(path: ".WidgetSnapshot-backup")
        try Data().write(to: abandoned)
        try Data().write(to: unrelated)
        store.removeStagingFiles()
        #expect(store.load() == snapshot)
        #expect(!FileManager.default.fileExists(atPath: abandoned.path))
        try Data().write(to: abandoned)
        let inFlight = try await other.stageOffMain(snapshot)
        #expect(store.clear())
        #expect(store.load() == nil)
        #expect(!FileManager.default.fileExists(atPath: abandoned.path))
        #expect(FileManager.default.fileExists(atPath: unrelated.path))
        #expect(throws: POSIXError.self) { try inFlight.promote() }
        #expect(store.load() == nil)
    }

    /// iOS kills an app that is suspended while it holds a file lock in the App Group
    /// container (0xdead10cc), and a publication can still be running at that moment.
    @Test func aStagedSnapshotHoldsNoFileLock() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "WidgetSnapshotStoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let staged = try await WidgetSnapshotStore(directoryURL: directory).stageOffMain(makeSnapshot())
        defer { staged.discard() }
        let name = try #require(FileManager.default.contentsOfDirectory(atPath: directory.path).first)

        let fd = Darwin.open(directory.appending(path: name).path, O_RDONLY | O_EXLOCK | O_NONBLOCK)
        defer { if fd >= 0 { Darwin.close(fd) } }

        #expect(fd >= 0, "the staging file is locked")
    }

    @Test func rejectsUnknownSchemaVersion() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "WidgetSnapshotStoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WidgetSnapshotStore(directoryURL: directory)
        var snapshot = makeSnapshot()
        snapshot.schemaVersion += 1

        try store.save(snapshot)

        #expect(store.load() == nil)
    }

    /// A schema-2 file has no balance tone, so the widget shows nothing until the
    /// app writes a current snapshot.
    @Test func discardsASchemaTwoSnapshot() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "WidgetSnapshotStoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WidgetSnapshotStore(directoryURL: directory)
        try store.save(makeSnapshot())
        let file = directory.appending(path: "WidgetSnapshot.json")
        var json = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        json["schemaVersion"] = 2
        var categories = try #require(json["categories"] as? [[String: Any]])
        categories[0]["balanceTone"] = nil
        json["categories"] = categories
        try JSONSerialization.data(withJSONObject: json).write(to: file)

        #expect(store.load() == nil)
    }

    /// A schema-3 file holds yen, won and rial amounts in whole units, which would read 100 times
    /// too small now, so the widget waits for a fresh snapshot.
    @Test func discardsASchemaThreeSnapshot() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "WidgetSnapshotStoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WidgetSnapshotStore(directoryURL: directory)
        var snapshot = makeSnapshot()
        snapshot.schemaVersion = 3

        try store.save(snapshot)

        #expect(store.load() == nil)
    }

    @Test func roundTripsACautionTone() throws {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "WidgetSnapshotStoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WidgetSnapshotStore(directoryURL: directory)
        try store.save(makeSnapshot())

        #expect(store.load()?.categories.map(\.balanceTone) == [.caution])
    }

    private func makeSnapshot() -> WidgetSnapshot {
        WidgetSnapshot(
            schemaVersion: WidgetSnapshot.currentSchemaVersion,
            budgetID: "budget",
            budgetName: "Household",
            month: "2026-07",
            privacyEnabled: false,
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            categories: [
                WidgetCategorySnapshot(
                    id: "groceries",
                    displayName: "Groceries",
                    group: "Everyday",
                    isHidden: false,
                    availableMinorUnits: 12_345,
                    formattedAvailable: "$123.45",
                    balanceTone: .caution
                )
            ]
        )
    }
}
