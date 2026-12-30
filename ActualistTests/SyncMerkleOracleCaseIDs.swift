import Foundation

/// Case ids of the SyncMerkle fixture. Listed here, not read from the fixture, so a new fixture
/// case fails the partition test until it is replayed; the lists track
/// `sync-merkle-manifest.json` (see `scripts/parity/sync-merkle/README.md`).
enum SyncMerkleOracleCaseIDs {
    nonisolated static let named: [String] = [
        "named-empty-noop",
        "named-shared-only",
        "named-pending-1",
        "named-pending-499",
        "named-pending-500",
        "named-pending-501",
        "named-pending-1600",
        "named-server-newer-only",
        "named-server-older-message",
        "named-server-older-many",
        "named-client-unsent-one",
        "named-client-unsent-many",
        "named-client-unsent-and-server-older",
        "named-commit-during-request-1",
        "named-commit-during-request-2",
        "named-commit-during-request-3",
        "named-server-receives-during-request-1",
        "named-server-receives-during-request-2",
        "named-phantom",
        "named-phantom-with-pending",
        "named-mix-all",
    ]

    /// Seeded random cases (seed in the manifest): `gen-001` to `gen-200`, as `GENERATED_CASES`
    /// in `cases.mjs` counts them.
    nonisolated static let generated: [String] = (1...200).map { String(format: "gen-%03d", $0) }

    nonisolated static let replayed: [String] = named + generated
}
