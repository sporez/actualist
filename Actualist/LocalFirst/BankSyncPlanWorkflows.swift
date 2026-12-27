import Foundation

/// Batched Bank Sync planning: one rule/metadata snapshot for every linked
/// account in the run. SimpleFIN accounts share one provider resolution, one
/// transactions request and one account-metadata request; Enable Banking
/// accounts then download one at a time (`EnableBankingWorkflows`), as Actual's
/// web Sync All does. A SimpleFIN failure does not stop the Enable Banking
/// accounts of the same run. Produces immutable review/apply plans and never
/// writes transaction data. The store owns it.
@MainActor
final class BankSyncPlanWorkflows: BankSyncRunRepositoryProtocol {
    // The store creates this lazily and keeps it for its whole life, so the
    // store outlives every holder of it.
    private unowned let store: LocalFirstActualStore

    init(store: LocalFirstActualStore) {
        self.store = store
    }

    /// `enableBankingDeadline` bounds the Enable Banking requests of a
    /// background run (`EnableBankingWorkflows.downloads`). With
    /// `omitsUnconfiguredSimpleFIN`, SimpleFIN accounts that nothing can serve
    /// are left out instead of failing the run. `beforeSimpleFINRequest` runs
    /// once SimpleFIN has a source and before it is asked for transactions;
    /// when it throws, SimpleFIN is not asked.
    func downloadBankSyncRun(
        accountIDs: [String],
        budgetID: String,
        omitsUnconfiguredSimpleFIN: Bool = false,
        beforeSimpleFINRequest: (@MainActor () async throws -> Void)? = nil,
        enableBankingDeadline: ContinuousClock.Instant? = nil
    ) async throws -> BankSyncDownloadRun {
        guard !accountIDs.isEmpty else { return BankSyncDownloadRun(plans: []) }
        try Task.checkCancellation()

        let opening = try BudgetSession.require(store.session, for: budgetID)
        let database = opening.database
        var seen = Set<String>()
        let accountIDs = accountIDs.filter { seen.insert($0).inserted }
        // A run shares one token, consumed independently for each account.
        let runID = UUID()
        let generations = Dictionary(uniqueKeysWithValues: accountIDs.map { id in
            opening.bankSync.generationByAccount[id] = runID
            opening.bankSync.firstSyncLegIDsByAccount[id] = nil
            return (id, runID)
        })
        func requireOpening() throws {
            try store.requireSyncSession(database: database, budgetID: budgetID, generation: opening.generation)
        }
        let linkedByID = Dictionary(uniqueKeysWithValues: try await BankSyncLinkSQL.bankSyncLinkedAccounts(in: database)
            .map { ($0.id, $0) })
        try requireOpening()
        let linked = try accountIDs.map { accountID in
            guard let account = linkedByID[accountID] else {
                throw BankSyncWorkflows.BankSyncStoreError.notLinked
            }
            return account
        }
        let kinds = try linked.map { account in
            guard let kind = BankSyncProviderKind(syncSource: account.syncSource) else {
                throw BankSyncWorkflows.BankSyncStoreError.unsupportedProvider
            }
            return kind
        }
        let simpleFINIndices = linked.indices.filter { kinds[$0] == .simpleFIN }
        let enableBankingIndices = linked.indices.filter { kinds[$0] == .enableBanking }

        let storageID = try await BudgetModeSQL.fetchBudgetModeIdentity(in: database).storageID
        let links = linked.map { BankSyncLinkIdentity(storageID: storageID, accountID: $0.id,
            remoteAccountID: $0.remoteAccountID, syncSource: $0.syncSource) }
        let simpleFINLinks = simpleFINIndices.map { links[$0] }
        guard store.database === database else {
            throw BankSyncWorkflows.BankSyncStoreError.staleGeneration
        }
        // A run without SimpleFIN accounts never asks the server about SimpleFIN.
        // A SimpleFIN failure is recorded like before; it ends the run only when
        // no Enable Banking account is left to download, as Actual's web Sync
        // All carries on with the other providers.
        var simpleFINFailure: (any Error)?
        func failSimpleFIN(_ error: Error) async throws {
            await recordBankSyncFailure(error, links: simpleFINLinks, generations: generations,
                opening: opening)
            guard !enableBankingIndices.isEmpty, !error.isCancellation,
                  (error as? BankSyncWorkflows.BankSyncStoreError) != .staleGeneration else {
                throw error
            }
            simpleFINFailure = error
        }
        var provider: SimpleFINWorkflows.Provider?
        var omittedSimpleFIN = false
        if !simpleFINIndices.isEmpty {
            do {
                provider = try await store.simpleFIN.provider(budgetID: budgetID)
            } catch BankSyncWorkflows.BankSyncStoreError.notConfigured where omitsUnconfiguredSimpleFIN {
                omittedSimpleFIN = true
            } catch {
                try await failSimpleFIN(error)
            }
        }

        try requireOpening()
        let payees = try await PayeeSQL.fetchPayees(in: database)
        try requireOpening()
        let categories = try await CategorySQL.fetchCategories(in: database)
        try requireOpening()
        let payeeIDsByName = ImportReconcileSteps.payeeIDsByName(payees)
        let payeeNames = try await PayeeSQL.listedPayeeNames(in: database)
        try requireOpening()
        let categoryNames = categories.namesByID

        var startDates: [String] = []
        var accountHadLiveTransactions: [Bool] = []
        startDates.reserveCapacity(linked.count)
        accountHadLiveTransactions.reserveCapacity(linked.count)
        for account in linked {
            try Task.checkCancellation()
            let oldest = try await BankSyncLinkSQL.bankSyncOldestLiveTransactionDayID(
                accountID: account.id,
                in: database
            )
            try requireOpening()
            startDates.append(BankSyncAmounts.lookbackStartDate(
                oldestLiveTransactionDayID: oldest
            ))
            let isOpened = try await BankSyncLinkSQL.bankSyncHasOpeningBalance(accountID: account.id, in: database)
            try requireOpening()
            accountHadLiveTransactions.append(oldest != nil || isOpened)
        }

        var simpleFINResponse: SimpleFINTransactionsResponse?
        var remoteAccounts: [SimpleFINRemoteAccount] = []
        if let provider {
            let requestedStartDates = simpleFINIndices.map { startDates[$0] }
            func requireCurrentBatch() throws {
                try requireOpening()
                guard simpleFINLinks.allSatisfy({
                    opening.bankSync.generationByAccount[$0.accountID] == generations[$0.accountID]
                }) else { throw BankSyncWorkflows.BankSyncStoreError.staleGeneration }
            }
            #if DEBUG
            await store.testSeams?.readPublicationHook?(.simpleFINPreparation)
            #endif
            try requireCurrentBatch()
            do {
                try await beforeSimpleFINRequest?()
                try requireCurrentBatch()
                async let responseRequest = provider.transactions(
                    accountIDs: simpleFINIndices.map { linked[$0].remoteAccountID },
                    startDates: requestedStartDates
                )
                // Balance metadata improves first-sync opening-balance accuracy but is
                // not allowed to discard an otherwise valid transaction batch. The
                // download's own balance, then its startingBalance, remain the fallback.
                let needsBalanceMetadata = simpleFINIndices.contains { !accountHadLiveTransactions[$0] }
                async let accountsRequest: [SimpleFINRemoteAccount]? = needsBalanceMetadata
                    ? (try? await provider.remoteAccounts())
                    : []
                simpleFINResponse = try await responseRequest
                remoteAccounts = await accountsRequest ?? []
            } catch {
                try await failSimpleFIN(error)
            }
        }
        let remoteByID = remoteAccounts.reduce(into: [String: SimpleFINRemoteAccount]()) { result, remote in
            if result[remote.accountID] == nil {
                result[remote.accountID] = remote
            }
        }

        try requireOpening()
        let bankNames = try await BankSyncLinkSQL.bankSyncBankNames(
            accountIDs: enableBankingIndices.map { linked[$0].id },
            in: database
        )
        // The server leaves pending rows out only when asked; download
        // preparation reads the preference again and filters what arrives.
        var enableBankingRequests: [EnableBankingWorkflows.AccountRequest] = []
        for index in enableBankingIndices {
            try Task.checkCancellation()
            let preferences = try await BankSyncLinkSQL.bankSyncImportPreferences(
                accountID: linked[index].id,
                in: database
            )
            enableBankingRequests.append(EnableBankingWorkflows.AccountRequest(
                accountID: linked[index].id,
                remoteAccountID: linked[index].remoteAccountID,
                startDate: startDates[index],
                aspspName: bankNames[linked[index].id],
                importPending: preferences.importPending
            ))
        }
        try requireOpening()
        let enableBankingDownloads = try await store.enableBanking.downloads(
            enableBankingRequests,
            opening: opening,
            generations: generations,
            deadline: enableBankingDeadline
        )

        try requireOpening()
        // The accounts that were downloaded, in requested order.
        var included: [(index: Int, download: BankSyncAccountDownload)] = []
        for (index, account) in linked.enumerated() {
            switch kinds[index] {
            case .simpleFIN:
                if let simpleFINResponse {
                    included.append((index, resolvedDownload(for: account.remoteAccountID, response: simpleFINResponse)))
                }
            case .enableBanking:
                if let download = enableBankingDownloads[account.id] {
                    included.append((index, download))
                }
            }
        }

        var prepared: [BankSyncDownloadPreparation.Prepared] = []
        prepared.reserveCapacity(included.count)
        for (index, download) in included {
            try Task.checkCancellation()
            let account = linked[index]
            if download.hasError {
                prepared.append(BankSyncDownloadPreparation.Prepared(download: download))
            } else {
                let preferences = try await BankSyncLinkSQL.bankSyncImportPreferences(accountID: account.id, in: database)
                // Investment accounts still import the initial download and opening entry.
                var input = BankSyncDownloadPreparation.Prepared(download: download)
                if preferences.importTransactions || !accountHadLiveTransactions[index] {
                    input = try BankSyncDownloadPreparation.prepare(
                        download, provider: kinds[index], accountID: account.id,
                        payeeIDsByName: payeeIDsByName, preferences: preferences
                    )
                }
                input.importTransactions = preferences.importTransactions
                prepared.append(input)
            }
        }

        let allDrafts = prepared.flatMap(\.ruleDrafts)
        let previews = try await RulePreviewSQL.previewRules(
            for: allDrafts,
            dateTimeZone: ImportReconcileProjection.ruleDateTimeZone,
            in: database
        )
        try requireOpening()
        guard previews.count == allDrafts.count else {
            throw LocalFirstError.invalidLocalWrite("missing bank sync rule preview")
        }
        var previewOffset = 0
        for position in prepared.indices {
            try Task.checkCancellation()
            let account = linked[included[position].index]
            let count = prepared[position].candidates.count
            let projection = ImportReconcileProjection.project(
                candidates: prepared[position].candidates,
                previews: Array(previews[previewOffset..<(previewOffset + count)]),
                accountID: account.id,
                accountIsOffBudget: account.offbudget
            )
            for source in projection.movedSources {
                prepared[position].problems.append(
                    .unsupportedAccountMove(remoteTransactionID: prepared[position].candidates[source].financialID)
                )
            }
            prepared[position].projectedCandidates = projection.candidates
            prepared[position].skippedUnsupportedRule = !projection.sourcesWithSkippedRules.isEmpty
            previewOffset += count
        }

        var inputs: [String: (BankSyncLinkSQL.BankSyncLinkedAccount, BankSyncDownloadPreparation.Prepared, Bool)] = [:]
        var plans: [BankSyncReview.AccountPlan] = []
        plans.reserveCapacity(included.count)
        for (position, (index, _)) in included.enumerated() {
            try Task.checkCancellation()
            let account = linked[index]
            guard let generation = generations[account.id], store.database === database,
                  opening.bankSync.generationByAccount[account.id] == generation else {
                throw BankSyncWorkflows.BankSyncStoreError.staleGeneration
            }
            var plan = try await makeBankSyncPlan(
                account: account,
                link: links[index],
                generation: generation,
                prepared: prepared[position],
                remote: remoteByID[account.remoteAccountID],
                payeeNames: payeeNames,
                categoryNames: categoryNames,
                accountHadLiveTransactions: accountHadLiveTransactions[index],
                database: database
            )
            try requireOpening()
            guard opening.bankSync.generationByAccount[account.id] == generation else {
                throw BankSyncWorkflows.BankSyncStoreError.staleGeneration
            }
            if !accountHadLiveTransactions[index], plan.durableStatus == .ok {
                opening.bankSync.firstSyncLegIDsByAccount[account.id] = []
            }
            // A whole-request failure belongs to the SimpleFIN batch only.
            plan.wholeRequestFailure = kinds[index] == .simpleFIN ? simpleFINResponse?.wholeRequestFailure : nil
            plan.wholeRequestRoute = simpleFINResponse?.route ?? .server
            inputs[account.id] = (account, prepared[position], accountHadLiveTransactions[index])
            plans.append(plan)
        }
        guard plans.allSatisfy({ opening.bankSync.generationByAccount[$0.link.accountID] == $0.generation }) else {
            throw BankSyncWorkflows.BankSyncStoreError.staleGeneration
        }
        var run = BankSyncDownloadRun(plans: plans, simpleFINFailure: simpleFINFailure, omittedSimpleFIN: omittedSimpleFIN)
        guard plans.count > 1 else { return run }
        run.destinations = transferDestinations(plans, payees: payees)
        // Reuse the provider answers and projected rows, never the first match snapshot.
        run.reconcile = { [weak store, inputs] previous in
            let id = previous.link.accountID
            guard let store, store.session === opening, opening.bankSync.generationByAccount[id] == previous.generation,
                  let (account, input, hadTransactions) = inputs[id] else {
                throw BankSyncWorkflows.BankSyncStoreError.staleGeneration
            }
            try Task.checkCancellation()
            var fresh = try await store.bankSyncPlans.makeBankSyncPlan(
                account: account, link: previous.link, generation: previous.generation, prepared: input,
                remote: remoteByID[account.remoteAccountID], payeeNames: payeeNames, categoryNames: categoryNames,
                accountHadLiveTransactions: hadTransactions, initial: previous, database: database
            )
            guard store.session === opening, opening.bankSync.generationByAccount[id] == previous.generation else {
                throw BankSyncWorkflows.BankSyncStoreError.staleGeneration
            }
            fresh.wholeRequestFailure = previous.wholeRequestFailure
            fresh.wholeRequestRoute = previous.wholeRequestRoute
            return fresh
        }
        return run
    }

