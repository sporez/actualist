import Foundation
@testable import Actualist

/// Production replays for every account lifecycle observation.
enum AccountLifecycleScenarios {
    static let now = Date(timeIntervalSince1970: 1_790_510_400)
    static let localDay = AccountLifecycleDay(isoDate: "2026-09-27", transactionDate: 20260927)
    static let transferIDs = AccountClosingTransferIDs(source: "id2", destination: "id3")

    private static let linkedActions = ["pluggyai", "akahu", "enableBanking", "goCardless"].flatMap { source in
        [(id: "close-unlink-\(source)", source: source, empty: false),
         (id: "delete-unlink-\(source)", source: source, empty: true)]
    }

    private static let goCardlessUnlinks = [
        "unlink-gocardless-last-reference": "GoCardless last",
        "unlink-gocardless-shared-bank": "GoCardless A",
        "unlink-gocardless-without-token": "GoCardless no token",
        "unlink-gocardless-remote-failure": "GoCardless remote failure",
    ]
    static let replayedCaseIDs = [
        "rename-open-history",
        "rename-closed",
        "rename-handler-input-boundary",
        "reopen-repeat-history",
        "close-empty-history",
        "close-zero",
        "close-positive-on-to-on-history",
        "close-negative-on-to-on",
        "close-on-to-off-hidden-category",
        "close-off-to-on",
        "close-off-to-off",
        "close-self-transfer-refusal",
        "close-split-balance",
        "forced-delete-simple",
        "forced-delete-split-transfer-graph",
        "forced-delete-linked-zero",
        "forced-delete-missing-payee",
        "forced-delete-linked-missing-payee",
        "forced-delete-filtered-rows",
        "forced-delete-surviving-child",
        "forced-delete-damaged-links",
        "link-simplefin-new-bank",
        "link-simplefin-existing-bank",
        "link-simplefin-same-domain-other-name",
        "link-simplefin-no-institution-or-domain",
        "unlink-simplefin",
        "close-unlink-undo-boundary",
        "schedule-close-reopen-eligibility",
        "close-gocardless-missing-bank",
        "delete-gocardless-missing-config",
    ] + linkedActions.map(\.id) + goCardlessUnlinks.keys.sorted()

    /// Oracle message lists a replay deliberately leaves out. A link's `operationMessages` include
    /// the mocked first download's `last_sync` and `bank_sync_status`; its `linkMessages` are compared.
    static let messageKeysNotReplayed: [String: Set<String>] = Dictionary(
        uniqueKeysWithValues: [
            "link-simplefin-new-bank",
            "link-simplefin-existing-bank",
            "link-simplefin-same-domain-other-name",
            "link-simplefin-no-institution-or-domain",
        ].map { ($0, ["operationMessages"]) }
    )

