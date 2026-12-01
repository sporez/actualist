import Foundation
import Testing
@testable import Actualist

/// Budget picker Create/Import coverage: the offer decision (successful
/// discovery with or without budgets vs list failure/cancellation vs demo mode),
/// the create-input interpretation, and the create workflow's handoff to the
/// existing selection path. The coordinator's store and selection steps are
/// injected fakes; no server is contacted and no budget files are written.
@MainActor
struct EmptyBudgetPickerCoordinatorTests {
    // MARK: - Fixtures

    private func makeAppState() -> AppState {
        let defaults = UserDefaults(
            suiteName: "ActualistTests.EmptyBudgetPicker.\(UUID().uuidString)"
        )!
        return AppState(
            settingsStore: AppSettingsStore(defaults: defaults),
            keychain: KeychainStore(
                service: "com.sporez.actualist.tests",
                account: UUID().uuidString,
                backend: FakeKeychainBackend()
            )
        )
    }

    private func makeBudget(
        fileID: String,
        groupID: String? = nil
    ) -> ActualBudget {
        ActualBudget(
            budgetID: fileID,
            cloudFileId: fileID,
            groupId: groupID,
            name: "Budget \(fileID)",
            state: nil
        )
    }

    private final class SelectionRecorder {
        var budgets: [ActualBudget] = []
        var inputs: [EmptyBudgetCreateInput] = []
        var importedArchiveURLs: [URL] = []
    }

    // MARK: - Zero-budget account to offer

    @Test func zeroBudgetLoginRoutesToPickerAndOffersCreateAndImport() async throws {
        let defaults = try #require(UserDefaults(suiteName: "ActualistTests.EmptyLogin.\(UUID().uuidString)"))
        let settingsStore = AppSettingsStore(defaults: defaults)
        // A leftover selection from a budget deleted on the server.
        settingsStore.save(
            AppSettings(
                localFirstServerURLString: "https://sync.example",
                selectedBudgetID: "stale-group",
                selectedBudgetName: "Deleted Budget",
                selectedLocalFirstFileID: "stale-file",
                selectedLocalFirstGroupID: "stale-group"
            )
        )
        let keychain = KeychainStore(
            service: "com.sporez.actualist.tests",
            account: UUID().uuidString,
            backend: FakeKeychainBackend()
        )
        let transport = StubConnectionTransport(files: [], token: "empty-token")
        let rootURL = FileManager.default.temporaryDirectory
            .appending(path: "ActualistEmptyLogin-\(UUID().uuidString)", directoryHint: .isDirectory)
        let store = LocalFirstActualStore(
            keychain: keychain,
            fileManager: BudgetFileManager(applicationSupportURL: rootURL),
            connectionTransportFactory: { _ in transport }
        )
        let appState = AppState(settingsStore: settingsStore, keychain: keychain, localFirstStore: store)

        let connected = await appState.saveLocalFirstConnection(
            serverURLString: "https://sync.example",
            password: "password"
        )

        #expect(connected)
        #expect(appState.lastErrorMessage == nil)
        #expect(appState.setupPhase == .selectingBudget)
        #expect(appState.budgets.isEmpty)
        #expect(appState.settings.selectedBudgetID == nil)
        #expect(try keychain.readActualSyncToken() == "empty-token")

        // The picker's own discovery then records success for the empty list.
        try await appState.loadBudgets()
        let coordinator = EmptyBudgetPickerCoordinator()
        #expect(coordinator.offer(using: appState) == .hidden(.discoveryIncomplete))
        coordinator.recordDiscovery(succeeded: true)
        #expect(coordinator.offer(using: appState) == .offered)
        #expect(appState.setupPhase == .selectingBudget)
    }

    // MARK: - Offer decision (empty vs failure vs populated vs demo)

    @Test func successfulZeroBudgetDiscoveryOffersEmptyBudgetActions() {
        let offer = EmptyBudgetPickerOffer.decide(
            discoverySucceeded: true,
            isDemoMode: false,
            budgetCount: 0
        )
        #expect(offer == .offered)
    }

    @Test func listFailureNeverCountsAsEmptyServer() {
        let offer = EmptyBudgetPickerOffer.decide(
            discoverySucceeded: false,
            isDemoMode: false,
            budgetCount: 0
        )
        #expect(offer == .hidden(.discoveryIncomplete))
    }

    @Test(arguments: [1, 4])
    func populatedPickerStillOffersCreateAndImport(budgetCount: Int) {
        let offer = EmptyBudgetPickerOffer.decide(
            discoverySucceeded: true,
            isDemoMode: false,
            budgetCount: budgetCount
        )
        #expect(offer == .offered)
    }