    private func transferDestinations(_ plans: [BankSyncReview.AccountPlan], payees: [ActualPayee]) -> [String: Set<String>] {
        var accounts: [String: String] = [:]
        for payee in payees {
            if let id = payee.id, let destination = payee.transferAccount { accounts[id] = destination }
        }
        var edges: [String: Set<String>] = [:]
        for plan in plans where plan.problems.isEmpty {
            func include(_ payee: String?) {
                guard let payee, let destination = accounts[payee] else { return }
                edges[plan.link.accountID, default: []].insert(destination)
            }
            for row in plan.inserts {
                if !row.isSplit { include(row.payeeID) }
                for child in row.splits {
                    switch child.payeeID {
                    case .omitted: include(row.payeeID)
                    case .value(let payee): include(payee)
                    }
                }
            }
            let existing = Dictionary(uniqueKeysWithValues: plan.reviewedRows.map { ($0.id, $0) })
            for update in plan.updates {
                if let row = existing[update.existingID], !row.isTransfer, !row.isParent, row.payeeID != update.payeeID {
                    include(update.payeeID)
                }
            }
        }
        return edges
    }

    /// Provider failures are shared status, but local setup and cancellation
    /// are not. Keep the original provider error if best-effort status recording fails.
    private func recordBankSyncFailure(
        _ error: Error,
        links: [BankSyncLinkIdentity],
        generations: [String: UUID],
        opening: BudgetSession
    ) async {
        guard !error.isCancellation, !Task.isCancelled,
              error is ActualAPIError || error is SimpleFINBridgeError else { return }
        let status: ActualBankSyncDurableStatus
        switch error {
        case ActualAPIError.invalidURL, ActualAPIError.localNetworkDenied,
             ActualAPIError.redirectRefused, ActualAPIError.unsupportedAuthenticationMethod,
             SimpleFINBridgeError.invalidAccessURL, SimpleFINBridgeError.insecureURL:
            return
        case ActualAPIError.transport(.timedOut), SimpleFINBridgeError.unreachable(.timedOut):
            status = .timedOut
        default:
            status = .failed
        }
        for link in links {
            await store.bankSync.recordSyncStatus(
                status,
                link: link,
                generation: generations[link.accountID],
                opening: opening
            )
        }
    }