    static func replay(_ caseID: String) async throws -> [String: OracleValue] {
        let permit = await TestFixtureGate.shared.acquire()
        defer { permit.release() }
        if let action = linkedActions.first(where: { $0.id == caseID }) {
            return try await linkedAccount(caseID, source: action.source, empty: action.empty)
        }
        if goCardlessUnlinks[caseID] != nil || caseID.contains("gocardless-missing") {
            return try await linkedAccount(caseID, source: "goCardless", empty: caseID.hasPrefix("delete-"))
        }
        if caseID.hasPrefix("forced-delete-") {
            return try await forceDelete(caseID)
        }
        switch caseID {
        case "rename-open-history":
            return try await renameOpenHistory()
        case "rename-closed":
            return try await renameClosed()
        case "rename-handler-input-boundary":
            return try await renameHandlerInputBoundary()
        case "reopen-repeat-history":
            return try await reopenRepeatHistory()
        case "close-empty-history":
            return try await closeEmptyHistory()
        case "close-zero":
            return try await closeZero()
        case "close-positive-on-to-on-history":
            return try await transferClose(balance: 4250, sourceOffBudget: false, destinationOffBudget: false)
        case "close-negative-on-to-on":
            return try await transferClose(balance: -2300, sourceOffBudget: false, destinationOffBudget: false)
        case "close-on-to-off-hidden-category":
            return try await transferClose(
                balance: 3100,
                sourceOffBudget: false,
                destinationOffBudget: true,
                destinationSortOrder: 16384,
                category: "hidden-category"
            )
        case "close-off-to-on":
            return try await transferClose(
                balance: 1700,
                sourceOffBudget: true,
                destinationOffBudget: false,
                destinationSortOrder: 16384
            )
        case "close-off-to-off":
            return try await transferClose(balance: 900, sourceOffBudget: true, destinationOffBudget: true)
        case "close-self-transfer-refusal":
            return try await closeSelfTransferRefusal()
        case "close-split-balance":
            return try await closeSplitBalance()
        case "link-simplefin-new-bank":
            return try await linkSimpleFIN()
        case "link-simplefin-existing-bank":
            return try await linkSimpleFIN(existingBank: (bankID: "synthetic.example", name: "Synthetic Bank"))
        case "link-simplefin-same-domain-other-name":
            return try await linkSimpleFIN(existingBank: (bankID: "synthetic.example", name: "Other Bank"))
        case "link-simplefin-no-institution-or-domain":
            return try await linkSimpleFIN(institution: nil, orgDomain: nil)
        case "unlink-simplefin":
            return try await unlinkSimpleFIN()
        case "close-unlink-undo-boundary":
            return try await linkedAccount(caseID, source: "simpleFin", empty: false)
        case "schedule-close-reopen-eligibility":
            return try await scheduleCloseReopenEligibility()
        default:
            throw AccountLifecycleOracleError.unknownCase(caseID)
        }
    }

    private static func renameOpenHistory() async throws -> [String: OracleValue] {
        let budget = try await AccountLifecycleReplayBudget(seeds: [
            ReplaySQL.account("source", name: "Before"),
            ReplaySQL.payee("source"),
        ].joined())
        try await budget.rename("source", from: "Before", to: "After")
        let messages = try await budget.capturedMessages()
        let after = try budget.record("accounts", id: "source")
        return [
            "operationMessages": ReplayNormalizer.messages(messages),
            "afterOperation": after,
        ]
    }

    private static func renameClosed() async throws -> [String: OracleValue] {
        let budget = try await AccountLifecycleReplayBudget(seeds: [
            ReplaySQL.account("source", name: "Closed before", closed: true),
            ReplaySQL.payee("source"),
        ].joined())
        let before = try budget.record("accounts", id: "source")
        try await budget.rename("source", from: "Closed before", to: "Closed after")
        let messages = try await budget.capturedMessages()
        let after = try budget.record("accounts", id: "source")
        return [
            "before": before,
            "operationMessages": ReplayNormalizer.messages(messages),
            "after": after,
        ]
    }

    /// Submits each name against the current name, as the rename sheet does.
    private static func renameHandlerInputBoundary() async throws -> [String: OracleValue] {
        let budget = try await AccountLifecycleReplayBudget(seeds: [
            ReplaySQL.account("source", name: "Original"),
            ReplaySQL.account("peer", name: "Duplicate", sortOrder: 32768),
            ReplaySQL.payee("source"),
            ReplaySQL.payee("peer"),
        ].joined())
        var messages: [ActualSyncDecodedMessage] = []
        for submitted in ["Original", "  Original  ", "Duplicate", "duplicate"] {
            let current = try budget.accountName("source")
            try await budget.rename("source", from: current, to: submitted)
            messages += try await budget.capturedMessages()
        }
        let after = try budget.snapshot()
        return [
            "operationMessages": ReplayNormalizer.messages(messages),
            "after": after,
        ]
    }

