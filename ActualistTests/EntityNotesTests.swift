import Foundation
import GRDB
import SwiftUI
import Testing
@testable import Actualist

struct ActualNoteValueTests {
    @Test func targetIDsMatchActualConventionsAndRejectEmptyIdentity() throws {
        #expect(try #require(ActualNoteTarget.category(id: "cat-1", title: "Groceries")).noteID == "cat-1")
        #expect(try #require(ActualNoteTarget.categoryGroup(id: "group-1", title: "Everyday")).noteID == "group-1")
        #expect(try #require(ActualNoteTarget.account(id: "acct-1", title: "Checking")).noteID == "account-acct-1")
        #expect(try #require(ActualNoteTarget.budgetMonth(month: "2026-07", title: "Jul 2026")).noteID == "budget-2026-07")
        #expect(ActualNoteTarget.category(id: "  ", title: "Missing") == nil)
        #expect(ActualNoteTarget.account(id: "", title: "Missing") == nil)
    }

    @Test func reservedDirectivesAreHiddenAndPreservedInOriginalOrder() {
        let body = ActualNoteBody(storedNote: "Visible one\n  #Template 100\nVisible two\n#goal 500\n#CLEANUP")

        #expect(body.userBody == "Visible one\nVisible two")
        #expect(body.displayText == "Visible one\nVisible two")
        #expect(body.hasUserNote)
        #expect(body.reservedLines == ["  #Template 100", "#goal 500", "#CLEANUP"])
        #expect(
            body.persistedNote(userBody: "Updated")
                == "Updated\n  #Template 100\n#goal 500\n#CLEANUP"
        )
        // An internal line stays before its unchanged following line, else after its preceding one.
        #expect(
            body.persistedNote(userBody: "Visible one\nBetween\nVisible two")
                == "Visible one\nBetween\n  #Template 100\nVisible two\n#goal 500\n#CLEANUP"
        )
        #expect(
            body.persistedNote(userBody: "New\nVisible one\nChanged")
                == "New\nVisible one\n  #Template 100\nChanged\n#goal 500\n#CLEANUP"
        )
        // A later line whose neighbours are gone never moves ahead of an earlier one.
        #expect(
            ActualNoteBody(storedNote: "A\n#goal 1\nB\nC\n#cleanup\nD")
                .persistedNote(userBody: "w\nx\ny\nz\nB") == "w\nx\ny\nz\n#goal 1\n#cleanup\nB"
        )
        let terminated = ActualNoteBody(storedNote: "Rent\n#template 100\n")
        #expect(terminated.persistedNote(userBody: "Rent due\n") == "Rent due\n#template 100\n")
        #expect(terminated.persistedNote(userBody: "Rent\nMore") == "Rent\nMore\n#template 100")
    }

    @Test func markdownPresentationRendersOnlyTheUserFacingBody() throws {
        let body = ActualNoteBody(
            storedNote: "Remember **coupons** and [store policy](https://example.com).\n#template 250"
        )
        let presentation = try #require(ActualNotePresentation(userBody: body.displayText))

        #expect(presentation.plainText == "Remember coupons and store policy.")
        #expect(!presentation.plainText.contains("template"))
        #expect(presentation.runs.contains { $0.isStrong })
        #expect(ActualNotePresentation(userBody: " \n\t ") == nil)
    }

    @Test func markdownPresentationKeepsLineBreaksAndInlineEmphasis() throws {
        let presentation = try #require(
            ActualNotePresentation(userBody: "Keep **left**\nover *right*")
        )

        #expect(presentation.plainText == "Keep left\nover right")
        #expect(presentation.runs.contains { $0.isStrong })
        #expect(presentation.runs.contains { $0.isEmphasis })
    }

    @Test func markdownPresentationDoesNotAttachTappableLinksOrImages() throws {
        let presentation = try #require(
            ActualNotePresentation(
                userBody: "See [policy](https://example.com), ![photo](https://example.com/a.png), <https://example.com/docs>, and https://example.com/plain."
            )
        )

        #expect(
            presentation.plainText
                == "See policy, photo, https://example.com/docs, and https://example.com/plain."
        )
        #expect(
            ActualNotePresentation.displayMarkdownSource(
                from: "Read [the guide](https://example.com)"
            ) == "Read the guide"
        )
    }

    @Test func markdownPresentationAppliesBoldFontForStrongEmphasis() throws {
        let presentation = try #require(
            ActualNotePresentation(userBody: "Keep **left** over *right*")
        )
        #expect(presentation.runs.contains { $0.isStrong && $0.text.contains("left") })
        #expect(presentation.runs.contains { $0.isEmphasis && $0.text.contains("right") })
    }

    @Test func proseMentionsRemainVisibleAndBlankProseIsStoredAsTyped() {
        let prose = ActualNoteBody(storedNote: "Use the template from last year")
        #expect(prose.userBody == "Use the template from last year")
        #expect(prose.reservedLines.isEmpty)

        let reserved = ActualNoteBody(storedNote: "#template 250\n#goal 500")
        #expect(!reserved.hasUserNote)
        #expect(reserved.persistedNote(userBody: "") == "#template 250\n#goal 500")
        #expect(reserved.persistedNote(userBody: "  ") == "  \n#template 250\n#goal 500")
    }
}