    private func makeBankSyncPlan(
        account: BankSyncLinkSQL.BankSyncLinkedAccount,
        link: BankSyncLinkIdentity,
        generation: UUID,
        prepared: BankSyncDownloadPreparation.Prepared,
        remote: SimpleFINRemoteAccount?,
        payeeNames: [String: String],
        categoryNames: [String: String],
        accountHadLiveTransactions: Bool,
        initial: BankSyncReview.AccountPlan? = nil,
        database: BudgetDatabase
    ) async throws -> BankSyncReview.AccountPlan {
        let importsRows = prepared.importTransactions || !accountHadLiveTransactions
        let candidates = importsRows ? prepared.candidates : []
        let candidateDayIDs = candidates.map(\.dayID)
        let outcome = try await ImportReconcileSteps.reconcileProjectedImport(
            database: database,
            accountID: account.id,
            accountIsOffBudget: account.offbudget,
            importedIDs: Set(candidates.compactMap(\.financialID)),
            projected: importsRows ? prepared.projectedCandidates : [],
            options: .bankSync
        )
        let existing = outcome.existing
        let reconciliation = outcome.plan

        let inserts = reconciliation.inserts
        try requireZeroOpeningSupported(from: initial, by: reconciliation)
        let balanceDisposition = BankSyncBalancePlanning.disposition(
            download: prepared.download,
            fallbackRemote: remote
        )
        // The first investment sync uses the balance only to derive the opening entry.
        let preserveBalance = !prepared.importTransactions && (!accountHadLiveTransactions || balanceDisposition == .clear)
        let openingBalance: BankSyncReconciliation.OpeningBalance?
        if prepared.problems.isEmpty,
           case .set(let currentBalance) = balanceDisposition {
            // A downloaded credit may now match a leg created earlier in this run.
            let firstInserts = initial?.inserts ?? inserts
            let keepsZero = try await keepsZeroOpening(for: firstInserts, in: reconciliation, database: database)
            openingBalance = BankSyncReconciliation.openingBalance(
                currentBalanceMinorUnits: currentBalance,
                inserts: firstInserts,
                earliestDayID: candidateDayIDs.min(),
                accountHadLiveTransactions: accountHadLiveTransactions,
                keepsZero: keepsZero
            )
        } else {
            openingBalance = nil
        }

        let updates = outcome.matchedUpdates
        let matchDetails = BankSyncMatchReview.details(
            updates: updates,
            existing: existing,
            payeeNames: payeeNames,
            categoryNames: categoryNames
        )
        guard matchDetails.count == updates.count,
              matchDetails.allSatisfy({ !$0.changes.isEmpty }) else {
            throw LocalFirstError.invalidLocalWrite("missing bank sync match review detail")
        }

        // A zero opening stands for its rows, so the commit also re-checks the ones that need no update.
        var reviewedRows = outcome.reviewedRows
        if openingBalance?.amountMinorUnits == 0 {
            let reviewed = Set(reviewedRows.map(\.id))
            let unchanged = Set(reconciliation.entries.compactMap { entry in
                if case .unchanged(let id) = entry { return id }
                return nil
            })
            reviewedRows += existing.filter { unchanged.contains($0.id) && !reviewed.contains($0.id) }
        }

        return BankSyncReview.AccountPlan(
            link: link,
            durableStatus: prepared.download.durableStatus,
            inserts: inserts,
            updates: updates,
            matchDetails: matchDetails,
            unchangedCount: reconciliation.entries.reduce(0) { count, entry in
                switch entry {
                case .unchanged, .skippedDeleted: return count + 1
                case .insert, .update: return count
                }
            },
            problems: prepared.problems,
            openingBalance: openingBalance,
            balanceDisposition: preserveBalance ? .preserve : balanceDisposition,
            generation: generation,
            reviewedRows: reviewedRows,
            insertSources: insertSources(in: reconciliation),
            skippedUnsupportedRule: prepared.skippedUnsupportedRule
        )
    }