    private static func reopenRepeatHistory() async throws -> [String: OracleValue] {
        let budget = try await AccountLifecycleReplayBudget(seeds: [
            ReplaySQL.account("source", name: "Closed", closed: true),
            ReplaySQL.payee("source"),
        ].joined())
        try await budget.reopen("source")
        let firstMessages = try await budget.capturedMessages()
        try await budget.reopen("source")
        let repeatMessages = try await budget.capturedMessages()
        let afterRepeat = try budget.record("accounts", id: "source")
        return [
            "firstMessages": ReplayNormalizer.messages(firstMessages),
            // The oracle records the messages of both calls under this key.
            "repeatMessages": ReplayNormalizer.messages(firstMessages + repeatMessages),
            "afterRepeat": afterRepeat,
        ]
    }

    private static func closeEmptyHistory() async throws -> [String: OracleValue] {
        let budget = try await AccountLifecycleReplayBudget(seeds: [
            ReplaySQL.account("source", name: "Empty"),
            ReplaySQL.payee("source"),
        ].joined())
        try await budget.close("source", destination: nil)
        let messages = try await budget.capturedMessages()
        let afterOperation = try budget.snapshot()
        return [
            "operationMessages": ReplayNormalizer.messages(messages),
            "afterOperation": afterOperation,
        ]
    }

    private static func closeZero() async throws -> [String: OracleValue] {
        let budget = try await AccountLifecycleReplayBudget(seeds: [
            ReplaySQL.account("source", name: "Zero"),
            ReplaySQL.transaction("zero-row", acct: "source", amount: 0),
            ReplaySQL.payee("source"),
        ].joined())
        try await budget.close("source", destination: nil)
        let messages = try await budget.capturedMessages()
        let after = try budget.snapshot()
        return [
            "operationMessages": ReplayNormalizer.messages(messages),
            "after": after,
        ]
    }

    /// Closes `source` into `destination` with the balance held in `opening-row`. The injected
    /// transfer IDs are `id2` on the source and `id3` on the destination.
    private static func transferClose(
        balance: Int,
        sourceOffBudget: Bool,
        destinationOffBudget: Bool,
        destinationSortOrder: Int = 32768,
        category: String? = nil
    ) async throws -> [String: OracleValue] {
        var seeds = [
            ReplaySQL.account("source", name: "Synthetic source", offBudget: sourceOffBudget),
            ReplaySQL.account(
                "destination",
                name: "Synthetic destination",
                offBudget: destinationOffBudget,
                sortOrder: destinationSortOrder
            ),
            ReplaySQL.payee("source"),
            ReplaySQL.payee("destination"),
            ReplaySQL.transaction("opening-row", acct: "source", amount: balance),
        ]
        if category != nil {
            seeds.append(ReplaySQL.hiddenCategory)
        }
        let budget = try await AccountLifecycleReplayBudget(seeds: seeds.joined())
        try await budget.close("source", destination: "destination", category: category)
        let messages = try await budget.capturedMessages()
        let afterOperation = try budget.snapshot()
        let sourceTransaction = try budget.record("transactions", id: "id2")
        let destinationTransaction = try budget.record("transactions", id: "id3")
        return [
            "operationMessages": ReplayNormalizer.messages(messages),
            "afterOperation": afterOperation,
            "sourceTransaction": sourceTransaction,
            "destinationTransaction": destinationTransaction,
        ]
    }

    /// A blocked review is not committable, so no write happens.
    private static func closeSelfTransferRefusal() async throws -> [String: OracleValue] {
        let budget = try await AccountLifecycleReplayBudget(seeds: [
            ReplaySQL.account("source", name: "Self"),
            ReplaySQL.payee("source"),
            ReplaySQL.transaction("balance-row", acct: "source", amount: 500),
        ].joined())
        let before = try budget.snapshot()
        try await budget.close("source", destination: "source")
        let messages = try await budget.capturedMessages()
        let after = try budget.snapshot()
        return [
            "operationMessages": ReplayNormalizer.messages(messages),
            "before": before,
            "after": after,
        ]
    }