@MainActor
struct EntityNotesViewModelTests {
    @Test(arguments: CancellationTestCase.allCases)
    func cancellationLeavesNotesSafeToReloadOrRetry(_ kind: CancellationTestCase) async throws {
        let target = try #require(ActualNoteTarget.category(id: "cat", title: "Category"))
        let repository = FakeEntityNotesRepository(note: ActualNoteBody(storedNote: "Original"))
        repository.error = kind.error
        let model = EntityNotesViewModel(target: target, budgetID: "budget", isPrivacyModeEnabled: false)
        await model.load(repository: repository)
        #expect(model.phase == .idle)
        #expect(!model.canSave)
        #expect(model.errorMessage == nil)
        repository.error = nil
        await model.load(repository: repository)
        #expect(model.text == "Original")
        #expect(await model.save(repository: repository))
        #expect(repository.savedBodies.isEmpty)
        model.text = "Draft"
        repository.error = kind.error
        #expect(await model.save(repository: repository) == false)
        #expect(model.phase == .editing(errorMessage: nil))
        #expect(model.text == "Draft")
        #expect(repository.savedBodies.isEmpty)
    }

    @Test func failedLoadRefusesSavingAndRetryLoadsTheStoredNote() async throws {
        let target = try #require(ActualNoteTarget.category(id: "cat", title: "Category"))
        let repository = FakeEntityNotesRepository(note: ActualNoteBody(storedNote: "Original"))
        repository.error = URLError(.notConnectedToInternet)
        let model = EntityNotesViewModel(target: target, budgetID: "budget", isPrivacyModeEnabled: false)

        await model.load(repository: repository)
        #expect(model.phase == .loadFailed(message: URLError(.notConnectedToInternet).userFacingMessage))
        #expect(model.errorMessage != nil)
        #expect(!model.canSave)
        model.text = "Typed over an unseen note"
        #expect(await model.save(repository: repository) == false)
        #expect(repository.savedBodies.isEmpty)

        repository.error = nil
        await model.load(repository: repository)
        #expect(model.phase == .editing(errorMessage: nil))
        #expect(model.text == "Original")
        #expect(model.canSave)
        #expect(await model.save(repository: repository))
        #expect(repository.savedBodies.isEmpty)
    }

    @Test func privacyModeNeverLoadsOrSavesNoteText() async throws {
        let target = try #require(ActualNoteTarget.category(id: "cat-1", title: "Groceries"))
        let repository = FakeEntityNotesRepository(note: ActualNoteBody(storedNote: "Secret"))
        let viewModel = EntityNotesViewModel(
            target: target,
            budgetID: "budget-1",
            isPrivacyModeEnabled: true
        )

        await viewModel.load(repository: repository)
        let saved = await viewModel.save(repository: repository)

        #expect(viewModel.phase == .privacy)
        #expect(viewModel.title == "Notes")
        #expect(viewModel.text.isEmpty)
        #expect(!saved)
        #expect(repository.loadCount == 0)
        #expect(repository.savedBodies.isEmpty)
    }