    @Test func listedBudgetsOfferWithoutARecordedDiscovery() {
        // Onboarding skips its own load when AppState already discovered
        // budgets; a non-empty list proves discovery succeeded.
        let offer = EmptyBudgetPickerOffer.decide(
            discoverySucceeded: false,
            isDemoMode: false,
            budgetCount: 2
        )
        #expect(offer == .offered)
    }

    @Test func demoModeNeverOffersEvenWithListedBudgets() {
        let offer = EmptyBudgetPickerOffer.decide(
            discoverySucceeded: true,
            isDemoMode: true,
            budgetCount: 1
        )
        #expect(offer == .hidden(.demoMode))
    }

    @Test func demoModeNeverOffersEvenAfterSuccessfulEmptyDiscovery() {
        let offer = EmptyBudgetPickerOffer.decide(
            discoverySucceeded: true,
            isDemoMode: true,
            budgetCount: 0
        )
        #expect(offer == .hidden(.demoMode))
    }

    @Test func offerCombinesDiscoveryOutcomeWithLiveSessionState() {
        let appState = makeAppState()
        let coordinator = EmptyBudgetPickerCoordinator()

        // No discovery attempt yet: nothing is offered.
        #expect(coordinator.offer(using: appState) == .hidden(.discoveryIncomplete))

        coordinator.recordDiscovery(succeeded: false)
        #expect(coordinator.offer(using: appState) == .hidden(.discoveryIncomplete))

        coordinator.recordDiscovery(succeeded: true)
        #expect(coordinator.offer(using: appState) == .offered)

        // Demo mode is never an empty server.
        appState.settings.selectedLocalFirstFileID = DemoBudget.fileID
        #expect(coordinator.offer(using: appState) == .hidden(.demoMode))
    }

    @Test func offerStaysWhenDiscoveryReturnsBudgets() {
        let appState = makeAppState()
        let coordinator = EmptyBudgetPickerCoordinator()
        appState.budgets = [makeBudget(fileID: "file-one")]

        // Budgets discovered elsewhere (AppState) offer before any host load.
        #expect(coordinator.offer(using: appState) == .offered)

        // A later failed refresh keeps the known list, so the offer stays.
        coordinator.recordDiscovery(succeeded: false)
        #expect(coordinator.offer(using: appState) == .offered)
    }

    // MARK: - Create input interpretation