    /// The split parent is excluded from the balance; its children and the ordinary row are included.
    private static func closeSplitBalance() async throws -> [String: OracleValue] {
        let budget = try await AccountLifecycleReplayBudget(seeds: [
            ReplaySQL.account("source", name: "Split source"),
            ReplaySQL.account("destination", name: "Split destination", sortOrder: 32768),
            ReplaySQL.payee("source"),
            ReplaySQL.payee("destination"),
            splitFamily("source"),
            ReplaySQL.transaction("ordinary-row", acct: "source", amount: 300),
        ].joined())
        try await budget.close("source", destination: "destination")
        let messages = try await budget.capturedMessages()
        let after = try budget.snapshot()
        let sourceClosingRow = try budget.record("transactions", id: "id2")
        return [
            "operationMessages": ReplayNormalizer.messages(messages),
            "after": after,
            "sourceClosingRow": sourceClosingRow,
        ]
    }

    private static func splitFamily(_ account: String) -> String {
        [
            ReplaySQL.transaction("split-parent", acct: account, amount: 1000, isParent: true),
            ReplaySQL.transaction("split-child-a", acct: account, amount: 400, parentID: "split-parent", isChild: true),
            ReplaySQL.transaction("split-child-b", acct: account, amount: 600, parentID: "split-parent", isChild: true),
        ].joined()
    }

    private static func forceDelete(_ caseID: String) async throws -> [String: OracleValue] {
        var seeds = [ReplaySQL.payee("source")]
        let counterpart: String?
        switch caseID {
        case "forced-delete-simple":
            counterpart = nil
            seeds += [
                ReplaySQL.account("source", name: "Forced simple"),
                ReplaySQL.transaction("simple-a", acct: "source", amount: 100),
                ReplaySQL.transaction("simple-b", acct: "source", amount: -40),
            ]
        case "forced-delete-linked-zero":
            counterpart = nil
            seeds += [
                ReplaySQL.syncedBank(id: "bank-1", bankID: "remote-bank-1", name: "Synthetic bank-1"),
                ReplaySQL.account("source", name: "Linked zero", syncSource: "simpleFin"),
                ReplaySQL.transaction("settled", acct: "source", amount: 100),
                ReplaySQL.transaction("outstanding", acct: "source", amount: -100),
                "UPDATE transactions SET reconciled = 1 WHERE id = 'settled';",
                "UPDATE transactions SET cleared = 0 WHERE id = 'outstanding';",
                ReplaySQL.scheduleSeeds,
            ]
        case "forced-delete-missing-payee", "forced-delete-linked-missing-payee":
            counterpart = nil
            let linked = caseID == "forced-delete-linked-missing-payee"
            seeds = [
                linked ? ReplaySQL.syncedBank(id: "bank-1", bankID: "remote-bank-1", name: "Synthetic bank-1") : "",
                ReplaySQL.account("source", name: "Missing payee", syncSource: linked ? "simpleFin" : nil),
                ReplaySQL.transaction("ordinary", acct: "source", amount: 100),
            ]
        case "forced-delete-filtered-rows":
            counterpart = nil
            seeds += [
                ReplaySQL.account("source", name: "Filtered rows"), splitFamily("source"),
                ReplaySQL.transaction("undated", acct: "source", amount: 100),
                "UPDATE transactions SET date = NULL WHERE id = 'undated';",
                "UPDATE transactions SET tombstone = 1 WHERE id = 'split-parent';",
                "UPDATE transactions SET parent_id = 'missing' WHERE id = 'split-child-b';",
            ]
        case "forced-delete-damaged-links":
            counterpart = "peer"
            seeds += [
                ReplaySQL.account("source", name: "Mixed links"),
                ReplaySQL.account("destination", name: "Other account", sortOrder: 32768),
                ReplaySQL.payee("destination"),
                "INSERT INTO payees VALUES ('shop', 'Shop', NULL, 0, 1, 0);",
                ReplaySQL.transaction("wrong", acct: "source", amount: -10, payee: "transfer-destination", transferID: "unrelated"),
                ReplaySQL.transaction("dangling", acct: "source", amount: -20, payee: "transfer-destination", transferID: "missing"),
                ReplaySQL.transaction("unrelated", acct: "destination", amount: -30, payee: "shop"),
                ReplaySQL.transaction("valid", acct: "source", amount: -40, payee: "transfer-destination", transferID: "peer"),
                ReplaySQL.transaction("peer", acct: "destination", amount: 40, payee: "transfer-source", transferID: "valid"),
                ReplaySQL.transaction("internal-a", acct: "source", amount: -50, payee: "transfer-source", transferID: "internal-b"),
                ReplaySQL.transaction("internal-b", acct: "source", amount: 50, payee: "transfer-source", transferID: "internal-a"),
                ReplaySQL.transaction("old", acct: "source", amount: -60, payee: "transfer-destination", transferID: "deleted"),
                ReplaySQL.transaction("deleted", acct: "destination", amount: 60, payee: "transfer-source", transferID: "old"),
                "UPDATE transactions SET tombstone = 1 WHERE id = 'deleted';",
            ]
        case "forced-delete-split-transfer-graph", "forced-delete-surviving-child":
            let child = caseID == "forced-delete-surviving-child"
            let name = child ? "Child" : "Graph"
            let source = child ? "paired" : "source-transfer"
            let opposite = child ? "split-child-a" : "id2"
            counterpart = opposite
            seeds += [
                ReplaySQL.account("source", name: "\(name) source"),
                ReplaySQL.account("destination", name: "\(name) destination", sortOrder: 32768),
                ReplaySQL.payee("destination"),
                splitFamily(child ? "destination" : "source"),
                ReplaySQL.transaction(source, acct: "source", amount: child ? -400 : -700),
                child ? "" : ReplaySQL.transaction(opposite, acct: "destination", amount: 700),
                "UPDATE transactions SET description = 'transfer-source', transferred_id = '\(source)' WHERE id = '\(opposite)';",
                "UPDATE transactions SET description = 'transfer-destination', transferred_id = '\(opposite)' WHERE id = '\(source)';",
                child ? "UPDATE transactions SET notes = 'Child note', reconciled = 1 WHERE id = 'split-child-a';"
                    : "UPDATE transactions SET notes = 'Synthetic existing transfer', cleared = (id != 'id2') WHERE transferred_id IS NOT NULL;",
            ]
        default:
            throw AccountLifecycleOracleError.unknownCase(caseID)
        }
        let budget = try await AccountLifecycleReplayBudget(seeds: seeds.joined())
        let before = try budget.rows("transactions")
        let linkedBefore = caseID == "forced-delete-linked-missing-payee" ? try budget.snapshot() : nil
        var result = try await performLifecycleAction(caseID, database: budget.database, unlinkOnly: false)
        result["before"] = linkedBefore
        if let counterpart {
            result["seededRows"] = .array(before)
            result["counterpart"] = try budget.record("transactions", id: counterpart)
        }
        result["operationMessages"] = ReplayNormalizer.messages(try await budget.capturedMessages())
        result["after"] = try budget.snapshot()
        return result
    }

