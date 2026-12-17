import Foundation
import GRDB
@testable import Actualist

/// Replays BankSync oracle cases through the production import reconcile that CSV import and Bank Sync
/// share: rule projection (`ImportReconcileProjection`), `reconcileProjectedImport`,
/// `importReconcileWrites`, and the Bank Sync opening balance, committed to a seeded starter database.
/// The compared and excluded parts are documented in `scripts/bank-sync-parity/README.md` ("Swift replay").
@MainActor
enum BankSyncOracleReplay {
    /// The fixture's `timeZone`; CSV dates are ISO calendar days in it.
    static let timeZone = TimeZone(identifier: "America/New_York")!
    /// The fixture's `today` at 12:00 UTC, the oracle's faked clock.
    static let today = Date(timeIntervalSince1970: 1_792_065_600)

    struct Comparison {
        let expected: OracleValue
        let actual: OracleValue
        /// Candidates production built (CSV) that differ from the post-mapping transaction the oracle recorded.
        let candidateMismatches: [ReplayMismatch]
        var mismatches: [ReplayMismatch] {
            var comparison = OracleComparison()
            comparison.compare(expected: expected, actual: actual)
            return candidateMismatches + comparison.mismatches
        }
    }

    private static let seedTables = [
        "accounts", "category_groups", "categories", "category_mapping", "payees", "payee_mapping",
        "rules", "schedules", "schedules_next_date", "transactions",
    ]

