import Foundation

/// Case ids of the BankSync fixture, grouped by family. Written out so a new fixture case fails the
/// partition test until it is replayed or marked oracle-only; the lists track `bank-sync-manifest.json`
/// (see `scripts/bank-sync-parity/README.md`, "Swift replay").
enum BankSyncOracleCaseIDs {
    /// Named cases.
    nonisolated static let named: [String] = [
        "named-import-pending-off",
        "named-import-notes-off",
        "named-import-notes-hash-escape",
        "named-custom-mapping",
        "named-provider-zero-amount",
        "named-custom-mapping-server-fields",
        "named-non-usd-budget-simplefin",
        "named-simplefin-row-without-currency",
        "named-rule-category-no-learning",
        "named-rule-category-no-learning-simplefin",
        "named-transfer-receiving-rules",
        "named-transfer-receiving-rules-match",
        "named-transfer-receiving-rules-split",
        "named-rule-transfer-payee-insert",
        "named-rule-transfer-payee-simplefin",
        "named-rule-transfer-payee-matched-plain-row",
        "named-offbudget-rule-category",
        "named-offbudget-csv-category",
        "named-offbudget-match-rule-category",
        "named-matched-transfer-rule-category",
        "named-matched-transfer-rule-category-simplefin",
        "named-rule-sees-resolved-payee-id",
        "named-rule-sees-resolved-payee-id-simplefin",
        "named-rule-imported-payee-title-case",
        "named-rule-imported-payee-original",
        "named-rule-imported-payee-simplefin",
        "named-rule-delete-transaction",
        "named-rule-delete-transaction-commit",
        "named-rule-link-schedule",
        "named-rule-stages",
        "named-rule-changes-amount-then-match",
        "named-rule-date-reimport",
        "named-rule-changes-date-then-match",
        "named-reimport-deleted-simplefin-unset",
        "named-reimport-deleted-fuzzy-unset",
        "named-reimport-deleted-simplefin-false",
        "named-reimport-deleted-fuzzy-false",
        "named-reimport-deleted-simplefin-true",
        "named-reimport-deleted-fuzzy-true",
        "named-reimport-deleted-option-false",
        "named-reimport-deleted-option-true-pref-false",
        "named-reimport-deleted-pref-false-csv",
        "named-reimport-deleted-live-wins",
        "named-tombstone-no-imported-id-not-matched",
        "named-imported-id-other-account",
        "named-first-sync-future-dated-rows-only",
        "named-first-sync-row-dated-today",
        "named-id-match-outside-window-csv",
        "named-id-match-outside-window-simplefin",
        "named-id-match-outside-window-bank",
        "named-opening-balance-first-sync",
        "named-opening-balance-rule-deletes-row",
        "named-opening-balance-rule-changes-amount",
        "named-opening-balance-pending-skipped",
        "named-opening-balance-date-from-last-row",
        "named-opening-balance-offbudget",
        "named-account-with-history-no-opening-balance",
        "named-pending-then-booked-update",
        "named-booked-then-pending-stays-cleared",
        "named-pending-insert-uncleared",
        "named-month-boundary-plus-7",
        "named-month-boundary-plus-8",
        "named-year-boundary-minus-7",
        "named-year-boundary-minus-8",
        "named-leap-day-boundary",
        "named-nearest-date-wins",
        "named-equidistant-tie",
        "named-payee-pass-beats-nearer-date",
        "named-batch-claims-in-passes",
        "named-batch-duplicates-one-existing",
        "named-batch-duplicate-imported-ids",
        "named-strict-id-checking-true",
        "named-strict-id-checking-false",
        "named-strict-id-checking-no-incoming-id",
        "named-bank-strict-id-checking-true",
        "named-reconciled-row-locked",
        "named-update-dates-true",
        "named-update-dates-false",
        "named-update-dates-simplefin-pref",
        "named-default-cleared-false",
        "named-default-cleared-true",
        "named-csv-clears-matched-imported-identity",
        "named-simplefin-keeps-matched-imported-identity",
        "named-split-parent-match-cascades-cleared",
        "named-split-parent-match-cascades-date",
        "named-distant-split-family",
        "named-split-parent-match-by-imported-id",
        "named-split-child-amount-collision",
        "named-split-child-collision-with-parent-claimed",
        "named-preview",
        "named-commit",
        "named-preview-reconciled-and-unchanged",
        "named-force-add-transaction",
        "named-force-add-duplicate",
        "named-skip-reserves-match",
        "named-csv-merge-off",
        "named-csv-reimport-off-no-id",
        "named-payee-missing",
        "named-payee-new-shared-by-two-rows",
        "named-payee-created-only-if-used",
        "named-payee-created-for-blank-match",
        "named-payee-matches-transfer-payee-name",
        "named-existing-payee-wins-over-incoming",
    ]