    /// The account cells a link writes. The oracle's mocked first download also writes `last_sync`
    /// and `bank_sync_status`; Actualist links without downloading, so those are not compared.
    private static let linkColumns: Set<String> = ["account_id", "bank", "account_sync_source"]

    /// Links the unlinked account `source`. Actual's `institution` is SimpleFIN's `org.name`, which
    /// Actualist decodes as `orgName`. An existing bank is seeded with a stored message, as the
    /// oracle seeds it through `insertWithUUID`. The bank a link creates is aliased to the oracle's `id2`.
    private static func linkSimpleFIN(
        existingBank: (bankID: String, name: String)? = nil,
        institution: String? = "Synthetic Bank",
        orgDomain: String? = "synthetic.example"
    ) async throws -> [String: OracleValue] {
        var seeds = [
            ReplaySQL.account("source", name: "Synthetic source"),
            ReplaySQL.payee("source"),
        ]
        if let existingBank {
            seeds.append(ReplaySQL.syncedBank(id: "bank-existing", bankID: existingBank.bankID, name: existingBank.name))
        }
        let budget = try await AccountLifecycleReplayBudget(seeds: seeds.joined())
        let remote = SimpleFINRemoteAccount(
            accountID: "remote-account-simplefin",
            name: "Synthetic checking",
            balance: "0.00",
            currency: "USD",
            institution: nil,
            orgName: institution,
            orgDomain: orgDomain,
            orgID: "org-synthetic"
        )
        try await budget.linkBankAccount("source", to: remote)
        let messages = try await budget.capturedMessages()
        let minted = Set(messages.filter { $0.dataset == "banks" }.map(\.row)).subtracting(["bank-existing"])
        let aliases = Dictionary(uniqueKeysWithValues: minted.map { ($0, "id2") })
        let linkMessages = messages
            .filter { $0.dataset == "banks" || ($0.dataset == "accounts" && linkColumns.contains($0.column)) }
            .map { message in
                ActualSyncDecodedMessage(
                    timestamp: message.timestamp,
                    dataset: message.dataset,
                    row: aliases[message.row] ?? message.row,
                    column: message.column,
                    serializedValue: aliases.first { "S:\($0.key)" == message.serializedValue }
                        .map { "S:\($0.value)" } ?? message.serializedValue
                )
            }
        guard case .object(let account) = try budget.record("accounts", id: "source") else {
            throw AccountLifecycleOracleError.malformedReplay("link: account source")
        }
        var accountLink = account.filter { linkColumns.contains($0.key) }
        if case .string(let bank)? = accountLink["bank"], let alias = aliases[bank] {
            accountLink["bank"] = .string(alias)
        }
        return [
            "linkMessages": ReplayNormalizer.messages(linkMessages),
            "bankRows": .array(try budget.rows("banks", aliases: aliases)),
            "accountLink": .object(accountLink),
        ]
    }