    @Test func categoryDetailsLoadsTheTrimmedUserFacingBody() async {
        let repository = FakeEntityNotesRepository(
            note: ActualNoteBody(storedNote: "  Remember coupons  \n#template 250")
        )
        let viewModel = CategoryMonthDetailsViewModel(details: Self.categoryDetails)

        await viewModel.loadCategoryNote(
            budgetID: "budget-1",
            isPrivacyModeEnabled: false,
            repository: repository
        )

        #expect(
            viewModel.categoryNotePresentation.map(\.plainText)
                == "Remember coupons"
        )
        #expect(repository.loadCount == 1)
    }

    @Test func categoryDetailsPrivacyModeInvalidatesAStaleNoteLoad() async {
        let repository = FakeEntityNotesRepository(note: ActualNoteBody(storedNote: "Secret"))
        repository.suspendLoad = true
        let viewModel = CategoryMonthDetailsViewModel(details: Self.categoryDetails)

        let load = Task {
            await viewModel.loadCategoryNote(
                budgetID: "budget-1",
                isPrivacyModeEnabled: false,
                repository: repository
            )
        }
        await repository.waitForLoadSuspension()
        await viewModel.loadCategoryNote(
            budgetID: "budget-1",
            isPrivacyModeEnabled: true,
            repository: repository
        )
        repository.finishLoad()
        await load.value

        #expect(viewModel.categoryNotePresentation == nil)
        #expect(repository.loadCount == 1)
    }

    @Test func cancelInvalidatesAStaleLoadResult() async throws {
        let target = try #require(ActualNoteTarget.category(id: "cat-1", title: "Groceries"))
        let repository = FakeEntityNotesRepository(note: ActualNoteBody(storedNote: "Remote"))
        repository.suspendLoad = true
        let viewModel = EntityNotesViewModel(
            target: target,
            budgetID: "budget-1",
            isPrivacyModeEnabled: false
        )

        let task = Task { await viewModel.load(repository: repository) }
        await repository.waitForLoadSuspension()
        viewModel.cancel()
        repository.finishLoad()
        await task.value

        #expect(viewModel.phase == .idle)
        #expect(viewModel.text.isEmpty)
    }

    private static let categoryDetails = CategoryMonthDetails(
        category: BudgetMonthCategory(
            id: "groceries",
            name: "Groceries",
            isIncome: false,
            hidden: false,
            groupID: "essentials",
            budgeted: 50_000,
            spent: -12_000,
            balance: 38_000,
            carryover: false,
            hasUserNote: true
        ),
        month: "2026-08"
    )
}

@MainActor
private final class FakeEntityNotesRepository: EntityNotesRepositoryProtocol {
    let note: ActualNoteBody
    var loadCount = 0
    var savedBodies: [String] = []
    var error: Error?
    var suspendLoad = false
    var resumeLoad: CheckedContinuation<Void, Never>?
    private let loadSuspended = TestLatch()

    init(note: ActualNoteBody) {
        self.note = note
    }

    func entityNote(target: ActualNoteTarget, budgetID: String) async throws -> ActualNoteBody {
        if let error { throw error }
        loadCount += 1
        if suspendLoad {
            await withCheckedContinuation { continuation in
                resumeLoad = continuation
                loadSuspended.trip()
            }
        }
        return note
    }

    func setEntityNoteAndRefresh(
        target: ActualNoteTarget,
        userBody: String,
        budgetID: String
    ) async throws {
        if let error { throw error }
        savedBodies.append(userBody)
    }

    func finishLoad() {
        resumeLoad?.resume()
        resumeLoad = nil
    }

    func waitForLoadSuspension() async {
        await loadSuspended.wait()
    }
}

extension LocalFirstActualStoreTests {
    @Test func entityNoteFlagsAndWritesUseTheNotesDataset() async throws {
        let bundle = try await makeOpenedWritableStoreBundle(additionalFixtureSQL: """
            CREATE TABLE notes (id TEXT PRIMARY KEY, note TEXT);
            INSERT INTO notes VALUES ('groceries', 'Remember coupons\n#template 250');
            INSERT INTO notes VALUES ('utilities', '#goal 500');
            INSERT INTO notes VALUES ('group', 'Core monthly costs');
            INSERT INTO notes VALUES ('account-checking', 'Primary spending account');
            INSERT INTO notes VALUES ('budget-2026-07', 'July focus');
            """)
        let store = bundle.store
        let categoryTarget = try #require(
            ActualNoteTarget.category(id: "groceries", title: "Groceries")
        )

        let loaded = try await store.budgetMonth(budgetID: "group-1", selectedMonth: "2026-07")
        let group = try #require(loaded.month.categoryGroups.first { $0.id == "group" })
        let groceries = try #require(group.categories.first { $0.id == "groceries" })
        let utilities = try #require(group.categories.first { $0.id == "utilities" })
        #expect(loaded.month.hasUserNote)
        #expect(group.hasUserNote)
        #expect(groceries.hasUserNote)
        #expect(!utilities.hasUserNote)
        // Account note flags live in the account cache, which the launch path
        // reads after the first Budget frame rather than during the open.
        try await store.accounts.refreshAccountsWithBalances(budgetID: "group-1")
        #expect(store.accounts.accountDisplays(budgetID: "group-1").first { $0.id == "checking" }?.hasUserNote == true)

        let body = try await store.entityNotes.entityNote(target: categoryTarget, budgetID: "group-1")
        #expect(body.userBody == "Remember coupons")
        #expect(body.reservedLines == ["#template 250"])

        try await store.entityNotes.setEntityNoteAndRefresh(
            target: categoryTarget,
            userBody: "Updated note",
            budgetID: "group-1"
        )

