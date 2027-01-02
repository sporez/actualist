import Foundation
import GRDB
import Observation
import Testing
@testable import Actualist

@Suite("Saved transaction filters")
@MainActor
struct TransactionSavedFilterCoordinatorTests {
    @Test func cancelledLoadCannotPublishLateFilters() async {
        let gate = SavedFilterTestGate()
        let filter = SavedTransactionFilter.project(
            id: "late", name: "Late", rawConditionsJSON: #"[{"field":"account","op":"is","value":"a"}]"#,
            conditionsOperation: "and", tombstone: false
        )
        let repository = SavedFilterRepositoryFake(
            result: .available([filter]), gate: gate
        )
        var revision: UInt64 = 0
        let coordinator = SavedTransactionFiltersCoordinator(
            mutationContext: SavedTransactionFilterMutationContext(budgetID: "budget", generation: 0),
            repository: repository,
            conditions: [],
            join: .and,
            currentRevisions: { (revision, revision) },
            onApply: { _ in }
        )

        #expect(coordinator.isLoading)
        let load = Task { await coordinator.load() }
        guard await gate.waitForEntry() else {
            load.cancel()
            gate.release()
            await load.value
            Issue.record("The saved-filter load did not reach its bounded gate")
            return
        }
        revision += 1
        let newerGate = SavedFilterTestGate()
        repository.gate = newerGate
        let newer = Task { await coordinator.load() }
        #expect(await newerGate.waitForEntry())
        gate.release()
        await load.value
        #expect(coordinator.isLoading)
        #expect(coordinator.filters.isEmpty)

        newerGate.release()
        await newer.value
        #expect(!coordinator.isLoading)
        #expect(coordinator.filters == [filter])

        revision += 1
        let lastGate = SavedFilterTestGate()
        repository.gate = lastGate
        repository.result = .available([])
        let cancelled = Task { await coordinator.load() }
        #expect(await lastGate.waitForEntry())
        coordinator.cancel()
        lastGate.release()
        await cancelled.value
        #expect(coordinator.filters == [filter])
        #expect(!coordinator.isLoading)
    }

    @Test func closingBudgetClearsSavedFilterCacheForThatSession() async throws {
        let storeTests = LocalFirstActualStoreTests()
        let bundle = try await storeTests.makeOpenedWritableStoreBundle(additionalFixtureSQL: Self.filterSchema)
        let store = bundle.store
        let reader = store.savedFilters
        let id = bundle.budget.syncID
        let first = try #require(store.session)
        #expect(first.savedFilters.result == nil)
        let read: @MainActor @Sendable () async throws -> SavedTransactionFilterReadResult = {
            try await reader.refreshSavedTransactionFilters(budgetID: id)
        }
        let initial = try await storeTests.parkedRead(.savedFilters, on: store, read: read) {
            // A newer, cancelled attempt must leave the parked success eligible.
            store.seams.readPublicationHook = { site in
                if site == .savedFilters { withUnsafeCurrentTask { $0?.cancel() } }
            }
            let newer = Task { try await read() }
            await #expect(throws: CancellationError.self) { try await newer.value }
        }
        guard case .available(let filters) = try initial.get(),
              case .available(let cached) = first.savedFilters.result else {
            Issue.record("Expected a supported list after the newer read failed")
            return
        }
        #expect(filters.isEmpty && cached.isEmpty)

        let retired = try await storeTests.parkedRead(.savedFilters, on: store, read: read) {
            store.closeOpenBudget()
            #expect(store.session == nil)
            try #require(try await store.openCachedBudget(bundle.budget))
            #expect(reader === store.savedFilters)
            #expect(store.session?.savedFilters.result == nil)
            _ = try await read()
        }
        #expect(throws: CancellationError.self) { try retired.get() }
        let overtaken = try await storeTests.parkedRead(.savedFilters, on: store, read: read) {
            _ = try await reader.createSavedTransactionFilter(
                context: .init(budgetID: id, generation: store.budgetSessionGeneration), draft: Self.draft
            )
        }
        #expect(throws: CancellationError.self) { try overtaken.get() }
        guard case .available(let saved) = store.session?.savedFilters.result else {
            Issue.record("Expected the reopened list to retain the save")
            return
        }
        let filter = try #require(saved.first)
        let changed = TestLatch()
        withObservationTracking {
            #expect(reader.cachedSavedTransactionFilter(id: filter.id, budgetID: id)?.name == "Accounts")
        } onChange: { changed.trip() }
        store.closeOpenBudget()
        #expect(changed.isOpen)
        #expect(reader.cachedSavedTransactionFilter(id: filter.id, budgetID: id) == nil)
    }

