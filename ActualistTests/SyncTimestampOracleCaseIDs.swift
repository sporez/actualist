import Foundation

/// Case ids of the SyncTimestamp fixture that the replay runs. Written out so a new fixture case fails the
/// partition test until it is replayed or listed oracle-only in the manifest
/// (`scripts/sync-timestamp-parity/README.md`).
enum SyncTimestampOracleCaseIDs {
    nonisolated static let parse: [String] = [
        "parse-zero", "parse-max", "parse-typical", "parse-node-lowercase", "parse-node-uppercase",
        "parse-node-mixed-case", "parse-node-non-hex-letters", "parse-node-one-character",
        "parse-node-eight-characters", "parse-node-fifteen-characters", "parse-node-seventeen-characters",
        "parse-counter-lowercase", "parse-counter-zero", "parse-counter-one", "parse-counter-ffff",
        "parse-counter-fffe", "parse-counter-8000", "parse-millis-000", "parse-millis-001", "parse-millis-999",
        "parse-leap-day", "parse-century-leap-day", "parse-year-end", "parse-epoch-plus-one-millisecond",
        "parse-year-2100", "parse-year-9999-start", "parse-empty", "parse-space", "parse-word", "parse-zero-digit",
        "parse-upstream-short-fields", "parse-before-epoch", "parse-one-millisecond-before-epoch", "parse-year-zero",
        "parse-year-five-digits", "parse-year-two-digits", "parse-year-extended-positive",
        "parse-year-extended-negative", "parse-counter-five-digits-too-large", "parse-counter-fffff",
        "parse-counter-not-hex", "parse-counter-empty", "parse-counter-minus-sign-part", "parse-missing-node",
        "parse-missing-counter-and-node", "parse-node-with-dash", "parse-too-many-parts", "parse-month-13",
        "parse-month-00", "parse-day-00", "parse-day-32", "parse-hour-25", "parse-minute-60", "parse-second-60",
        "parse-actualist-pending-draft", "parse-april-31", "parse-february-30", "parse-february-29-common-year",
        "parse-february-29-century-common-year", "parse-hour-24-midnight", "parse-wall-no-millis",
        "parse-wall-two-digit-millis", "parse-wall-one-digit-millis", "parse-wall-four-digit-millis",
        "parse-wall-no-zone-letter", "parse-wall-lowercase-zone-letter", "parse-wall-lowercase-t",
        "parse-wall-space-separator", "parse-wall-date-only", "parse-wall-offset-compact", "parse-wall-offset-colon",
        "parse-wall-offset-negative", "parse-wall-leading-space", "parse-wall-no-seconds", "parse-wall-short-fields",
        "parse-wall-slashes", "parse-counter-one-digit", "parse-counter-two-digits", "parse-counter-three-digits",
        "parse-counter-five-digits-in-range", "parse-counter-trailing-junk", "parse-counter-hex-prefix",
        "parse-counter-plus-sign", "parse-counter-leading-space", "parse-counter-trailing-space",
        "parse-counter-fullwidth-digits", "parse-node-empty", "parse-node-underscore", "parse-node-space",
        "parse-node-leading-space", "parse-node-dot", "parse-node-colon", "parse-node-accented", "parse-node-emoji",
        "parse-node-newline", "parse-node-sixteen-punctuation", "parse-trailing-space",
    ]

    nonisolated static let order: [String] = [
        "order-millis-later", "order-millis-earlier", "order-counter-later", "order-counter-earlier",
        "order-counter-beats-node", "order-node-tiebreak", "order-node-tiebreak-reversed", "order-node-case",
        "order-node-padding-equal", "order-node-padding-sorts-first", "order-identical",
        "order-counter-lowercase-equal", "order-zero-before-first-write", "order-max-after-everything",
        "order-year-order",
    ]

    nonisolated static let since: [String] = [
        "since-drift-ceiling", "since-drift-ceiling-at-epoch", "since-nothing-stored",
    ]

    nonisolated static let clientIDs: [String] = [
        "clientid-typical", "clientid-digits-first", "clientid-all-zero", "clientid-all-f",
        "clientid-leading-zeros-in-tail",
    ]

    nonisolated static let clocks: [String] = [
        "clock-send-from-epoch", "clock-send-monotonic", "clock-send-stutter", "clock-send-regress",
        "clock-send-regress-to-drift-limit", "clock-send-before-epoch", "clock-send-counter-overflow",
        "clock-send-counter-already-at-limit", "clock-send-65536-sends-then-overflow",
        "clock-send-initial-at-drift-limit", "clock-send-initial-over-drift-limit", "clock-send-initial-far-future",
        "clock-send-initial-counter-ffff-future-ok", "clock-node-lowercase-hex", "clock-node-uppercase",
        "clock-node-short", "clock-node-one-character", "clock-node-long-keeps-last-sixteen", "clock-node-empty",
        "clock-recv-older-than-wall-clock", "clock-recv-at-wall-clock", "clock-recv-at-wall-clock-high-counter",
        "clock-recv-future-one-second", "clock-recv-future-at-drift-limit", "clock-recv-future-over-drift-limit",
        "clock-recv-far-future", "clock-recv-counter-ffff-in-the-future", "clock-recv-counter-ffff-in-the-past",
        "clock-recv-counter-ffff-at-wall-clock", "clock-recv-counter-fffe-in-the-future", "clock-recv-local-counter-ffff", "clock-recv-same-node",
        "clock-recv-invalid-text", "clock-recv-text-past-the-year-limit", "clock-recv-text-date-only-wall-time",
        "clock-recv-text-short-counter", "clock-recv-text-node-with-underscore",
        "clock-recv-drift-leaves-clock-unchanged", "clock-recv-overflow-leaves-clock-unchanged",
        "clock-recv-then-send-future-message", "clock-recv-then-send-older-message",
        "clock-recv-then-send-next-millisecond", "clock-recv-then-send-equal-millis-higher-counter",
        "clock-recv-then-send-equal-millis-lower-counter", "clock-recv-then-send-message-older-than-clock",
        "clock-recv-then-send-local-clock-ahead", "clock-recv-then-send-twice",
        "clock-recv-then-send-after-wall-clock-passes-the-message", "clock-recv-batch-ok",
        "clock-recv-batch-latest-over-drift", "clock-recv-batch-latest-within-drift", "clock-recv-batch-invalid-text",
        "clock-recv-batch-empty", "clock-recv-batch-counter-ffff-latest",
    ]

    nonisolated static let servers: [String] = [
        "server-valid", "server-valid-batch", "server-empty-batch", "server-epoch-timestamp", "server-max-timestamp",
        "server-at-drift-limit", "server-over-drift-limit", "server-far-future", "server-drift-uses-the-server-clock",
        "server-malformed-word", "server-malformed-empty", "server-malformed-counter-too-large",
        "server-malformed-before-epoch", "server-malformed-month-13", "server-malformed-missing-node",
        "server-malformed-node-with-dash", "server-malformed-pending-draft", "server-lenient-date-only",
        "server-lenient-no-millis", "server-lenient-short-counter", "server-lenient-node-underscore",
        "server-lenient-node-empty", "server-lenient-lowercase-counter", "server-batch-bad-last-rejects-all",
        "server-batch-drift-then-malformed", "server-batch-malformed-then-drift", "server-batch-valid-then-drift",
        "server-rejected-batch-stores-nothing-then-valid-batch-succeeds", "server-duplicate-inside-batch",
    ]
}