        let databaseURL = try bundle.fileManager.databaseURL(fileID: "file-1")
        let queue = try DatabaseQueue(path: databaseURL.path)
        let storedNote = try await queue.read { db in
            try String.fetchOne(db, sql: "SELECT note FROM notes WHERE id = 'groceries'")
        }
        #expect(storedNote == "Updated note\n#template 250")

        let noteMessages = try storedCRDTMessages(at: databaseURL).filter { $0.dataset == "notes" }
        #expect(noteMessages.count == 1)
        #expect(noteMessages[0].row == "groceries")
        #expect(noteMessages[0].column == "note")
        #expect(noteMessages[0].serializedValue == "S:Updated note\n#template 250")

        try await store.entityNotes.setEntityNoteAndRefresh(
            target: categoryTarget,
            userBody: "",
            budgetID: "group-1"
        )
        let refreshedCategory = store.cachedBudgetMonth(budgetID: "group-1")?.month
            .categoryGroups.flatMap(\.categories)
            .first { $0.id == "groceries" }
        #expect(refreshedCategory?.hasUserNote == false)
        let preservedDirective = try await store.entityNotes.entityNote(
            target: categoryTarget,
            budgetID: "group-1"
        )
        #expect(preservedDirective.persistedNote(userBody: "") == "#template 250")
    }

    @Test func inboundNotesMessagesApplyThroughTheGenericSyncPath() async throws {
        let bundle = try await makeOpenedWritableStoreBundle(additionalFixtureSQL: """
            CREATE TABLE notes (id TEXT PRIMARY KEY, note TEXT);
            """)
        let database = try #require(bundle.store.database)
        let message = ActualSyncDecodedMessage(
            timestamp: "2026-07-25T12:00:00.000Z-0000-remote",
            dataset: "notes",
            row: "groceries",
            column: "note",
            serializedValue: "S:Added in Actual web"
        )

        #expect(try await database.applyRemoteSyncMessages([message]) == 1)
        let target = try #require(ActualNoteTarget.category(id: "groceries", title: "Groceries"))
        let note = try await bundle.store.entityNotes.entityNote(target: target, budgetID: "group-1")
        #expect(note.userBody == "Added in Actual web")
    }

    @Test func savingKeepsTemplateLinesSyncedAfterTheNoteWasLoaded() async throws {
        let bundle = try await makeOpenedWritableStoreBundle(additionalFixtureSQL: """
            CREATE TABLE notes (id TEXT PRIMARY KEY, note TEXT);
            INSERT INTO notes VALUES ('groceries', 'Rent\n#template 100');
            """)
        let notes = bundle.store.entityNotes
        let database = try #require(bundle.store.database)
        let target = try #require(ActualNoteTarget.category(id: "groceries", title: "Groceries"))
        #expect(try await notes.entityNote(target: target, budgetID: "group-1").userBody == "Rent")

        let synced = ActualSyncDecodedMessage(
            timestamp: "2026-07-25T12:00:00.000Z-0000-remote",
            dataset: "notes",
            row: "groceries",
            column: "note",
            serializedValue: "S:#template 200\nRent\n#cleanup source"
        )
        #expect(try await database.applyRemoteSyncMessages([synced]) == 1)
        try await notes.setEntityNoteAndRefresh(target: target, userBody: "Rent due", budgetID: "group-1")
        try await notes.setEntityNoteAndRefresh(target: target, userBody: "", budgetID: "group-1")

        let written = try storedCRDTMessages(at: bundle.fileManager.databaseURL(fileID: "file-1"))
            .map(\.serializedValue)
        #expect(written == [
            synced.serializedValue,
            "S:#template 200\nRent due\n#cleanup source",
            "S:#template 200\n#cleanup source",
        ])
    }

    @Test func missingNotesTableReadsEmptyAndFailsClosedOnWrite() async throws {
        let bundle = try await makeOpenedWritableStoreBundle()
        let target = try #require(ActualNoteTarget.account(id: "checking", title: "Checking"))

        let body = try await bundle.store.entityNotes.entityNote(target: target, budgetID: "group-1")
        #expect(!body.hasUserNote)
        #expect(body.reservedLines.isEmpty)
        await #expect(throws: LocalFirstError.self) {
            try await bundle.store.entityNotes.setEntityNoteAndRefresh(
                target: target,
                userBody: "Should fail",
                budgetID: "group-1"
            )
        }
        let databaseURL = try bundle.fileManager.databaseURL(fileID: "file-1")
        let tables = try sqliteTables(at: databaseURL)
        #expect(!tables.contains("notes"))
    }
}