    @Test func closingBeforeQueuedSavedFilterWritePreventsOldDatabaseCommit() async throws {
        let storeTests = LocalFirstActualStoreTests()
        let bundle = try await storeTests.makeOpenedWritableStoreBundle(additionalFixtureSQL: Self.filterSchema)
        let database = try #require(bundle.store.database)
        let databaseURL = try bundle.fileManager.databaseURL(fileID: "file-1")
        let context = SavedTransactionFilterMutationContext(
            budgetID: "group-1", generation: bundle.store.budgetSessionGeneration
        )
        let outboxBefore = try await database.pendingLocalSyncMessageCount()
        let messagesBefore = try storeTests.storedCRDTMessages(at: databaseURL).count
        let gate = SavedFilterTestGate()
        bundle.store.seams.savedFilterBeforeCommitHook = { await gate.pause() }
        defer { bundle.store.seams.savedFilterBeforeCommitHook = nil }
        let pending = Task {
            try await bundle.store.savedFilters.createSavedTransactionFilter(
                context: context,
                draft: Self.draft
            )
        }
        guard await gate.waitForEntry() else {
            pending.cancel()
            gate.release()
            _ = try? await pending.value
            Issue.record("The queued saved-filter write did not reach its bounded gate")
            return
        }
        bundle.store.closeOpenBudget()
        gate.release()
        await #expect(throws: CancellationError.self) { _ = try await pending.value }

        #expect(try storeTests.storedCRDTMessages(at: databaseURL).count == messagesBefore)
        #expect(try tableCount("transaction_filters", at: databaseURL) == 0)
        #expect(try await database.pendingLocalSyncMessageCount() == outboxBefore)
    }

    @Test func committedWriteSurvivesCallerCancellationAndRefreshesActiveSession() async throws {
        let storeTests = LocalFirstActualStoreTests()
        let bundle = try await storeTests.makeOpenedWritableStoreBundle(additionalFixtureSQL: Self.filterSchema)
        let context = SavedTransactionFilterMutationContext(
            budgetID: "group-1", generation: bundle.store.budgetSessionGeneration
        )
        let gate = SavedFilterTestGate()
        bundle.store.seams.savedFilterAfterCommitHook = { await gate.pause() }
        defer { bundle.store.seams.savedFilterAfterCommitHook = nil }
        let pending = Task {
            try await bundle.store.savedFilters.createSavedTransactionFilter(
                context: context,
                draft: Self.draft
            )
        }
        guard await gate.waitForEntry() else {
            pending.cancel()
            gate.release()
            _ = try? await pending.value
            Issue.record("The committed saved-filter write did not reach its bounded gate")
            return
        }
        pending.cancel()
        gate.release()
        let result = try await pending.value

        #expect(result.changed)
        #expect(result.appliedMessageCount == 4)
        #expect(!result.refreshPending)
        #expect(result.sessionCurrent)
        #expect(result.filters?.contains(where: { $0.name == "Accounts" }) == true)
    }

    @Test func committedWriteAfterSessionCloseReturnsReceiptWithoutPublishingOldCache() async throws {
        let storeTests = LocalFirstActualStoreTests()
        let bundle = try await storeTests.makeOpenedWritableStoreBundle(additionalFixtureSQL: Self.filterSchema)
        let database = try #require(bundle.store.database)
        let databaseURL = try bundle.fileManager.databaseURL(fileID: "file-1")
        let context = SavedTransactionFilterMutationContext(
            budgetID: "group-1", generation: bundle.store.budgetSessionGeneration
        )
        let outboxBefore = try await database.pendingLocalSyncMessageCount()
        let messagesBefore = try storeTests.storedCRDTMessages(at: databaseURL).count
        let gate = SavedFilterTestGate()
        bundle.store.seams.savedFilterAfterCommitHook = { await gate.pause() }
        defer { bundle.store.seams.savedFilterAfterCommitHook = nil }
        let pending = Task {
            try await bundle.store.savedFilters.createSavedTransactionFilter(
                context: context,
                draft: Self.draft
            )
        }
        guard await gate.waitForEntry() else {
            pending.cancel()
            gate.release()
            _ = try? await pending.value
            Issue.record("The committed saved-filter write did not reach its bounded gate")
            return
        }
        bundle.store.closeOpenBudget()
        do {
            try #require(try await bundle.store.openCachedBudget(bundle.budget))
        } catch {
            gate.release()
            _ = await pending.result
            throw error
        }
        gate.release()
        let result = try await pending.value

        #expect(result.changed)
        #expect(result.appliedMessageCount == 4)
        #expect(result.refreshPending)
        #expect(!result.sessionCurrent)
        #expect(result.filters == nil)
        #expect(bundle.store.session?.savedFilters.result == nil)
        #expect(try storeTests.storedCRDTMessages(at: databaseURL).count == messagesBefore + 4)
        #expect(try await database.pendingLocalSyncMessageCount() == outboxBefore + 4)
    }

