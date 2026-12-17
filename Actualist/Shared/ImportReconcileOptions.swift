import Foundation

/// The options upstream's `reconcileTransactions` / `matchTransactions`
/// expose (`packages/loot-core/src/server/accounts/sync.ts`, pinned Actual
/// v26.9.0). Bank Sync and CSV import run the same reconcile; only these
/// options differ. `transactions-import` passes the CSV defaults
/// (`accounts/app.ts` `importTransactions`); Bank Sync leaves the rest to
/// the per-account preference (`strictIdChecking` is upstream's default
/// `true`, but Actualist's Bank Sync has always matched without it, and its
/// shipped behavior stays byte-identical). Upstream's `isBankSyncAccount`
/// only picks the provider normalization, which Actualist does before the
/// reconcile, so it has no counterpart here.
struct ImportReconcileOptions: Equatable, Sendable {
    /// Upstream's fuzzy query only considers rows that have no `imported_id`
    /// when the incoming row has one (`(imported_id IS NULL OR ? IS NULL)`).
    var strictIdChecking: Bool
    /// `nil` reads the account's `sync-reimport-deleted-<id>` preference (Bank
    /// Sync or a direct reconcile call). File imports pass the modal's
    /// separate import preference explicitly. When true, no deleted ID is suppressed.
    var reimportDeleted: Bool?
    /// An inserted row whose source did not say whether it is cleared takes
    /// this value (`trans.cleared ?? defaultCleared`).
    var defaultCleared: Bool
    /// `normalizePayeeName`: how a new payee name is spelled.
    var payeeNameNormalization: ImportPayeeNameNormalization
    /// A matched row takes the download's date (`updateDates`, sync.ts). `nil`
    /// reads the account's `sync-update-dates-<id>` preference, which defaults
    /// to off; only Bank Sync leaves it `nil`, file import never moves dates.
    var updateDates: Bool? = false
    /// File import can add each row after running rules, without looking up matches.
    var mergeExisting = true

    /// Bank Sync as shipped in 0.8.1.
    static let bankSync = ImportReconcileOptions(
        strictIdChecking: false,
        reimportDeleted: nil,
        defaultCleared: true,
        payeeNameNormalization: .original,
        updateDates: nil
    )

    /// Upstream `transactions-import` defaults.
    static let csv = ImportReconcileOptions(
        strictIdChecking: true,
        reimportDeleted: nil,
        defaultCleared: true,
        payeeNameNormalization: .titleCase
    )
}