    @Test func createInputKeepsRequestedEncryptionAndRefusesEmptyPassword() {
        let encrypted = EmptyBudgetCreateInput.make(
            budgetName: "  Fresh Budget  ",
            encryptionWanted: true,
            encryptionPassword: "  secret  "
        )
        #expect(encrypted.budgetName == "  Fresh Budget  ")
        #expect(encrypted.encryptionPassword == "secret")
        #expect(encrypted.isSubmittable)

        // Encryption requested with no password is not submittable; it must
        // never silently downgrade to a plaintext budget.
        let emptyPassword = EmptyBudgetCreateInput.make(
            budgetName: "Fresh Budget",
            encryptionWanted: true,
            encryptionPassword: "   "
        )
        #expect(emptyPassword.encryptionPassword?.isEmpty == true)
        #expect(!emptyPassword.isSubmittable)

        let plaintext = EmptyBudgetCreateInput.make(
            budgetName: "Fresh Budget",
            encryptionWanted: false,
            encryptionPassword: "ignored"
        )
        #expect(plaintext.encryptionPassword == nil)
        #expect(plaintext.isSubmittable)

        #expect(!EmptyBudgetCreateInput.make(
            budgetName: "   ",
            encryptionWanted: false,
            encryptionPassword: ""
        ).isSubmittable)
    }

    // MARK: - Create workflow handoff

    @Test func createSuccessHandsCompletedIdentityToSelection() async throws {
        let appState = makeAppState()
        let recorder = SelectionRecorder()
        let coordinator = EmptyBudgetPickerCoordinator(workflows: .init(
            createNewBudget: { _, input in
                recorder.inputs.append(input)
                return NewBudgetCreation(
                    fileID: "file-new",
                    groupID: "group-new",
                    budgetName: "Fresh Budget",
                    encryptionKeyID: nil
                )
            },
            selectBudget: { appState, budget in
                recorder.budgets.append(budget)
                appState.settings.selectedBudgetID = budget.syncID
                return .opened
            }
        ))

        let input = EmptyBudgetCreateInput.make(
            budgetName: "Fresh Budget",
            encryptionWanted: false,
            encryptionPassword: ""
        )
        await coordinator.createBudget(input, using: appState)

        #expect(recorder.inputs == [input])
        #expect(recorder.budgets.count == 1)
        let identity = try #require(recorder.budgets.first)
        #expect(identity.localFirstFileID == "file-new")
        #expect(identity.groupId == "group-new")
        #expect(identity.name == "Fresh Budget")
        #expect(appState.settings.selectedBudgetID == identity.syncID)
        #expect(coordinator.phase == .idle)
    }

    @Test func createFailureDoesNotCallSelection() async {
        let appState = makeAppState()
        let recorder = SelectionRecorder()
        let coordinator = EmptyBudgetPickerCoordinator(workflows: .init(
            createNewBudget: { _, _ in
                throw NewBudgetError.invalidBudgetName
            },
            selectBudget: { _, budget in
                recorder.budgets.append(budget)
                return .opened
            }
        ))

        await coordinator.createBudget(
            EmptyBudgetCreateInput.make(
                budgetName: "Fresh Budget",
                encryptionWanted: false,
                encryptionPassword: ""
            ),
            using: appState
        )

        #expect(recorder.budgets.isEmpty)
        #expect(appState.settings.selectedBudgetID == nil)
        #expect(
            coordinator.phase
                == .failed(message: NewBudgetError.invalidBudgetName.localizedDescription)
        )
    }

    @Test func refusedCreateShowsTheCreateFallback() async {
        let appState = makeAppState()
        let recorder = SelectionRecorder()
        let coordinator = EmptyBudgetPickerCoordinator(workflows: .init(
            createNewBudget: { _, _ in
                throw LocalFirstError.invalidLocalWrite("internal detail")
            },
            selectBudget: { _, budget in
                recorder.budgets.append(budget)
                return .opened
            }
        ))

        await coordinator.createBudget(
            EmptyBudgetCreateInput.make(
                budgetName: "Fresh Budget",
                encryptionWanted: false,
                encryptionPassword: ""
            ),
            using: appState
        )

        #expect(recorder.budgets.isEmpty)
        #expect(coordinator.phase == .failed(message: "The new budget could not be created. Try again."))
    }

    @Test func selectionFailureAfterConfirmedCreateSurfacesCoordinatorFailure() async {
        let appState = makeAppState()
        let coordinator = EmptyBudgetPickerCoordinator(workflows: .init(
            createNewBudget: { _, _ in
                NewBudgetCreation(
                    fileID: "file-new",
                    groupID: nil,
                    budgetName: "Fresh Budget",
                    encryptionKeyID: nil
                )
            },
            selectBudget: { appState, _ in
                appState.lastErrorMessage = "Open failed"
                return .failed(message: "Open failed")
            }
        ))

        await coordinator.createBudget(
            EmptyBudgetCreateInput.make(
                budgetName: "Fresh Budget",
                encryptionWanted: false,
                encryptionPassword: ""
            ),
            using: appState
        )

        #expect(appState.settings.selectedBudgetID == nil)
        #expect(coordinator.phase == .failed(message: "Open failed"))
    }

    @Test func failedOpenOfAnAlreadySelectedBudgetIsAFailure() async {
        let appState = makeAppState()
        let coordinator = EmptyBudgetPickerCoordinator(workflows: .init(
            createNewBudget: { _, _ in
                NewBudgetCreation(
                    fileID: "file-new",
                    groupID: "group-new",
                    budgetName: "Fresh Budget",
                    encryptionKeyID: nil
                )
            },
            selectBudget: { appState, budget in
                // The selection already names this budget; only the outcome says the open failed.
                appState.settings.selectedBudgetID = budget.syncID
                return .failed(message: "Open failed")
            }
        ))

        await coordinator.createBudget(
            EmptyBudgetCreateInput.make(
                budgetName: "Fresh Budget",
                encryptionWanted: false,
                encryptionPassword: ""
            ),
            using: appState
        )

        #expect(coordinator.phase == .failed(message: "Open failed"))
    }

    // MARK: - Import workflow handoff

    @Test func importSuccessHandsMintedIdentityToSelection() async throws {
        let appState = makeAppState()
        let recorder = SelectionRecorder()
        let coordinator = EmptyBudgetPickerCoordinator(workflows: .init(
            createNewBudget: { _, _ in
                NewBudgetCreation(
                    fileID: "file-unused",
                    groupID: nil,
                    budgetName: "Unused",
                    encryptionKeyID: nil
                )
            },
            importPortableBudget: { _, archiveURL in
                recorder.importedArchiveURLs.append(archiveURL)
                return NewBudgetCreation(
                    fileID: "file-imported",
                    groupID: "group-imported",
                    budgetName: "Imported Budget",
                    encryptionKeyID: nil
                )
            },
            selectBudget: { appState, budget in
                recorder.budgets.append(budget)
                appState.settings.selectedBudgetID = budget.syncID
                return .opened
            }
        ))

        let archiveURL = FileManager.default.temporaryDirectory
            .appending(path: "import-coordinator-\(UUID().uuidString).zip")
        await coordinator.importBudget(at: archiveURL, using: appState)

        #expect(recorder.importedArchiveURLs == [archiveURL])
        #expect(recorder.budgets.count == 1)
        let identity = try #require(recorder.budgets.first)
        #expect(identity.localFirstFileID == "file-imported")
        #expect(identity.groupId == "group-imported")
        #expect(identity.name == "Imported Budget")
        #expect(appState.settings.selectedBudgetID == identity.syncID)
        #expect(coordinator.phase == .idle)
    }

    @Test func importFailureSurfacesPhaseAndDoesNotSelect() async {
        let appState = makeAppState()
        let recorder = SelectionRecorder()
        let coordinator = EmptyBudgetPickerCoordinator(workflows: .init(
            createNewBudget: { _, _ in
                NewBudgetCreation(
                    fileID: "file-unused",
                    groupID: nil,
                    budgetName: "Unused",
                    encryptionKeyID: nil
                )
            },
            importPortableBudget: { _, _ in
                throw PortableImportFailure()
            },
            selectBudget: { _, budget in
                recorder.budgets.append(budget)
                return .opened
            }
        ))

        await coordinator.importBudget(
            at: URL(fileURLWithPath: "/nonexistent/portable.zip"),
            using: appState
        )

        #expect(recorder.budgets.isEmpty)
        #expect(recorder.importedArchiveURLs.isEmpty)
        #expect(appState.settings.selectedBudgetID == nil)
        #expect(coordinator.phase == .failed(message: "Import failed"))
    }

    @Test func refusedImportShowsTheImportFallback() async {
        let appState = makeAppState()
        let recorder = SelectionRecorder()
        let coordinator = EmptyBudgetPickerCoordinator(workflows: .init(
            createNewBudget: { _, _ in
                NewBudgetCreation(
                    fileID: "file-unused",
                    groupID: nil,
                    budgetName: "Unused",
                    encryptionKeyID: nil
                )
            },
            importPortableBudget: { _, _ in
                throw LocalFirstError.invalidLocalWrite("internal detail")
            },
            selectBudget: { _, budget in
                recorder.budgets.append(budget)
                return .opened
            }
        ))

        await coordinator.importBudget(
            at: URL(fileURLWithPath: "/nonexistent/portable.zip"),
            using: appState
        )

        #expect(recorder.budgets.isEmpty)
        #expect(coordinator.phase == .failed(message: "The budget could not be imported. Try again."))
    }

    @Test func createEntryHoldsWhileImportIsRunning() async {
        let appState = makeAppState()
        let recorder = SelectionRecorder()
        let importStarted = TestLatch()
        let releaseImport = TestLatch()
        let coordinator = EmptyBudgetPickerCoordinator(workflows: .init(
            createNewBudget: { _, _ in
                NewBudgetCreation(
                    fileID: "file-new",
                    groupID: nil,
                    budgetName: "Fresh Budget",
                    encryptionKeyID: nil
                )
            },
            importPortableBudget: { _, _ in
                importStarted.trip()
                await releaseImport.wait()
                return NewBudgetCreation(
                    fileID: "file-imported",
                    groupID: nil,
                    budgetName: "Imported Budget",
                    encryptionKeyID: nil
                )
            },
            selectBudget: { appState, budget in
                recorder.budgets.append(budget)
                appState.settings.selectedBudgetID = budget.syncID
                return .opened
            }
        ))

        let runningImport = Task {
            await coordinator.importBudget(
                at: URL(fileURLWithPath: "/nonexistent/portable.zip"),
                using: appState
            )
        }
        await importStarted.wait()

        // While the import runs, the create entry point returns immediately
        // without starting a second workflow or touching the selection.
        await coordinator.createBudget(
            EmptyBudgetCreateInput.make(
                budgetName: "Fresh Budget",
                encryptionWanted: false,
                encryptionPassword: ""
            ),
            using: appState
        )
        #expect(recorder.budgets.isEmpty)
        #expect(coordinator.phase == .importing)

        releaseImport.trip()
        await runningImport.value

        #expect(recorder.budgets.count == 1)
        #expect(recorder.budgets.first?.localFirstFileID == "file-imported")
        #expect(coordinator.phase == .idle)
    }
}

/// A deterministic import failure with a stable user-facing message.
private struct PortableImportFailure: LocalizedError {
    var errorDescription: String? { "Import failed" }
}