    @Test func retainedCoordinatorCannotMutateReopenedSameBudgetSession() async throws {
        let support = LocalFirstActualStoreTests()
        let bundle = try await support.makeOpenedWritableStoreBundle(additionalFixtureSQL: """
            CREATE TABLE transaction_filters (
                id TEXT PRIMARY KEY, name TEXT, conditions TEXT, conditions_op TEXT, tombstone INTEGER
            );
            INSERT INTO transaction_filters VALUES (
                'existing', 'Existing', '[{"field":"account","op":"is","value":"checking","type":"id"}]', 'and', 0
            );
            """)
        let databaseURL = try bundle.fileManager.databaseURL(fileID: "file-1")
        let originalSession = SavedTransactionFilterMutationContext(
            budgetID: "group-1", generation: bundle.store.budgetSessionGeneration
        )
        let coordinator = SavedTransactionFiltersCoordinator(
            mutationContext: originalSession,
            repository: bundle.store.savedFilters,
            conditions: [TransactionQueryCondition.account(.equals("checking"))],
            join: .and,
            onApply: { _ in }
        )
        await coordinator.load()
        #expect(coordinator.filters.map(\.id) == ["existing"])

        bundle.store.closeOpenBudget()
        _ = try await bundle.store.openCachedBudget(bundle.budget)
        #expect(bundle.store.budgetSessionGeneration != originalSession.generation)
        let reopenedBytes = try Data(contentsOf: databaseURL)
        let database = try #require(bundle.store.database)
        let rowsBefore = try support.storedCRDTMessages(at: databaseURL).count
        let outboxBefore = try await database.pendingLocalSyncMessageCount()

        coordinator.nameDraft = "Created from retired session"
        await coordinator.saveCurrentConditions()
        let retained = try #require(coordinator.filters.first)
        coordinator.beginRename(retained)
        coordinator.renameDraft = "Renamed from retired session"
        await coordinator.confirmRename(retained)
        await coordinator.confirmDelete(retained)

        #expect(coordinator.errorMessage == nil)
        #expect(!coordinator.isSaving)
        #expect(try Data(contentsOf: databaseURL) == reopenedBytes)
        #expect(try support.storedCRDTMessages(at: databaseURL).count == rowsBefore)
        #expect(try await database.pendingLocalSyncMessageCount() == outboxBefore)
        #expect(try savedFilterRow("existing", at: databaseURL).name == "Existing")
        #expect(try savedFilterRow("existing", at: databaseURL).tombstone == 0)
    }

    @Test func capturedCurrentContextCanCreateRenameAndDelete() async throws {
        let bundle = try await LocalFirstActualStoreTests().makeOpenedWritableStoreBundle(
            additionalFixtureSQL: Self.filterSchema
        )
        var shown: [SavedTransactionFilter] = []
        let coordinator = SavedTransactionFiltersCoordinator(
            mutationContext: SavedTransactionFilterMutationContext(
                budgetID: "group-1", generation: bundle.store.budgetSessionGeneration
            ),
            repository: bundle.store.savedFilters,
            conditions: [TransactionQueryCondition.account(.equals("checking"))],
            join: .and,
            onActiveFilterSaved: { shown.append($0) },
            onApply: { _ in }
        )

        coordinator.nameDraft = "Current session"
        await coordinator.saveCurrentConditions()
        let created = try #require(coordinator.filters.first)
        #expect(created.name == "Current session")
        // SwiftUI clears the presented filter as a dialog closes, before its button's task runs.
        coordinator.beginRename(created)
        coordinator.renameDraft = "Renamed"
        coordinator.cancelRename()
        await coordinator.confirmRename(created)
        let renamed = try #require(coordinator.filters.first)
        #expect(renamed.name == "Renamed")
        #expect(coordinator.nameDraft.isEmpty)

        coordinator.beginEdit(renamed)
        let edit = try #require(coordinator.filterBeingEdited)
        edit.workflow.drafts[3].identifier.toggle("market")
        edit.workflow.conditionsJoin = .or
        #expect(await coordinator.confirmEdit(edit))
        let edited = try #require(coordinator.filters.first)
        #expect(edited.id == created.id)
        #expect(edited.queryConditions == [.account(.equals("checking")), .payee(.oneOf(["market"]))])
        #expect(edited.queryJoin == .or)
        // The list follows the filter it shows: first as created, then as edited.
        #expect(shown.map(\.id) == [created.id, created.id])
        #expect(shown.last?.queryConditions == edited.queryConditions)
        // Actual reads a saved payee condition only under its public name.
        #expect(edited.conditions?.map(\.field) == ["account", "payee"])

        coordinator.requestDelete(edited)
        coordinator.cancelDelete()
        await coordinator.confirmDelete(edited)
        #expect(coordinator.filters.isEmpty)
        #expect(bundle.store.savedFilters.cachedSavedTransactionFilter(id: edited.id, budgetID: "group-1") == nil)
        #expect(coordinator.errorMessage == nil)
    }

