/// The cases of the transaction query contract that compare text: notes, tags and name patterns, and the values that
/// Actual reads as a field or a parameter. `TransactionQueryOracleReplayTests` replays every one.
enum TransactionQueryTextCases {
    static let ids = """
        notes-is-1 notes-is-2 notes-is-3 notes-is-4 notes-is-5 notes-is-6 notes-is-7 notes-isnot-1 notes-isnot-2
        notes-contains-1 notes-contains-2 notes-contains-3 notes-contains-4 notes-contains-5 notes-contains-6
        notes-contains-7 notes-contains-8 notes-contains-9 notes-contains-10 notes-contains-11 notes-contains-12
        notes-contains-13 notes-contains-14 notes-contains-15 notes-contains-16 notes-doesnotcontain-1
        notes-doesnotcontain-2 notes-doesnotcontain-3 notes-matches-1 notes-matches-2 notes-matches-3 notes-matches-4
        notes-matches-5 notes-matches-6 notes-matches-7 notes-matches-8 notes-matches-9 notes-matches-10
        notes-matches-11 notes-matches-12 notes-matches-13 notes-matches-14 notes-matches-15 notes-matches-16
        notes-matches-17 notes-matches-18 notes-matches-19 notes-matches-20 notes-matches-21 notes-matches-22
        notes-matches-23 notes-matches-24 notes-hastags-1 notes-hastags-2 notes-hastags-3 notes-hastags-4
        notes-hastags-5 notes-hastags-6 notes-hastags-7 notes-hastags-8 notes-hastags-9 notes-hastags-10
        notes-hasanytag-1 notes-hasanytag-2 notes-hasanytag-3 notes-hasanytag-4 notes-is-field-notes
        notes-is-field-imported-id notes-is-field-imported-payee notes-is-field-raw-synced-data
        notes-is-field-account-name notes-is-field-account-account-id notes-is-field-account-official-name
        notes-is-field-account-account-sync-source notes-is-field-account-last-reconciled
        notes-is-field-account-last-sync notes-is-field-account-bank-sync-status
        notes-is-field-account-account-group-id-name notes-is-field-payee-name notes-is-field-payee-transfer-acct-name
        notes-is-field-payee-transfer-acct-account-id notes-is-field-payee-transfer-acct-official-name
        notes-is-field-payee-transfer-acct-account-sync-source notes-is-field-payee-transfer-acct-last-reconciled
        notes-is-field-payee-transfer-acct-last-sync notes-is-field-payee-transfer-acct-bank-sync-status
        notes-is-field-payee-transfer-acct-account-group-id-name notes-is-field-category-name
        notes-is-field-category-goal-def notes-is-field-category-cleanup-def notes-is-field-category-group-name
        notes-is-field-schedule-name notes-is-field-schedule-custom-upcoming-length notes-is-field-schedule-rule-stage
        notes-is-field-schedule-rule-conditions-op notes-is-field-schedule--payee-name
        notes-is-field-schedule--payee-transfer-acct-name notes-is-field-schedule--payee-transfer-acct-account-id
        notes-is-field-schedule--payee-transfer-acct-official-name
        notes-is-field-schedule--payee-transfer-acct-account-sync-source
        notes-is-field-schedule--payee-transfer-acct-last-reconciled
        notes-is-field-schedule--payee-transfer-acct-last-sync
        notes-is-field-schedule--payee-transfer-acct-bank-sync-status
        notes-is-field-schedule--payee-transfer-acct-account-group-id-name notes-is-field-schedule--account-name
        notes-is-field-schedule--account-account-id notes-is-field-schedule--account-official-name
        notes-is-field-schedule--account-account-sync-source notes-is-field-schedule--account-last-reconciled
        notes-is-field-schedule--account-last-sync notes-is-field-schedule--account-bank-sync-status
        notes-is-field-schedule--account-account-group-id-name notes-isnot-field-notes notes-matches-field-notes
        notes-is-field-uppercase notes-isnot-field-uppercase notes-matches-field-uppercase
        notes-isnot-field-imported-payee notes-matches-field-imported-payee notes-isnot-field-payee-name
        notes-matches-field-payee-name notes-isnot-field-category-group-name notes-matches-field-category-group-name
        notes-is-dollar-alone notes-isnot-dollar-alone notes-matches-dollar-alone notes-is-no-such-field
        notes-isnot-no-such-field notes-matches-no-such-field notes-is-no-such-payee-field
        notes-isnot-no-such-payee-field notes-matches-no-such-payee-field notes-is-no-such-path notes-isnot-no-such-path
        notes-matches-no-such-path notes-is-path-through-text notes-isnot-path-through-text
        notes-matches-path-through-text notes-is-field-amount notes-isnot-field-amount notes-matches-field-amount
        notes-is-field-date notes-isnot-field-date notes-matches-field-date notes-is-field-cleared
        notes-isnot-field-cleared notes-matches-field-cleared notes-is-field-category notes-isnot-field-category
        notes-matches-field-category notes-is-field-id notes-isnot-field-id notes-matches-field-id notes-is-field-error
        notes-isnot-field-error notes-matches-field-error notes-is-field-schedule-amount-op
        notes-isnot-field-schedule-amount-op notes-matches-field-schedule-amount-op notes-is-field-with-space
        notes-isnot-field-with-space notes-matches-field-with-space notes-is-colon-alone notes-isnot-colon-alone
        notes-matches-colon-alone notes-is-parameter notes-isnot-parameter notes-matches-parameter
        notes-is-escaped-reference notes-isnot-escaped-reference notes-matches-escaped-reference notes-is-escaped-dollar
        notes-isnot-escaped-dollar notes-matches-escaped-dollar notes-is-escaped-dollar-inside
        notes-isnot-escaped-dollar-inside notes-matches-escaped-dollar-inside notes-is-escaped-colon
        notes-isnot-escaped-colon notes-matches-escaped-colon notes-is-colon-inside notes-isnot-colon-inside
        notes-matches-colon-inside notes-is-dollar-inside notes-isnot-dollar-inside notes-matches-dollar-inside
        notes-contains-field-notes notes-doesnotcontain-field-notes notes-hastags-field-notes
        notes-hasanytag-field-notes notes-contains-escaped-reference notes-doesnotcontain-escaped-reference
        notes-hastags-escaped-reference notes-hasanytag-escaped-reference notes-contains-parameter
        notes-doesnotcontain-parameter notes-hastags-parameter notes-hasanytag-parameter notes-contains-escaped-colon
        notes-doesnotcontain-escaped-colon notes-hastags-escaped-colon notes-hasanytag-escaped-colon
        notes-beside-category-and notes-beside-category-or notes-reference-beside-category-or
        notes-is-not-null-reference-beside-category-or notes-failing-beside-account-and notes-failing-beside-account-or
        name-matches-field-payee-name name-matches-field-notes name-matches-field-imported-payee
        name-matches-field-wrong-case name-matches-no-such-field name-matches-dollar-alone name-matches-parameter
        name-matches-escaped-dollar name-matches-escaped-dollar-after-text name-matches-field-schedule-amount-op
        name-matches-field-amount name-matches-account-field name-matches-account-official-name
        name-matches-category-field name-matches-category-notes name-matches-group-field name-matches-group-notes
        name-matches-group-parameter name-contains-escaped-dollar name-contains-field name-account-field-in-family
        name-account-field-in-family-and-date name-account-field-in-family-or-category name-account-text-in-family
        name-failing-beside-category-or
        """.split(whereSeparator: \.isWhitespace).map(String.init)
}