    private static func unlinkSimpleFIN() async throws -> [String: OracleValue] {
        let budget = try await AccountLifecycleReplayBudget(seeds: [
            ReplaySQL.bank,
            ReplaySQL.account("source", name: "SimpleFIN", syncSource: "simpleFin"),
            ReplaySQL.payee("source"),
        ].joined())
        try await budget.unlinkBankAccount("source")
        let messages = try await budget.capturedMessages()
        let after = try budget.record("accounts", id: "source")
        return [
            "operationMessages": ReplayNormalizer.messages(messages),
            "after": after,
        ]
    }

    private static func linkedAccount(_ caseID: String, source: String, empty: Bool) async throws -> [String: OracleValue] {
        let unlinkName = goCardlessUnlinks[caseID]
        let shared = caseID == "unlink-gocardless-shared-bank"
        let bank = unlinkName == nil ? "bank-1" : "bank-gocardless"
        let budget = try await AccountLifecycleReplayBudget(seeds: [
            caseID == "close-gocardless-missing-bank" ? "" : ReplaySQL.syncedBank(
                id: bank, bankID: "remote-\(bank)", name: "Synthetic \(bank)"
            ),
            ReplaySQL.account("source", name: unlinkName ?? "Linked close", syncSource: source, bank: bank),
            empty || unlinkName != nil ? "" : ReplaySQL.transaction("zero-row", acct: "source", amount: 0),
            ReplaySQL.payee("source"),
            shared ? ReplaySQL.account(
                "peer", name: "GoCardless B", sortOrder: 32768, syncSource: source, bank: bank, remote: "remote-account-b"
            ) : "",
        ].joined())
        var observed = try await performLifecycleAction(caseID, database: budget.database, unlinkOnly: unlinkName != nil)
        observed["operationMessages"] = ReplayNormalizer.messages(try await budget.capturedMessages())
        observed[shared ? "source" : "after"] = try budget.record("accounts", id: "source")
        if shared { observed["peer"] = try budget.record("accounts", id: "peer") }
        return observed
    }