    @Test func aSyncRepairsAPayeeFieldFromAnEarlierVersion() async throws {
        let transport = RecordingSyncTransport()
        let bundle = try await LocalFirstActualStoreTests().makeOpenedWritableStoreBundle(
            syncTransportFactory: { _ in transport },
            additionalFixtureSQL: Self.filterSchema + """
                INSERT INTO transaction_filters VALUES
                    ('old', 'Old', '[{"field":"description","op":"is","value":"p","type":"id"}]', 'and', 0);
                """
        )
        try bundle.keychain.saveActualSyncToken("token")

        try await bundle.store.refresh(budgetID: "group-1", serverURLString: "https://sync.example")

        guard case .available(let filters) = bundle.store.session?.savedFilters.result else {
            Issue.record("Expected the repaired filters to be published")
            return
        }
        #expect(filters.first?.conditions?.map(\.field) == ["payee"])
    }

    /// An edit opened before the repair still holds the payee under its old name.
    @Test func anEditOpenedBeforeTheRepairDoesNotUndoIt() async throws {
        let bundle = try await LocalFirstActualStoreTests().makeOpenedWritableStoreBundle(
            additionalFixtureSQL: Self.filterSchema + """
                INSERT INTO transaction_filters VALUES
                    ('old', 'Old', '[{"value":"a/b","op":"is","field":"account"},{"type":"id","field":"description","op":"oneOf","value":["p"]}]', 'and', 0);
                """
        )
        let store = bundle.store
        let database = try #require(store.database)
        let sheet = SavedTransactionFiltersCoordinator(
            mutationContext: .init(budgetID: "group-1", generation: store.budgetSessionGeneration),
            repository: store.savedFilters, conditions: [], join: .and, onApply: { _ in }
        )
        await sheet.load()
        sheet.beginEdit(try #require(sheet.filters.first))
        let edit = try #require(sheet.filterBeingEdited)
        await store.savedFilters.repairPayeeFieldsAfterSync(
            budgetID: "group-1", database: database, generation: store.budgetSessionGeneration
        )
        #expect(try await database.pendingLocalSyncMessageCount() == 1)

        edit.workflow.drafts[4].identifier.toggle("food")
        #expect(await sheet.confirmEdit(edit))

        // The untouched conditions keep every other detail, a missing type included.
        let saved = try #require(sheet.filters.first)
        #expect(saved.rawConditionsJSON == #"[{"field":"account","op":"is","value":"a/b"},{"field":"payee","op":"oneOf","type":"id","value":["p"]},{"field":"category","op":"oneOf","type":"id","value":["food"]}]"#)
        #expect(try await database.pendingLocalSyncMessageCount() == 3)
        var builder = LocalFirstSyncMessageBuilder()
        #expect(try await SavedFilterSQL.repairPayeeFields(builder: &builder, in: database) == nil)
        #expect(await sheet.confirmEdit(edit))
        #expect(try await database.pendingLocalSyncMessageCount() == 3)
    }

    /// A copy starts from its row, not from what the list shows, and is saved only with other conditions.
    /// The check for a new filter finds only the first of these three.
    @Test(arguments: [
        #"[{"field":"amount","op":"lt","type":"number","value":-10000}]"#,
        #"[{"field":"category","kept":1,"op":"oneOf","type":"id","value":["groceries","dining"]}]"#,
        #"[{"field":"amount","op":"isbetween","type":"number","value":{"num1":500,"num2":100}},{"field":"account","op":"oneOf","value":["b","a"]}]"#,
    ])
    func aDuplicateIsSavedOnlyOnceItsConditionsDiffer(_ stored: String) async throws {
        let bundle = try await LocalFirstActualStoreTests().makeOpenedWritableStoreBundle(
            additionalFixtureSQL: Self.filterSchema + "INSERT INTO transaction_filters VALUES ('row', 'Row', '\(stored)', 'and', 0);"
        )
        let store = bundle.store
        let database = try #require(store.database)
        var shown = TransactionFilterSelection()
        shown.apply(TransactionFilterDraft(conditions: SavedFilterCondition.made([.payee(.equals("unsaved"))])))
        let before = shown
        let defaults = RecordingDefaultFilterStore()
        let sheet = SavedTransactionFiltersCoordinator(
            mutationContext: .init(budgetID: "group-1", generation: store.budgetSessionGeneration),
            repository: store.savedFilters, filters: { shown }, defaultFilterStore: defaults,
            onSaved: { shown.replace(with: .saved($0)) }, onApply: { _ in }
        )
        await sheet.load()
        let row = try #require(sheet.filters.first)
        let conditions = try #require(row.filterConditions)
        let refusal = "These conditions are already saved as “Row”. Change a condition to save a new filter."

        sheet.beginDuplicate(row)
        let edit = try #require(sheet.filterBeingEdited)
        #expect(edit.workflow.validatedConditions() == conditions && edit.workflow.conditionsJoin == .and)
        sheet.duplicateName = "Copy"
        #expect(await !sheet.confirmDuplicate(edit))
        #expect(edit.workflow.validationMessage == refusal)
        // Changed and put back, then entered again from nothing.
        edit.workflow.drafts[3].identifier.toggle("p")
        edit.workflow.drafts[3].identifier.toggle("p")
        if conditions.count == 1 { edit.workflow.conditionsJoin = .or }
        #expect(await !sheet.confirmDuplicate(edit))
        #expect(edit.workflow.validationMessage == refusal)
        let entered = edit.workflow.drafts
        edit.workflow.resetDraft()
        for index in entered.indices {
            edit.workflow.drafts[index].amount = entered[index].amount
            edit.workflow.drafts[index].identifier = entered[index].identifier
        }
        #expect(await !sheet.confirmDuplicate(edit))
        #expect(edit.workflow.validationMessage == refusal && sheet.filterBeingEdited != nil)
        sheet.endEdit()

        sheet.beginDuplicate(row)
        let changed = try #require(sheet.filterBeingEdited)
        #expect(sheet.duplicateName.isEmpty)
        if conditions.count == 1 {
            changed.workflow.drafts[3].identifier.toggle("p")
        } else {
            changed.workflow.conditionsJoin = .or
        }
        for (name, message) in [("", "Enter a name for this saved filter."), ("Row", "There is already a saved filter named Row.")] {
            sheet.duplicateName = name
            #expect(await !sheet.confirmDuplicate(changed))
            #expect(changed.workflow.validationMessage == message)
        }
        #expect(try await database.pendingLocalSyncMessageCount() == 0)
        sheet.duplicateName = "Copy"
        #expect(await sheet.confirmDuplicate(changed))

        let copy = try #require(sheet.filters.first { $0.id != row.id })
        #expect(sheet.filters.count == 2 && copy.name == "Copy")
        #expect(copy.filterConditions?.map(\.stored).starts(with: conditions.map(\.stored)) == true)
        #expect(copy.queryJoin == (conditions.count == 1 ? .and : .or))
        #expect(copy.filterConditions?.count == (conditions.count == 1 ? 2 : conditions.count))
        let original = try #require(sheet.filters.first { $0.id == row.id })
        #expect(original.rawConditionsJSON == stored && original.name == "Row" && original.queryJoin == .and)
        #expect(shown == before && defaults.writes.isEmpty)
        // One new row: its name, conditions, join and live mark.
        #expect(try await database.pendingLocalSyncMessageCount() == 4)
    }

    enum Save: CaseIterable, Sendable { case update, edit, create, duplicate }

    /// Committed, though the filters could not be read again: the copy the sheet still has is the old one.
    @Test(arguments: Save.allCases)
    func aSaveWhoseRefreshFailedLeavesTheListAsItIs(_ save: Save) async throws {
        let repository = SavedFilterRepositoryFake(result: .available([Self.existingFilter]), gate: SavedFilterTestGate())
        repository.gate.release()
        repository.mutationResult = SavedTransactionFilterMutationResult(
            filters: nil, changed: true, appliedMessageCount: 2, refreshPending: true, sessionCurrent: true,
            filterID: save == .create || save == .duplicate ? "new" : Self.existingFilter.id
        )
        var shown = TransactionFilterSelection()
        shown.replace(with: .saved(Self.existingFilter))
        if save != .edit {
            shown.apply(TransactionFilterDraft(conditions: shown.conditions + SavedFilterCondition.made([.payee(.equals("p"))])))
        }
        let before = shown
        let defaults = RecordingDefaultFilterStore()
        let sheet = SavedTransactionFiltersCoordinator(
            mutationContext: .init(budgetID: "budget", generation: 0), repository: repository,
            filters: { shown }, defaultFilterStore: defaults,
            onSaved: { shown.replace(with: .saved($0)) }, onApply: { _ in }
        )
        await sheet.load()

        switch save {
        case .update: await sheet.updateActiveFilter()
        case .edit:
            sheet.beginEdit(Self.existingFilter)
            let edit = try #require(sheet.filterBeingEdited)
            edit.workflow.drafts[3].identifier.toggle("p")
            #expect(await sheet.confirmEdit(edit))
        case .duplicate:
            sheet.beginDuplicate(Self.existingFilter)
            let edit = try #require(sheet.filterBeingEdited)
            edit.workflow.drafts[3].identifier.toggle("p")
            #expect(await sheet.confirmDuplicate(edit))
        case .create:
            sheet.nameDraft = "New"
            sheet.setsCreatedFilterAsDefault = true
            await sheet.saveCurrentConditions()
        }

        #expect(shown == before && defaults.writes.isEmpty)
        #expect(repository.writes == 1 && sheet.errorMessage == nil && sheet.mutationFeedback == 1)
        #expect(sheet.statusMessage == (save == .create
            ? "Saved. Reopen this list to set it as the default." : "Saved. Reopen this list to see the update."))
    }

    @Test func updateSavesTheListsChangedConditionsOverItsFilter() async throws {
        let bundle = try await LocalFirstActualStoreTests().makeOpenedWritableStoreBundle(
            additionalFixtureSQL: Self.filterSchema + """
                INSERT INTO transaction_filters VALUES
                    ('active', 'Active', '[{"field":"account","op":"is","value":"checking","type":"id"}]', 'and', 0);
                """
        )
        func coordinator(
            _ conditions: [TransactionQueryCondition], join: TransactionQueryJoin = .or, active: String?
        ) async -> SavedTransactionFiltersCoordinator {
            let coordinator = SavedTransactionFiltersCoordinator(
                mutationContext: SavedTransactionFilterMutationContext(
                    budgetID: "group-1", generation: bundle.store.budgetSessionGeneration
                ),
                repository: bundle.store.savedFilters,
                conditions: conditions, join: join, activeFilterID: active, onApply: { _ in }
            )
            await coordinator.load()
            return coordinator
        }
        let changed: [TransactionQueryCondition] = [.account(.equals("checking")), .payee(.equals("p"))]

        // Unchanged, emptied, and not from a saved filter: nothing to update. Only the last can be saved.
        let unchanged = await coordinator([changed[0]], join: .and, active: "active")
        #expect(unchanged.modifiedActiveFilter == nil && !unchanged.offersSaving && !unchanged.showsReplacementNotice)
        let emptied = await coordinator([], active: "active")
        #expect(emptied.modifiedActiveFilter == nil && !emptied.offersSaving)
        let custom = await coordinator(changed, active: nil)
        #expect(custom.modifiedActiveFilter == nil && custom.offersSaving && custom.showsReplacementNotice)

        let modified = await coordinator(changed, active: "active")
        #expect(modified.modifiedActiveFilter?.id == "active" && modified.offersSaving)
        await modified.updateActiveFilter()
        #expect(modified.errorMessage == nil)
        #expect(modified.modifiedActiveFilter == nil && !modified.offersSaving)
        let saved = try #require(modified.filters.first)
        #expect(modified.filters.count == 1)
        #expect(saved.name == "Active")
        #expect(saved.queryConditions == changed)
        #expect(saved.queryJoin == .or)
    }

    /// Neither alone nor with conditions, which are not saved without it either.
    @Test func uncategorizedIsNeverSaved() async {
        var filters = TransactionFilterSelection()
        for conditions in [[], SavedFilterCondition.made([.payee(.equals("p"))])] {
            filters.apply(TransactionFilterDraft(conditions: conditions, isUncategorized: true))
            // Its repository traps on a write.
            let coordinator = SavedTransactionFiltersCoordinator(
                mutationContext: SavedTransactionFilterMutationContext(budgetID: "budget", generation: 0),
                repository: SavedFilterRepositoryFake(result: .available([]), gate: SavedFilterTestGate()),
                filters: { filters }, onApply: { _ in }
            )
            coordinator.nameDraft = "Uncategorized"
            #expect(coordinator.unsavableText != nil && !coordinator.offersSaving && !coordinator.canSaveCurrentConditions)
            #expect(coordinator.currentConditionTexts.isEmpty)
            await coordinator.saveCurrentConditions()
            #expect(coordinator.nameDraft == "Uncategorized" && coordinator.mutationFeedback == 0)
        }
        filters.replace(with: .preset(.cleared))
        let quick = SavedTransactionFiltersCoordinator(
            mutationContext: SavedTransactionFilterMutationContext(budgetID: "budget", generation: 0),
            repository: SavedFilterRepositoryFake(result: .available([]), gate: SavedFilterTestGate()),
            filters: { filters }, onApply: { _ in }
        )
        #expect(quick.unsavableText == nil && quick.offersSaving && quick.currentConditionTexts.count == 2)
    }

    @Test func cancelledSaveShowsNoMessageAndKeepsTheDraft() async {
        let coordinator = failingCoordinator(CancellationError())
        coordinator.nameDraft = "Accounts"

        await coordinator.saveCurrentConditions()

        #expect(coordinator.errorMessage == nil)
        #expect(!coordinator.isSaving)
        #expect(coordinator.nameDraft == "Accounts")
        #expect(coordinator.mutationFeedback == 0)
    }

    @Test func refusedSaveShowsTheSaveFallback() async {
        let coordinator = failingCoordinator(LocalFirstError.invalidLocalWrite("internal detail"))
        coordinator.nameDraft = "Accounts"

        await coordinator.saveCurrentConditions()

        #expect(coordinator.errorMessage == "The filter was not saved. Try again.")
        #expect(!coordinator.isSaving)
        #expect(coordinator.nameDraft == "Accounts")
    }

    @Test func refusedRenameShowsTheRenameFallbackAndKeepsTheRename() async {
        let coordinator = failingCoordinator(LocalFirstError.invalidLocalWrite("internal detail"))
        coordinator.beginRename(Self.existingFilter)
        coordinator.renameDraft = "Renamed"

        await coordinator.confirmRename(Self.existingFilter)

        #expect(coordinator.errorMessage == "The filter was not renamed. Try again.")
        #expect(coordinator.filterBeingRenamed == Self.existingFilter)
        #expect(!coordinator.isSaving)
    }

    @Test func refusedDeleteShowsTheDeleteFallback() async {
        let coordinator = failingCoordinator(LocalFirstError.invalidLocalWrite("internal detail"))
        await coordinator.confirmDelete(Self.existingFilter)

        #expect(coordinator.errorMessage == "The filter was not deleted. Try again.")
        #expect(!coordinator.isSaving)
    }

    @Test func onlyASavedFilterBecomesSpendingsDefaultAndDeletingItClearsThat() async throws {
        let storeTests = LocalFirstActualStoreTests()
        let bundle = try await storeTests.makeOpenedWritableStoreBundle(additionalFixtureSQL: Self.filterSchema)
        let state = try storeTests.makeAppState(for: bundle)
        func coordinator(
            _ conditions: [TransactionQueryCondition], store: (any SpendingDefaultFilterStore)?
        ) -> SavedTransactionFiltersCoordinator {
            SavedTransactionFiltersCoordinator(
                mutationContext: SavedTransactionFilterMutationContext(
                    budgetID: "group-1", generation: bundle.store.budgetSessionGeneration
                ),
                repository: bundle.store.savedFilters,
                conditions: conditions, join: .and, defaultFilterStore: store,
                onDeleted: { DeletedSavedFilter.forget(in: TransactionFilterContext(state), list: nil) },
                onSetDefault: { state.setDefaultSpendingFilterID($0.id, budgetID: "group-1") },
                onApply: { _ in }
            )
        }

        let first = coordinator([.accountOnBudget(true)], store: state)
        #expect(first.offersDefaultFilter && !first.setsCreatedFilterAsDefault)
        first.nameDraft = "On Budget"
        await first.saveCurrentConditions()
        let onBudget = try #require(first.filters.first)
        #expect(state.defaultSpendingFilterID(budgetID: "group-1") == nil)

        // The same conditions again are refused, which must not make the older filter the default.
        first.nameDraft = "Again"
        first.setsCreatedFilterAsDefault = true
        await first.saveCurrentConditions()
        #expect(first.errorMessage != nil && first.setsCreatedFilterAsDefault)
        #expect(state.defaultSpendingFilterID(budgetID: "group-1") == nil)

        let second = coordinator([.accountOnBudget(false)], store: state)
        second.nameDraft = "Off Budget"
        second.setsCreatedFilterAsDefault = true
        await second.saveCurrentConditions()
        let offBudget = try #require(second.filters.first { $0.name == "Off Budget" })
        #expect(second.isDefault(offBudget) && !second.isDefault(onBudget))
        #expect(!second.setsCreatedFilterAsDefault)
        #expect(state.settingsStore.load().defaultSpendingFilterIDByBudgetID == ["group-1": offBudget.id])

        #expect(second.activeText(of: offBudget) == "Filtering now" && second.activeText(of: onBudget) == nil)
        second.setDefault(onBudget)
        #expect(second.isDefault(onBudget) && !second.isDefault(offBudget))
        second.removeDefault()
        #expect(state.defaultSpendingFilterID(budgetID: "group-1") == nil)

        second.setDefault(onBudget)
        await second.confirmDelete(offBudget)
        #expect(second.isDefault(onBudget))
        await second.confirmDelete(onBudget)
        #expect(state.defaultSpendingFilterID(budgetID: "group-1") == nil)

        let account = coordinator([.accountOnBudget(true)], store: nil)
        #expect(!account.offersDefaultFilter)
    }

    @Test(arguments: [CancellationError() as any Error, LocalFirstError.invalidLocalWrite("internal detail")])
    func aSaveOrDeleteThatFailsLeavesSpendingsDefault(_ error: any Error) async throws {
        let defaults = try #require(UserDefaults(suiteName: "ActualistTests.\(UUID().uuidString)"))
        let state = AppState(settingsStore: AppSettingsStore(defaults: defaults))
        state.setDefaultSpendingFilterID(Self.existingFilter.id, budgetID: "budget")
        let coordinator = failingCoordinator(error, defaultFilterStore: state)
        coordinator.nameDraft = "Accounts"
        coordinator.setsCreatedFilterAsDefault = true

        await coordinator.saveCurrentConditions()
        await coordinator.confirmDelete(Self.existingFilter)

        #expect(coordinator.setsCreatedFilterAsDefault)
        #expect(coordinator.isDefault(Self.existingFilter))
    }

    private func failingCoordinator(
        _ error: any Error, defaultFilterStore: (any SpendingDefaultFilterStore)? = nil
    ) -> SavedTransactionFiltersCoordinator {
        let repository = SavedFilterRepositoryFake(result: .available([]), gate: SavedFilterTestGate())
        repository.mutationError = error
        return SavedTransactionFiltersCoordinator(
            mutationContext: SavedTransactionFilterMutationContext(budgetID: "budget", generation: 0),
            repository: repository,
            conditions: [TransactionQueryCondition.account(.equals("checking"))],
            join: .and,
            defaultFilterStore: defaultFilterStore,
            onApply: { _ in }
        )
    }

    private static let existingFilter = SavedTransactionFilter.project(
        id: "existing", name: "Existing",
        rawConditionsJSON: #"[{"field":"account","op":"is","value":"checking","type":"id"}]"#,
        conditionsOperation: "and", tombstone: false
    )

    private static let draft = SavedTransactionFilterDraft(
        name: "Accounts",
        conditions: SavedFilterCondition.made([.account(.equals("acct-a"))]),
        join: .and
    )

    private static let filterSchema = """
        CREATE TABLE transaction_filters (
            id TEXT PRIMARY KEY, name TEXT, conditions TEXT, conditions_op TEXT, tombstone INTEGER
        );
        """

    private func tableCount(_ table: String, at url: URL) throws -> Int {
        let queue = try DatabaseQueue(path: url.path)
        return try queue.readSync { db in
            try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM \(table)") ?? 0
        }
    }

    private func savedFilterRow(_ id: String, at url: URL) throws -> (name: String?, tombstone: Int?) {
        let queue = try DatabaseQueue(path: url.path)
        return try queue.readSync { db in
            guard let row = try Row.fetchOne(
                db,
                sql: "SELECT name, tombstone FROM transaction_filters WHERE id = ?",
                arguments: [id]
            ) else { return (nil, nil) }
            return (row["name"], row["tombstone"])
        }
    }
}