    /// A zero opening worked out from the first match holds only while its new rows stay the account's new
    /// rows. One may since match a row added meanwhile, such as a transfer leg of this run. A row that
    /// became new, or losing only some of them, changes the opening, so the account needs a new download.
    private func requireZeroOpeningSupported(
        from initial: BankSyncReview.AccountPlan?, by plan: BankSyncReconciliation.Plan
    ) throws {
        guard let initial, initial.openingBalance?.amountMinorUnits == 0 else { return }
        let first = Set(initial.insertSources)
        let landed = Set(zip(plan.entries, plan.sources).compactMap { entry, source -> Int? in
            if case .skippedDeleted = entry { return nil }
            return source
        })
        guard first.isSuperset(of: insertSources(in: plan)),
              first.isSubset(of: landed) || first.isDisjoint(with: landed) else {
            throw BankSyncWorkflows.BankSyncStoreError.staleGeneration
        }
    }

    private func insertSources(in plan: BankSyncReconciliation.Plan) -> [Int] {
        zip(plan.entries, plan.sources).compactMap { entry, source -> Int? in
            if case .insert = entry { return source }
            return nil
        }
    }

    /// Whether a first sync writes its Starting Balance at zero: it adds rows, all of them dated after
    /// today, and the budget can mark the row for the next sync to find. A download that only resends
    /// deleted rows or matches entered ones opens nothing. Nor does one whose new row another device
    /// deleted before this account saves.
    private func keepsZeroOpening(
        for firstInserts: [BankSyncReconciliation.Candidate],
        in plan: BankSyncReconciliation.Plan,
        database: BudgetDatabase
    ) async throws -> Bool {
        let today = BankSyncAmounts.todayDayID()
        guard !firstInserts.isEmpty, firstInserts.allSatisfy({ $0.dayID > today }) else { return false }
        let deletedIDs = Set(plan.entries.compactMap { entry in
            if case .skippedDeleted(let id) = entry { return id }
            return nil
        })
        guard !firstInserts.contains(where: { $0.financialID.map(deletedIDs.contains) ?? false }) else { return false }
        return try await BankSyncLinkSQL.marksOpeningBalance(in: database)
    }