    @MainActor
    private static func performLifecycleAction(
        _ caseID: String, database: BudgetDatabase, unlinkOnly: Bool
    ) async throws -> [String: OracleValue] {
        let endpoint = StubHTTPEndpoint()
        let failure = caseID == "unlink-gocardless-remote-failure"
        endpoint.respond(sequence: [.init(statusCode: failure ? 500 : 200, body: #"{"status":"ok"}"#)])
        let keychain = KeychainStore(service: UUID().uuidString, account: "token", backend: FakeKeychainBackend())
        if caseID != "unlink-gocardless-without-token" { try keychain.saveActualSyncToken("synthetic-token") }
        let store = LocalFirstActualStore(
            keychain: keychain, transportSession: endpoint.makeSession(), pendingLocalMessageFlushRetryDelays: []
        )
        let budgetID = AccountLifecycleReplayBudget.budgetID
        store.installTestSession(database: database, budgetID: budgetID)
        if caseID != "delete-gocardless-missing-config" { store.openedServerURLString = "https://sync.example" }
        let forced = caseID.hasPrefix("forced-delete-")
        let review = try await store.accountLifecycle.accountLifecycleReview(request: .init(
            budgetID: budgetID, accountID: "source",
            requestedAction: forced ? .forceDelete : .close(destinationAccountID: nil, categoryID: nil)
        ))
        var observed: [String: OracleValue] = [:]
        do {
            if unlinkOnly {
                let opening = try BudgetSession.require(store.session, for: budgetID)
                guard case .unlinked = try await store.accountLifecycle.unlinkBeforeClose(review, opening: opening) else {
                    throw AccountLifecycleOracleError.malformedReplay("Unlink refused")
                }
            } else if forced && caseID.hasSuffix("-missing-payee") {
                // The oracle throws. Actualist refuses the same deletion during review.
                guard review.blockers == [.missingDeletionPayee], review.resolvedAction == nil,
                      case .reviewChanged(let fresh) = try await store.accountLifecycle.commitAccountLifecycleAndRefresh(reviewed: review),
                      fresh.blockers == review.blockers else {
                    throw AccountLifecycleOracleError.malformedReplay("Expected a missing payee refusal")
                }
                observed["threw"] = .number(1)
            } else {
                guard case .applied = try await store.accountLifecycle.commitAccountLifecycleAndRefresh(reviewed: review) else {
                    throw AccountLifecycleOracleError.malformedReplay("Close refused")
                }
            }
        } catch AccountLifecycleCommandError.unlinkedBeforeClose where caseID == "close-gocardless-missing-bank" {
            observed["threw"] = .number(1)
        } catch AccountLifecycleCommandError.unlinkedBeforeDelete where caseID == "delete-gocardless-missing-config" {
            observed["threw"] = .number(1)
        }
        if forced {
            guard endpoint.requests.isEmpty else {
                throw AccountLifecycleOracleError.malformedReplay("Unexpected remote call during deletion")
            }
            return observed
        }
        observed["remoteCalls"] = .array(try endpoint.requests.map { request in
            guard let body = endpoint.lastRequestBody, let url = request.url else {
                throw AccountLifecycleOracleError.malformedReplay("Missing POST body or URL")
            }
            return .object([
                "url": .string(url.absoluteString),
                "body": try OracleValue(json: JSONSerialization.jsonObject(with: body)),
                "tokenHeaderPresent": .number(request.value(forHTTPHeaderField: "X-ACTUAL-TOKEN")?.isEmpty == false ? 1 : 0),
            ])
        })
        return observed
    }

    /// Clears the day marker before each forced run, so a run on the same fixed day is not skipped.
    private static func scheduleCloseReopenEligibility() async throws -> [String: OracleValue] {
        let budget = try await AccountLifecycleReplayBudget(seeds: [
            ReplaySQL.account("source", name: "Synthetic source"),
            ReplaySQL.transaction("zero-row", acct: "source", amount: 0),
            ReplaySQL.payee("source"),
            ReplaySQL.scheduleSeeds,
        ].joined())

        let before = try budget.scheduleSnapshot()
        try await budget.close("source", destination: nil)
        let closeMessages = try await budget.capturedMessages()
        let afterClose = try budget.scheduleSnapshot()

        try await budget.advanceSchedules()
        let closedServiceMessages = try await budget.capturedMessages()
        let closedScheduledTransactions = try budget.rows(
            "transactions",
            where: " WHERE schedule = 'schedule-source'"
        )

        try await budget.reopen("source")
        let reopenMessages = try await budget.capturedMessages()
        let afterReopen = try budget.scheduleSnapshot()

        try await budget.advanceSchedules()
        let openServiceMessages = try await budget.capturedMessages()
        let aliases = try budget.scheduledTransactionAliases()
        let openScheduledTransactions = try budget.rows(
            "transactions",
            where: " WHERE schedule = 'schedule-source'",
            aliases: aliases
        )

        return [
            "before": before,
            "closeMessages": ReplayNormalizer.messages(closeMessages),
            "afterClose": afterClose,
            "closedServiceMessages": ReplayNormalizer.messages(closedServiceMessages),
            "closedScheduledTransactions": .array(closedScheduledTransactions),
            "reopenMessages": ReplayNormalizer.messages(reopenMessages),
            "afterReopen": afterReopen,
            "openServiceMessages": ReplayNormalizer.messages(openServiceMessages, aliases: aliases),
            "openScheduledTransactions": .array(openScheduledTransactions),
        ]
    }
}

extension AccountLifecycleReplayBudget {
    func rename(_ accountID: String, from current: String, to newName: String) async throws {
        _ = try await AccountLifecycleCommitSQL.commitAccountLifecycleMutation(
            .rename(AccountRenameCommand(accountID: accountID, expectedCurrentName: current, newName: newName)),
            now: AccountLifecycleScenarios.now,
            in: database
        )
    }

    func reopen(_ accountID: String) async throws {
        _ = try await AccountLifecycleCommitSQL.commitAccountLifecycleMutation(
            .reopen(AccountReopenCommand(accountID: accountID, expectedClosed: true)),
            now: AccountLifecycleScenarios.now,
            in: database
        )
    }

    /// Reviews first, as the close sheet does. A blocked review is not committed.
    func close(_ accountID: String, destination: String?, category: String? = nil) async throws {
        let review = try await AccountLifecycleReviewSQL.accountLifecycleReview(
            request: AccountLifecycleReviewRequest(
                budgetID: Self.budgetID,
                accountID: accountID,
                requestedAction: .close(destinationAccountID: destination, categoryID: category)
            ),
            localDay: AccountLifecycleScenarios.localDay,
            in: database
        )
        guard review.blockers.isEmpty else { return }
        _ = try await AccountLifecycleCommitSQL.commitAccountLifecycleReview(
            review,
            now: AccountLifecycleScenarios.now,
            localDay: { AccountLifecycleScenarios.localDay },
            transferIDs: AccountLifecycleScenarios.transferIDs,
            in: database
        )
    }

    /// `BankSyncWorkflows.linkBankAccount` without the store: build the link messages, then commit them.
    func linkBankAccount(_ accountID: String, to remote: SimpleFINRemoteAccount) async throws {
        var builder = LocalFirstSyncMessageBuilder()
        let drafts = try await BankSyncLinkSQL.makeBankSyncLinkMessages(
            accountID: accountID, remote: remote, builder: &builder, in: database
        )
        _ = try await database.commitLocalSyncMessagesAndEnqueue(drafts, now: AccountLifecycleScenarios.now)
    }

    func unlinkBankAccount(_ accountID: String) async throws {
        var builder = LocalFirstSyncMessageBuilder()
        let drafts = try await BankSyncLinkSQL.makeBankSyncUnlinkMessages(accountID: accountID, builder: &builder, in: database)
        _ = try await database.commitLocalSyncMessagesAndEnqueue(drafts, now: AccountLifecycleScenarios.now)
    }

    func advanceSchedules() async throws {
        try clearScheduleDayMarker()
        _ = try await SchedulePostingSQL.advanceSchedules(
            budgetID: Self.budgetID,
            today: AccountLifecycleScenarios.localDay.isoDate,
            now: AccountLifecycleScenarios.now,
            in: database
        )
    }
}