    /// Seeded fuzzy cases.
    nonisolated static let generatedFuzzy: [String] = generated("fuzzy", count: 110)

    /// Seeded multi cases.
    nonisolated static let generatedMulti: [String] = generated("multi", count: 60)

    /// Seeded boundary cases.
    nonisolated static let generatedBoundary: [String] = generated("boundary", count: 48)

    /// Seeded imported-id cases.
    nonisolated static let generatedImportedId: [String] = generated("imported-id", count: 44)

    /// Seeded payee-name cases.
    nonisolated static let generatedPayeeName: [String] = generated("payee-name", count: 48)

    /// Seeded merge cases.
    nonisolated static let generatedMerge: [String] = generated("merge", count: 40)

    /// Seeded update-dates cases.
    nonisolated static let generatedUpdateDates: [String] = generated("update-dates", count: 30)

    /// `gen-<family>-001` through `gen-<family>-<count>`. Each count is written out here, so a
    /// fixture that gains or loses a case fails the partition test.
    nonisolated private static func generated(_ family: String, count: Int) -> [String] {
        (1...count).map { "gen-\(family)-" + String(format: "%03d", $0) }
    }

    /// Enable Banking downloads: the recorded server response through the production client and
    /// download preparation, then the shared reconcile.
    nonisolated static let enableBanking: [String] = [
        "named-enablebanking-booked-and-pending",
        "named-enablebanking-empty-transaction-id",
        "named-enablebanking-empty-ids-match-existing",
        "named-enablebanking-empty-id-matches-imported-row",
        "named-enablebanking-value-date-fallback",
        "named-enablebanking-payee-and-sign",
        "named-enablebanking-opening-balance-pending-off",
        "named-enablebanking-opening-balance",
        "named-enablebanking-pending-later-booked",
        "named-enablebanking-currency-mismatch",
        "named-enablebanking-foreign-first-sync",
        "named-enablebanking-currency-yen-budget",
        "named-enablebanking-empty-balances",
        "named-enablebanking-no-bank-name",
        "named-enablebanking-sandbox-capture",
        "named-enablebanking-sandbox-resync",
        "named-enablebanking-error-expired-session",
        "named-enablebanking-error-rate-limited",
        "named-enablebanking-error-not-found",
        "named-enablebanking-error-timeout",
        "named-enablebanking-error-not-configured",
        "named-enablebanking-error-revoked-session",
    ]

    /// SimpleFIN downloads Actual's sync server recorded for a simplefin-server scenario (raw bridge
    /// answer → server → simpleFinBatchSync), through the server client. `SimpleFINDirectImportOracleTests`
    /// replays the same cases through the direct client.
    nonisolated static let simpleFINServer: [String] = [
        "sfs-booked-and-pending",
        "sfs-pending-key-absent",
        "sfs-pending-edge-values",
        "sfs-payee-missing",
        "sfs-payee-with-spaces",
        "sfs-extra-fields",
        "sfs-server-download-fields",
        "sfs-server-download-fields-custom-mapping",
        "sfs-start-date-filter",
        "sfs-multi-account-start-dates",
        "sfs-range-warnings-demo-shape",
        "sfs-row-order",
        "sfs-amount-formats",
        "sfs-separate-pending-array",
        "sfs-needs-attention",
        "sfs-missing-account",
        "sfs-errlist-entry",
        "sfs-non-usd-account",
        "sfs-non-usd-account-eur-budget",
        "sfs-jpy-account-jpy-budget",
        "sfs-foreign-account-usd-budget-first-sync",
        "sfs-foreign-account-usd-budget",
        "sfs-foreign-account-eur-budget-first-sync",
        "sfs-foreign-account-jpy-budget",
        "sfs-first-sync-bal-integer",
        "sfs-first-sync-bal-one-decimal",
        "sfs-first-sync-bal-negative",
        "sfs-first-sync-bal-thousands",
        "sfs-first-sync-bal-empty",
        "sfs-duplicate-ids-existing-row",
        "sfs-duplicate-ids-first-import",
    ]

    nonisolated static let replayed: [String] = named + enableBanking + simpleFINServer + generatedFuzzy + generatedMulti + generatedBoundary + generatedImportedId + generatedPayeeName + generatedMerge + generatedUpdateDates
}