@MainActor
private final class SavedFilterRepositoryFake: SavedTransactionFilterRepositoryProtocol {
    /// Thrown by every write; a write without it is unexpected.
    var mutationError: (any Error)?
    var mutationResult: SavedTransactionFilterMutationResult?
    private(set) var writes = 0
    var result: SavedTransactionFilterReadResult
    var gate: SavedFilterTestGate

    init(result: SavedTransactionFilterReadResult, gate: SavedFilterTestGate) {
        self.result = result
        self.gate = gate
    }

    func refreshSavedTransactionFilters(budgetID: String) async throws -> SavedTransactionFilterReadResult {
        await gate.pause()
        return result
    }

    func createSavedTransactionFilter(
        context: SavedTransactionFilterMutationContext,
        draft: SavedTransactionFilterDraft
    ) async throws -> SavedTransactionFilterMutationResult { try mutate() }

    func updateSavedTransactionFilter(
        context: SavedTransactionFilterMutationContext,
        update: SavedTransactionFilterUpdate
    ) async throws -> SavedTransactionFilterMutationResult { try mutate() }

    func deleteSavedTransactionFilter(
        context: SavedTransactionFilterMutationContext,
        filterID: String
    ) async throws -> SavedTransactionFilterMutationResult { try mutate() }

    private func mutate() throws -> SavedTransactionFilterMutationResult {
        writes += 1
        if let mutationError { throw mutationError }
        if let mutationResult { return mutationResult }
        fatalError("Unused in this test")
    }
}

@MainActor
private final class SavedFilterTestGate {
    private let entered = TestLatch()
    private let released = TestLatch()
    private var didEnter = false

    func pause() async {
        didEnter = true
        entered.trip()
        #expect(await released.wait(timeout: TestWait.defaultTimeout))
    }

    func waitForEntry(timeout: Duration = TestWait.defaultTimeout) async -> Bool {
        let reached = await entered.wait(timeout: timeout) { [released] in released.trip() }
        return didEnter && reached
    }

    func release() { released.trip() }
}