    static func replay(
        _ entry: [String: Any],
        fixture: BankSyncOracleFixture,
        simpleFINSource: SimpleFINReplayDownloads.Source = .server
    ) async throws -> Comparison {
        let permit = await TestFixtureGate.shared.acquire()
        defer { permit.release() }
        if let error = entry["error"] as? String {
            throw OracleReplayError.malformedFixture("replayed case recorded an error: \(error)")
        }
        let call = try OracleJSON.object(entry["call"], "call")
        let input = try OracleJSON.object(entry["input"], "input")
        let kind = try OracleJSON.string(call, "kind")
        let accountID = try OracleJSON.string(call, "accountId")
        let options = try OracleJSON.object(call["options"], "options")

        // An Enable Banking case starts from the server's own response, decoded by the production client.
        var enableBankingDownload: BankSyncAccountDownload?
        if kind == "enablebanking" {
            let download = try Self.enableBankingDownload(call)
            if download.hasError {
                return Self.enableBankingErrorComparison(entry, download: download, accountID: accountID)
            }
            enableBankingDownload = download
        }

        let directory = FileManager.default.temporaryDirectory
            .appending(path: "BankSyncOracleReplay-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "db.sqlite")
        let database = try await OracleReplayDatabase.starter(at: url, localNodeID: "node1")
        try await seed(
            database,
            tables: fixture.worldTables.merging(input) { _, caseRows in caseRows },
            prefs: try OracleJSON.object(OracleJSON.object(entry["setup"], "setup")["prefs"], "prefs")
        )

        let store = LocalFirstActualStore(
            keychain: KeychainStore(service: UUID().uuidString, account: "token", backend: FakeKeychainBackend())
        )
        let payees = try await PayeeSQL.fetchPayees(orderedForPicker: false, in: database)
        let categories = try await CategorySQL.fetchCategories(in: database)
        let transferPayeeIDs = Set(payees.compactMap { $0.transferAccount?.isEmpty == false ? $0.id : nil })
        let accountIsOffBudget = try await AccountSQL.accountIsOffBudget(accountID, in: database)
        let reconcileOptions = Self.reconcileOptions(kind: kind, options: options)
        let recorded = try OracleJSON.objects(entry["candidates"], "candidates")
        let afterRecord = try OracleJSON.object(entry["after"], "after")
        let newPayeeNames = Self.newPayeeNames(afterRecord)

        var candidateMismatches: [ReplayMismatch] = []
        let candidates: [BankSyncReconciliation.Candidate]
        var csvChoices: [(row: TransactionCSVImportRow, choice: TransactionCSVImportReviewRow.Choice)] = []
        var balanceDisposition: BankSyncReview.BalanceDisposition?
        var simpleFINOpeningBalance: Int?
        if let enableBankingDownload {
            // The production provider-side mapping, on what Actual's server sent.
            (candidates, candidateMismatches) = try await Self.prepare(
                enableBankingDownload, provider: .enableBanking, accountID: accountID,
                recorded: recorded, database: database
            )
            balanceDisposition = BankSyncBalancePlanning.disposition(
                download: enableBankingDownload,
                fallbackRemote: nil
            )
        } else if kind == "csv" {
            let transactions = try OracleJSON.objects(call["transactions"], "transactions")
            let rows = try Self.csvRows(transactions, categories: categories)
            csvChoices = zip(rows, transactions).map { row, transaction in
                if transaction["skipTransaction"] as? Bool == true { return (row, .skip) }
                if transaction["forceAddTransaction"] as? Bool == true { return (row, .addAsNew) }
                return (row, .automatic)
            }
            let lookup = Self.lookup(payees: payees, categories: categories, transferPayeeIDs: transferPayeeIDs)
            candidates = TransactionCSVImportCandidates.candidates(
                rows: rows,
                lookup: lookup,
                options: reconcileOptions
            )
            candidateMismatches = Self.candidateMismatches(candidates, recorded: recorded)
        } else if kind == "simplefin" {
            // The server client decodes the download Actual's sync server sends (or the direct
            // client reads the raw bridge answer), and the production provider-side mapping turns
            // it into candidates, as Bank Sync does.
            let download = simpleFINSource == .direct
                ? try await SimpleFINReplayDownloads.direct(call)
                : try SimpleFINReplayDownloads.server(call, accountID: accountID)
            let problemCount: Int
            if download.hasError {
                (candidates, problemCount) = ([], 0)
            } else {
                (candidates, candidateMismatches) = try await Self.prepare(
                    download, provider: .simpleFIN, accountID: accountID,
                    recorded: recorded, database: database
                )
                problemCount = candidateMismatches.filter { $0.path == "problems" }.count
            }
            if let accountError = SimpleFINReplayDownloads.accountError(entry) {
                return SimpleFINReplayDownloads.accountErrorComparison(
                    accountError, call: call, download: download, problemCount: problemCount
                )
            }
            if case .set(let amount) = BankSyncBalancePlanning.disposition(download: download, fallbackRemote: nil) {
                simpleFINOpeningBalance = amount
            }
        } else {
            candidates = try Self.recordedCandidates(recorded, newPayeeNames: newPayeeNames)
        }

        let drafts = candidates.map { ImportReconcileProjection.previewDraft(for: $0, accountID: accountID) }
        let previews = try await RulePreviewSQL.previewRules(for: drafts, dateTimeZone: ImportReconcileProjection.ruleDateTimeZone, in: database)
        let projection = ImportReconcileProjection.project(
            candidates: candidates,
            previews: previews,
            accountID: accountID,
            accountIsOffBudget: accountIsOffBudget
        )
        guard projection.movedSources.isEmpty else {
            throw OracleReplayError.malformedFixture("a rule moved a replayed import to another account")
        }
        // Both sources match by imported id wherever the stored row sits.
        let importedIDs = Set(candidates.compactMap(\.financialID))
        var outcome = try await ImportReconcileSteps.reconcileProjectedImport(
            database: database,
            accountID: accountID,
            accountIsOffBudget: accountIsOffBudget,
            candidateDayIDs: candidates.map(\.dayID),
            importedIDs: importedIDs,
            projected: projection.candidates,
            options: reconcileOptions
        )
        if csvChoices.contains(where: { $0.choice != .automatic }) {
            // As in sync.ts, resolve choices only after the full batch has claimed its matches.
            let review = TransactionImportEngine.reviewRows(
                rows: csvChoices.map { $0.row }, projection: projection, reconciled: outcome,
                transferPayeeIDs: transferPayeeIDs
            )
            var entries: [BankSyncReconciliation.Entry] = []
            var sources: [Int] = []
            for (entry, source) in zip(outcome.plan.entries, outcome.plan.sources) {
                let index = projection.sources[source]
                let choice = csvChoices[index].choice
                if choice == .automatic {
                    entries.append(entry)
                } else if let row = review[index].resolved(for: choice) {
                    guard case .insert(let candidate, _) = row.outcome else {
                        throw OracleReplayError.malformedFixture("unexpected write for a CSV row override")
                    }
                    entries.append(.insert(candidate))
                } else {
                    continue
                }
                sources.append(source)
            }
            outcome = ImportReconcileOutcome(plan: .init(entries: entries, sources: sources), existing: outcome.existing)
        }
        if kind == "simplefin" || kind == "enablebanking" {
            candidateMismatches += Self.matchReviewMismatches(outcome)
        }

        let oldestLiveDayID = try await BankSyncLinkSQL.bankSyncOldestLiveTransactionDayID(
            accountID: accountID, todayDayID: "20261015", in: database
        )
        let enableBankingOpeningBalance: Int? = if case .set(let amount)? = balanceDisposition { amount } else { nil }
        let isPreview = options["isPreview"] as? Bool == true
        if !isPreview {
            try await write(
                outcome: outcome,
                store: store,
                database: database,
                accountID: accountID,
                accountIsOffBudget: accountIsOffBudget,
                options: reconcileOptions,
                openingBalance: kind == "simplefin" ? simpleFINOpeningBalance : enableBankingOpeningBalance,
                earliestDayID: candidates.map(\.dayID).min()
            )
        }

        var actual = try await actualValue(
            outcome: outcome,
            database: database,
            input: input,
            worldTables: fixture.worldTables
        )
        var expected = try expectedValue(entry, input: input, worldTables: fixture.worldTables)
        if let balanceDisposition {
            Self.addEnableBankingAccountFields(
                expected: &expected,
                actual: &actual,
                entry: entry,
                accountID: accountID,
                disposition: balanceDisposition,
                oldestLiveDayID: oldestLiveDayID
            )
        }
        return Comparison(expected: expected, actual: actual, candidateMismatches: candidateMismatches)
    }

    /// Bank Sync refuses a plan unless `BankSyncMatchReview` gives every matched update a review line
    /// with a change (`BankSyncPlanWorkflows.makeBankSyncPlan`). An update without one is a sync Actual
    /// runs and Actualist refuses.
    private static func matchReviewMismatches(_ outcome: ImportReconcileOutcome) -> [ReplayMismatch] {
        let updates = outcome.matchedUpdates
        let details = BankSyncMatchReview.details(
            updates: updates,
            existing: outcome.existing,
            payeeNames: [:],
            categoryNames: [:]
        )
        let reviewed = details.filter { !$0.changes.isEmpty }.count
        guard reviewed != updates.count else { return [] }
        return [ReplayMismatch(
            path: "matchReview",
            expected: "a review line with a change for each of \(updates.count) matched update(s)",
            actual: "\(reviewed) of \(details.count) line(s) with a change"
        )]
    }

    /// `BankSyncDownloadPreparation.prepare` on a decoded download, with every per-row problem and
    /// every difference from the candidates the oracle recorded as a mismatch.
    private static func prepare(
        _ download: BankSyncAccountDownload,
        provider: BankSyncProviderKind,
        accountID: String,
        recorded: [[String: Any]],
        database: BudgetDatabase
    ) async throws -> ([BankSyncReconciliation.Candidate], [ReplayMismatch]) {
        let prepared = try BankSyncDownloadPreparation.prepare(
            download,
            provider: provider,
            accountID: accountID,
            payeeIDsByName: ImportReconcileSteps.payeeIDsByName(try await PayeeSQL.fetchPayees(in: database)),
            preferences: try await BankSyncLinkSQL.bankSyncImportPreferences(accountID: accountID, in: database)
        )
        let problems = prepared.problems.map {
            ReplayMismatch(path: "problems", expected: "none", actual: $0.message)
        }
        return (prepared.candidates, problems + Self.candidateMismatches(prepared.candidates, recorded: recorded))
    }

    // MARK: Enable Banking

    /// The `data` Actual's server answered with, wrapped back into its envelope.
    private static func enableBankingDownload(_ call: [String: Any]) throws -> BankSyncAccountDownload {
        let data = try JSONSerialization.data(withJSONObject: [
            "status": "ok",
            "data": try OracleJSON.object(call["download"], "call.download"),
        ])
        return try ActualServerEnableBankingClient.decodeTransactionsResponse(from: data)
    }

    private static func storedAccount(_ entry: [String: Any], accountID: String) -> [String: Any] {
        let after = entry["after"] as? [String: Any]
        let accounts = after?["accounts"] as? [[String: Any]] ?? []
        return accounts.first { $0["id"] as? String == accountID } ?? [:]
    }

    private static func jsonValue(_ value: Any?) -> OracleValue {
        (try? OracleValue(json: value ?? NSNull())) ?? .null
    }

    /// A provider error leaves the rows alone; what is compared is the status each side stores.
    private static func enableBankingErrorComparison(
        _ entry: [String: Any],
        download: BankSyncAccountDownload,
        accountID: String
    ) -> Comparison {
        let stored = storedAccount(entry, accountID: accountID)
        return Comparison(
            expected: .object([
                "bank_sync_status": jsonValue(stored["bank_sync_status"]),
                "unchanged": .number(entry["unchanged"] as? Bool == true ? 1 : 0),
            ]),
            actual: .object([
                "bank_sync_status": .string(download.durableStatus.rawValue),
                "unchanged": .number(1),
            ]),
            candidateMismatches: []
        )
    }

    /// The stored status, the start date loot-core asked for, and, after the first sync (upstream
    /// writes no balance on a first sync), the balance.
    private static func addEnableBankingAccountFields(
        expected: inout OracleValue,
        actual: inout OracleValue,
        entry: [String: Any],
        accountID: String,
        disposition: BankSyncReview.BalanceDisposition,
        oldestLiveDayID: String?
    ) {
        guard case .object(var expectedFields) = expected, case .object(var actualFields) = actual else { return }
        let stored = storedAccount(entry, accountID: accountID)
        expectedFields["bank_sync_status"] = jsonValue(stored["bank_sync_status"])
        actualFields["bank_sync_status"] = .string(ActualBankSyncDurableStatus.ok.rawValue)
        let request = (entry["providerRequests"] as? [[String: Any]])?.first
        expectedFields["request.startDate"] = jsonValue(request?["startDate"])
        actualFields["request.startDate"] = .string(BankSyncAmounts.lookbackStartDate(
            oldestLiveTransactionDayID: oldestLiveDayID,
            now: today,
            timeZone: timeZone
        ))
        if oldestLiveDayID != nil {
            expectedFields["balance_current"] = jsonValue(stored["balance_current"])
            switch disposition {
            case .set(let amount): actualFields["balance_current"] = .number(Double(amount))
            case .clear: actualFields["balance_current"] = .null
            case .preserve: actualFields["balance_current"] = .string("preserved")
            }
        }
        expected = .object(expectedFields)
        actual = .object(actualFields)
    }

    // MARK: Options

    /// The production defaults for the kind, with the call's upstream options laid over them. A `simplefin`
    /// call reads the seeded `sync-update-dates-<account>` preference, as production does; a `bank` or
    /// `csv` call passes the option (production's file import never sets it).
    private static func reconcileOptions(kind: String, options: [String: Any]) -> ImportReconcileOptions {
        var result: ImportReconcileOptions = kind == "csv" ? .csv : .bankSync
        let reimport = options["reimportDeleted"] as? Bool
        if kind == "csv", options["reconcile"] as? Bool == false || reimport != nil {
            result = ImportSettings(
                mergeExisting: options["reconcile"] as? Bool ?? true,
                reimportDeleted: reimport ?? true
            ).reconcileOptions
        } else if let reimport {
            result.reimportDeleted = reimport
        }
        // A direct `bank` call is a provider whose accounts use upstream's default strict id checking.
        // Actualist has only SimpleFIN, whose accounts turn it off, so `simplefin` keeps `.bankSync`.
        if kind == "bank" {
            result.strictIdChecking = true
            result.updateDates = false
        }
        if let updateDates = options["updateDates"] as? Bool { result.updateDates = updateDates }
        if let strict = options["strictIdChecking"] as? Bool { result.strictIdChecking = strict }
        if let cleared = options["defaultCleared"] as? Bool { result.defaultCleared = cleared }
        switch options["payeeNameNormalization"] as? String {
        case "original": result.payeeNameNormalization = .original
        case "title-case": result.payeeNameNormalization = .titleCase
        default: break
        }
        return result
    }

    // MARK: Candidates

    private static func lookup(
        payees: [ActualPayee],
        categories: [ActualCategory],
        transferPayeeIDs: Set<String>
    ) -> TransactionCSVImportLookup {
        // The lookups `prepareTransactionCSVImport` builds, with the fixture's category order.
        let engineLookup = TransactionImportEngine.lookup(
            payees: payees,
            categories: categories.compactMap { category in
                category.id.map { ImportCategoryMatcher.Category(id: $0, name: category.name) }
            }
        )
        return TransactionCSVImportLookup(
            payeeIDByName: engineLookup.payeeIDByName,
            transferPayeeIDs: transferPayeeIDs,
            categories: engineLookup.categories
        )
    }

    /// A `transactions-import` row as a CSV row. Upstream names a category by id; the file names it by
    /// its name, so a known id is given as that category's name and an unknown one stays as typed.
    private static func csvRows(
        _ transactions: [[String: Any]],
        categories: [ActualCategory]
    ) throws -> [TransactionCSVImportRow] {
        let namesByID = Dictionary(uniqueKeysWithValues: categories.compactMap { category in
            category.id.map { ($0, category.name) }
        })
        return try transactions.enumerated().map { index, transaction in
            let day = try OracleJSON.string(transaction, "date")
            guard ActualDateOnly.date(from: day, timeZone: timeZone) != nil else {
                throw OracleReplayError.malformedFixture("bad date \(day)")
            }
            let category = transaction["category"] as? String
            return TransactionCSVImportRow(
                id: "row-\(index)",
                sourceLine: index + 1,
                dateText: day,
                amountMinorUnits: OracleJSON.int(transaction["amount"]) ?? 0,
                payeeName: (transaction["payee_name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                notes: transaction["notes"] as? String,
                categoryName: category.map { namesByID[$0] ?? $0 },
                cleared: transaction["cleared"] as? Bool,
                importedID: transaction["imported_id"] as? String,
                payeeCellWasEmpty: transaction["payee_name"] as? String == ""
            )
        }
    }

    /// A recorded post-mapping transaction (the input of upstream's rules step) as a candidate. The
    /// provider-side mapping that produced it (`BankSyncDownloadPreparation`) is not reproduced.
    private static func recordedCandidates(
        _ recorded: [[String: Any]],
        newPayeeNames: [String: String]
    ) throws -> [BankSyncReconciliation.Candidate] {
        try recorded.map { transaction in
            let day = try OracleJSON.string(transaction, "date")
            let payee = transaction["payee"] as? String
            let isNewPayee = payee?.hasPrefix("uuid-") == true
            let importedPayee = transaction["imported_payee"] as? String
            return BankSyncReconciliation.Candidate(
                financialID: transaction["imported_id"] as? String,
                dayID: day.replacingOccurrences(of: "-", with: ""),
                amountMinorUnits: OracleJSON.int(transaction["amount"]) ?? 0,
                payeeID: isNewPayee ? nil : payee,
                payeeName: isNewPayee ? (payee.flatMap { newPayeeNames[$0] } ?? importedPayee) : nil,
                notes: transaction["notes"] as? String,
                categoryID: transaction["category"] as? String,
                cleared: transaction["cleared"] as? Bool ?? false,
                importedPayee: importedPayee
            )
        }
    }

    /// What production's CSV mapping built, against what upstream's normalization handed its rules.
    private static func candidateMismatches(
        _ candidates: [BankSyncReconciliation.Candidate],
        recorded: [[String: Any]]
    ) -> [ReplayMismatch] {
        guard candidates.count == recorded.count else {
            return [ReplayMismatch(path: "candidates", expected: "\(recorded.count) items", actual: "\(candidates.count) items")]
        }
        var result: [ReplayMismatch] = []
        for (index, pair) in zip(candidates, recorded).enumerated() {
            let (candidate, transaction) = pair
            func check(_ field: String, _ expected: OracleValue, _ actual: OracleValue) {
                if expected != actual {
                    result.append(ReplayMismatch(
                        path: "candidate[\(index)].\(field)", expected: expected.canonical, actual: actual.canonical
                    ))
                }
            }
            func text(_ value: Any?) -> OracleValue { (value as? String).map(OracleValue.string) ?? .null }
            func optional(_ value: String?) -> OracleValue { value.map(OracleValue.string) ?? .null }
            let payee = transaction["payee"] as? String
            check("payee", payee?.hasPrefix("uuid-") == true ? .null : text(payee), optional(candidate.payeeID))
            check("date", text(transaction["date"]), .string(Self.isoDay(candidate.dayID)))
            check("amount", .number(Double(OracleJSON.int(transaction["amount"]) ?? 0)), .number(Double(candidate.amountMinorUnits)))
            check("imported_payee", text(transaction["imported_payee"]), optional(candidate.importedPayee))
            check("notes", text(transaction["notes"]), optional(candidate.notes))
            check("category", text(transaction["category"]), optional(candidate.categoryID))
            check("imported_id", text(transaction["imported_id"]), optional(candidate.financialID))
            if let cleared = transaction["cleared"] as? Bool {
                check("cleared", .number(cleared ? 1 : 0), .number(candidate.clearedIsExplicit && candidate.cleared ? 1 : 0))
            } else {
                check("cleared (explicit)", .number(0), .number(candidate.clearedIsExplicit ? 1 : 0))
            }
        }
        return result
    }

    private static func isoDay(_ dayID: String) -> String {
        "\(dayID.prefix(4))-\(dayID.dropFirst(4).prefix(2))-\(dayID.suffix(2))"
    }

    /// Minted payee id (`uuid-N`) to its name, for the new payees the oracle created.
    private static func newPayeeNames(_ after: [String: Any]) -> [String: String] {
        var names: [String: String] = [:]
        for payee in (after["payees"] as? [[String: Any]]) ?? [] {
            if let id = payee["id"] as? String, id.hasPrefix("uuid-"), let name = payee["name"] as? String {
                names[id] = name
            }
        }
        return names
    }

    // MARK: Writes

    private static func write(
        outcome: ImportReconcileOutcome,
        store: LocalFirstActualStore,
        database: BudgetDatabase,
        accountID: String,
        accountIsOffBudget: Bool,
        options: ImportReconcileOptions,
        openingBalance currentBalance: Int?,
        earliestDayID: String?
    ) async throws {
        let existingByID = Dictionary(outcome.existing.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var updates: [(update: BankSyncReconciliation.MatchedUpdate, existing: BankSyncReconciliation.Existing)] = []
        for entry in outcome.plan.entries {
            guard case .update(let update) = entry, let existing = existingByID[update.existingID] else { continue }
            updates.append((update, existing))
        }
        var builder = LocalFirstSyncMessageBuilder()
        let sortBase = 1_000_000.0
        let writes = try await ImportReconcileSteps.importReconcileWrites(
            database: database,
            accountID: accountID,
            accountIsOffBudget: accountIsOffBudget,
            updates: updates,
            inserts: outcome.plan.inserts,
            options: options,
            sortOrder: { sortBase - Double($0) },
            builder: &builder
        )
        var messages = writes.messages
        if let currentBalance {
            // Bank Sync's first-sync step: the account's first sync writes a Starting Balance row.
            let hadLiveTransactions = try await BankSyncLinkSQL.bankSyncOldestLiveTransactionDayID(accountID: accountID, todayDayID: "20261015", in: database) != nil
            if let opening = BankSyncReconciliation.openingBalance(
                currentBalanceMinorUnits: currentBalance,
                inserts: outcome.plan.inserts,
                earliestDayID: earliestDayID,
                accountHadLiveTransactions: hadLiveTransactions
            ) {
                messages = try await BankSyncRunSQL.makeBankSyncOpeningBalanceMessages(
                    transactionID: UUID().uuidString,
                    accountID: accountID,
                    openingBalance: opening,
                    onBudget: !accountIsOffBudget,
                    sortOrder: sortBase + 1,
                    builder: &builder,
                    in: database
                ) + messages
            }
        }
        _ = try await database.commitLocalSyncMessagesAndEnqueue(messages)
    }

    // MARK: Values

    private static func rows(_ value: Any?, _ name: String) throws -> [[String: OracleValue]] {
        try OracleJSON.objects(value, name).map { row in
            try row.mapValues { try OracleValue(json: $0) }
        }
    }

    private static func ids(_ value: Any?, _ name: String) throws -> Set<String> {
        Set(try OracleJSON.objects(value, name).map { try OracleJSON.string($0, "id") })
    }

    private static func expectedValue(
        _ entry: [String: Any],
        input: [String: Any],
        worldTables: [String: Any]
    ) throws -> OracleValue {
        let state = try expectedState(entry, input: input, worldTables: worldTables)
        guard case .object(var fields) = state else { return state }
        fields["result"] = try expectedResult(entry)
        return .object(fields)
    }

    /// The oracle's after state (transactions, payees, rules) in the shape `readState` reads.
    static func expectedState(
        _ entry: [String: Any],
        input: [String: Any],
        worldTables: [String: Any]
    ) throws -> OracleValue {
        let after = try OracleJSON.object(entry["after"], "after")
        let state = BankSyncOracleState.canonical(
            transactions: try rows(after["transactions"], "after.transactions"),
            payees: try rows(after["payees"], "after.payees"),
            rules: try rows(after["rules"], "after.rules"),
            baselineTransactionIDs: try ids(input["transactions"], "input.transactions"),
            baselinePayeeIDs: try ids(worldTables["payees"], "worldTables.payees")
        )
        return state
    }

    /// Classification of the oracle's result: the rows it updated, the matches it left alone, and how
    /// many rows it added (a first-sync Starting Balance row is not an imported row).
    private static func expectedResult(_ entry: [String: Any]) throws -> OracleValue {
        var raw = entry["result"]
        if let batch = raw as? [[String: Any]], let first = batch.first {
            raw = first["res"]
        }
        let result = try OracleJSON.object(raw, "result")
        let after = try OracleJSON.object(entry["after"], "after")
        let added = (result["added"] as? [String]) ?? []
        let startingRows = Set(try OracleJSON.objects(after["transactions"], "after.transactions")
            .filter { OracleJSON.int($0["starting_balance_flag"]) == 1 }
            .compactMap { $0["id"] as? String })
        // The first-sync Starting Balance row can itself be matched by a later download.
        let updated = ((result["updated"] as? [String]) ?? []).filter { !startingRows.contains($0) }.sorted()
        let ignored = ((result["updatedPreview"] as? [[String: Any]]) ?? []).filter { $0["ignored"] as? Bool == true }.count
        return .object([
            "updated": .array(updated.map(OracleValue.string)),
            "ignored": .number(Double(ignored)),
            "skippedDeleted": .number(0),
            "addedCount": .number(Double(added.filter { !startingRows.contains($0) }.count)),
        ])
    }

    private static func actualValue(
        outcome: ImportReconcileOutcome,
        database: BudgetDatabase,
        input: [String: Any],
        worldTables: [String: Any]
    ) async throws -> OracleValue {
        var updated: [String] = []
        var ignored = 0
        var skipped = 0
        for entry in outcome.plan.entries {
            switch entry {
            case .update(let update): updated += [update.existingID] + update.childIDs
            case .unchanged: ignored += 1
            case .skippedDeleted: skipped += 1
            case .insert: break
            }
        }
        let addedCount = outcome.plan.inserts.reduce(0) { $0 + 1 + $1.splits.count }
        let result: OracleValue = .object([
            "updated": .array(updated.sorted().map(OracleValue.string)),
            "ignored": .number(Double(ignored)),
            "skippedDeleted": .number(Double(skipped)),
            "addedCount": .number(Double(addedCount)),
        ])
        let state = try await readState(database, input: input, worldTables: worldTables)
        guard case .object(var fields) = state else { return state }
        fields["result"] = result
        return .object(fields)
    }

    static func readState(
        _ database: BudgetDatabase,
        input: [String: Any],
        worldTables: [String: Any]
    ) async throws -> OracleValue {
        let queue = await database.queue
        let (transactions, payees, rules) = try await queue.read { db -> ([[String: OracleValue]], [[String: OracleValue]], [[String: OracleValue]]) in
            func table(_ sql: String, rename: (inout [String: OracleValue]) -> Void = { _ in }) throws -> [[String: OracleValue]] {
                try Row.fetchAll(db, sql: sql).map { row in
                    var fields: [String: OracleValue] = [:]
                    for (column, value) in row { fields[column] = OracleValue.databaseValue(value) }
                    rename(&fields)
                    return fields
                }
            }
            let transactions = try table("""
                SELECT id, COALESCE(isParent, 0) AS is_parent, COALESCE(isChild, 0) AS is_child,
                       CASE WHEN COALESCE(isChild, 0) = 0 THEN NULL ELSE parent_id END AS parent_id,
                       acct AS account, category, amount, description AS payee, notes, date,
                       financial_id AS imported_id, error, imported_description AS imported_payee,
                       COALESCE(starting_balance_flag, 0) AS starting_balance_flag,
                       transferred_id AS transfer_id, cleared, COALESCE(reconciled, 0) AS reconciled,
                       COALESCE(tombstone, 0) AS tombstone, schedule
                FROM transactions
                """) { fields in
                if case .number(let day)? = fields["date"] {
                    let text = String(Int(day))
                    fields["date"] = .string("\(text.prefix(4))-\(text.dropFirst(4).prefix(2))-\(text.suffix(2))")
                }
            }
            return (
                transactions,
                try table("SELECT id, name, transfer_acct, COALESCE(tombstone, 0) AS tombstone FROM payees"),
                try table("SELECT id, COALESCE(tombstone, 0) AS tombstone FROM rules")
            )
        }
        return BankSyncOracleState.canonical(
            transactions: transactions,
            payees: payees,
            rules: rules,
            baselineTransactionIDs: try ids(input["transactions"], "input.transactions"),
            baselinePayeeIDs: try ids(worldTables["payees"], "worldTables.payees")
        )
    }

    // MARK: Seeding

    private struct SeedRow: Sendable {
        let sql: String
        let values: [DatabaseValue]
    }

    /// Clears the starter rows of the seeded tables, then inserts the upstream rows as dumped.
    static func seed(_ database: BudgetDatabase, tables: [String: Any], prefs: [String: Any]) async throws {
        var rows: [SeedRow] = []
        for table in seedTables {
            for (index, row) in try OracleJSON.objects(tables[table] ?? [], table).enumerated() {
                var row = row
                // The dump leaves out sort_order; keep the dumped order.
                if table == "transactions" { row["sort_order"] = Double(1000 - index) }
                let columns = row.keys.sorted()
                let placeholders = Array(repeating: "?", count: columns.count).joined(separator: ", ")
                rows.append(SeedRow(
                    sql: "INSERT INTO \(table) (\(columns.joined(separator: ", "))) VALUES (\(placeholders))",
                    values: try columns.map { try databaseValue(row[$0] ?? NSNull(), column: "\(table).\($0)") }
                ))
            }
        }
        let queue = await database.queue
        let order = Array(seedTables.reversed())
        let insertions = rows
        let preferences = try prefs.map { (id: $0.key, value: try OracleJSON.string(prefs, $0.key)) }
        try await queue.write { db in
            for table in order {
                try db.execute(sql: "DELETE FROM \(table)")
            }
            for preference in preferences {
                try db.execute(
                    sql: "INSERT OR REPLACE INTO preferences (id, value) VALUES (?, ?)",
                    arguments: [preference.id, preference.value]
                )
            }
            for row in insertions {
                try db.execute(sql: row.sql, arguments: StatementArguments(row.values as [any DatabaseValueConvertible]))
            }
        }
    }

    private static func databaseValue(_ value: Any, column: String) throws -> DatabaseValue {
        switch value {
        case is NSNull:
            return .null
        case let string as String:
            return string.databaseValue
        case let number as NSNumber:
            if String(cString: number.objCType) == "d" { return number.doubleValue.databaseValue }
            return number.int64Value.databaseValue
        default:
            throw OracleReplayError.malformedFixture("unsupported value in \(column)")
        }
    }
}
