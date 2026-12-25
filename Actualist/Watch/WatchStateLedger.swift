import Foundation

/// Numbers the states the phone sends and remembers an erase the watch was not told about.
///
/// Kept in a file that backups leave out. A phone restored from a backup would otherwise count
/// from an old number, and the watch would ignore it until the count caught up.
@MainActor
final class WatchStateLedger {
    struct Record: Codable, Equatable, Sendable {
        var issuer = UUID()
        var number = 0
        /// True from an erase until a state that replaces the old numbers was handed over.
        var owesClear = false
    }

    private static let fileName = "WatchStateLedger.json"
    private let files: WatchFileStore
    private var record: Record

    init(files: WatchFileStore) {
        self.files = files
        record = files.load(Self.fileName) ?? Record()
    }

    func next() -> WatchStateOrder {
        record.number += 1
        save()
        return WatchStateOrder(issuer: record.issuer, number: record.number)
    }

    var owesClear: Bool {
        get { record.owesClear }
        set {
            guard record.owesClear != newValue else { return }
            record.owesClear = newValue
            save()
        }
    }

    /// Unsaved numbers would be given out again after a relaunch, so the next launch then
    /// starts under a new name.
    private func save() {
        do { try files.save(record, as: Self.fileName) } catch { files.remove(Self.fileName) }
    }
}