    private func resolvedDownload(
        for remoteAccountID: String,
        response: SimpleFINTransactionsResponse
    ) -> BankSyncAccountDownload {
        if response.hasWholeRequestError {
            return BankSyncAccountDownload(
                transactions: [],
                startingBalance: nil,
                errorType: response.errorType,
                errorCode: response.errorCode
            )
        }
        return response.downloads[remoteAccountID] ?? BankSyncAccountDownload(
            transactions: [],
            startingBalance: nil,
            errorType: "ACCOUNT_MISSING",
            errorCode: "ACCOUNT_MISSING"
        )
    }

    /// Calendar-based read window around downloaded days. The reconciler owns
    /// the exact ±7-day check; this query bound ensures it receives eligible
    /// rows across month/year boundaries and leap days.
    static func monthWidenedWindow(
        candidateDayIDs: [String]
    ) -> ClosedRange<Int> {
        guard let firstID = candidateDayIDs.min(),
              let lastID = candidateDayIDs.max(),
              let first = BankSyncAmounts.date(fromDayID: firstID, timeZone: ActualDateOnly.utc),
              let last = BankSyncAmounts.date(fromDayID: lastID, timeZone: ActualDateOnly.utc) else {
            return 0...99_999_999
        }
        let calendar = Calendar.actualScheduleGregorian
        guard let lowerDate = calendar.date(byAdding: .day, value: -7, to: first),
              let upperDate = calendar.date(byAdding: .day, value: 7, to: last),
              let lower = Int(BankSyncAmounts.dayID(fromUnixSeconds: Int64(lowerDate.timeIntervalSince1970))),
              let upper = Int(BankSyncAmounts.dayID(fromUnixSeconds: Int64(upperDate.timeIntervalSince1970))) else {
            return 0...99_999_999
        }
        return lower...upper
    }
}
