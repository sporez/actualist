import Foundation
import Testing
@testable import Actualist

/// The Switch Budget menu and Settings → Change Budget share one model: which
/// budgets the menu offers, the password prompt on the host that asked, the
/// download cover with its stall watchdog and Cancel, and the month a switch
/// keeps. The open itself is an injected fake.
@MainActor
struct BudgetSwitcherModelTests {
    private func makeAppState() -> AppState {
        let defaults = UserDefaults(suiteName: "ActualistTests.BudgetSwitcher.\(UUID().uuidString)")!
        return AppState(
            settingsStore: AppSettingsStore(defaults: defaults),
            keychain: KeychainStore(
                service: "com.sporez.actualist.tests",
                account: UUID().uuidString,
                backend: FakeKeychainBackend()
            )
        )
    }

    private nonisolated static func budget(_ letter: String, name: String, group: String? = nil, file: String? = nil) -> ActualBudget {
        let fileID = file ?? "file-\(letter)"
        return ActualBudget(
            budgetID: fileID, cloudFileId: fileID, groupId: group ?? "group-\(letter)", name: name, state: nil
        )
    }

    private let household = budget("a", name: "Household")
    private let personal = budget("b", name: "Personal")

    struct ExpectedRow: Equatable, Sendable {
        let title: String
        let isCurrent: Bool
        let isEnabled: Bool
    }

    struct RowsCase: Sendable, CustomTestStringConvertible {
        let testDescription: String
        var budgets: [ActualBudget] = [budget("a", name: "Household"), budget("b", name: "Personal")]
        var isDemo = false
        var privacy = false
        var isOffline = false
        var isBusy = false
        var downloaded: Set<String> = []
        let expected: [ExpectedRow]
    }

    nonisolated static let rowsCases: [RowsCase] = [
        // A sync reset gave the open budget's server entry a new group ID; its file ID still matches.
        RowsCase(
            testDescription: "lists every budget and checks the open one by file ID",
            budgets: [budget("a", name: "Household", group: "group-a-reset"), budget("b", name: "Personal")],
            expected: [.init(title: "Household", isCurrent: true, isEnabled: true),
                       .init(title: "Personal", isCurrent: false, isEnabled: true)]
        ),
        RowsCase(testDescription: "hidden in demo mode", isDemo: true, expected: []),
        RowsCase(
            testDescription: "hidden with fewer than two budgets that have their own file ID",
            budgets: [budget("a", name: "Household"), budget("x", name: "Copy", file: "file-a"),
                      ActualBudget(budgetID: nil, cloudFileId: nil, groupId: nil, name: "Unregistered", state: nil)],
            expected: []
        ),
        RowsCase(
            testDescription: "offline, budgets not on this device are disabled",
            isOffline: true, downloaded: ["file-a"],
            expected: [.init(title: "Household", isCurrent: true, isEnabled: true),
                       .init(title: "Personal", isCurrent: false, isEnabled: false)]
        ),
        RowsCase(
            testDescription: "an open in flight disables every row",
            isBusy: true,
            expected: [.init(title: "Household", isCurrent: true, isEnabled: false),
                       .init(title: "Personal", isCurrent: false, isEnabled: false)]
        ),
        RowsCase(
            testDescription: "Sample Values shows sample names",
            privacy: true,
            expected: [.init(title: PrivacyDisplay.sampleName(for: .budget, id: "group-a"), isCurrent: true, isEnabled: true),
                       .init(title: PrivacyDisplay.sampleName(for: .budget, id: "group-b"), isCurrent: false, isEnabled: true)]
        ),
    ]

    @Test(arguments: rowsCases)
    func theMenuRows(_ rowsCase: RowsCase) {
        let rows = BudgetSwitcherModel.rows(
            budgets: rowsCase.budgets, selectedFileID: "file-a", isDemo: rowsCase.isDemo,
            privacy: rowsCase.privacy, isOffline: rowsCase.isOffline, isBusy: rowsCase.isBusy,
            isDownloaded: { rowsCase.downloaded.contains($0) }
        )

        #expect(rows.map { ExpectedRow(title: $0.title, isCurrent: $0.isCurrent, isEnabled: $0.isEnabled) } == rowsCase.expected)
    }

    @Test func collidingSampleNamesMatchAcrossPickersAndSettings() {
        let first = Self.budget("a", name: "Household", group: "group-5")
        let second = Self.budget("b", name: "Personal", group: "group-10")
        let unlisted = ActualBudget(budgetID: nil, cloudFileId: nil, groupId: "group-c", name: "Unregistered", state: nil)
        let budgets = [first, second, unlisted]
        let names = PrivacyDisplay.BudgetNames(budgets: budgets, enabled: true)
        let reversed = PrivacyDisplay.BudgetNames(budgets: Array(budgets.reversed()), enabled: true)
        let rows = BudgetSwitcherModel.rows(
            budgets: budgets, selectedFileID: second.localFirstFileID, isDemo: false,
            privacy: true, isOffline: false, isBusy: false, isDownloaded: { _ in false }
        )

        #expect(names[first] == "Sample Budget 61 (2)")
        #expect(names[second] == "Sample Budget 61 (1)")
        #expect(names[unlisted] == PrivacyDisplay.sampleName(for: .budget, id: unlisted.syncID))
        #expect(budgets.map { names[$0] } == budgets.map { reversed[$0] })
        #expect(rows.map(\.title) == [names[first], names[second]])
        #expect(rows.first(where: \.isCurrent)?.title == PrivacyDisplay.selectedBudgetName(
            name: second.name, id: "previous-sync-group", fileID: second.localFirstFileID,
            budgets: budgets, randomized: true
        ))
        #expect(PrivacyDisplay.BudgetNames(budgets: budgets, enabled: false)[second] == second.name)
    }

    @Test func pickingTheCheckedRowRequestsARefresh() async {
        let appState = makeAppState()
        appState.settings.selectedLocalFirstFileID = household.localFirstFileID
        var selections: [ActualBudget] = []
        let model = BudgetSwitcherModel(select: { _, budget, _ in
            selections.append(budget)
            return .opened
        }, isDownloaded: { _, _ in true })

        await model.switchBudget(to: household, using: appState)
        #expect(selections == [household])
        #expect(model.phase == .idle)
    }

    @Test func settingsClosesOnlyWhenTheBudgetOpens() async {
        let appState = makeAppState()
        var outcomes: [BudgetOpenOutcome] = [.opened, .failed(message: "Open failed"), .busy, .superseded]
        let model = BudgetSwitcherModel(select: { _, _, _ in outcomes.removeFirst() }, isDownloaded: { _, _ in true })

        #expect(await model.select(personal, using: appState))
        #expect(!(await model.select(personal, using: appState)))
        #expect(!(await model.select(personal, using: appState)))
        #expect(!(await model.select(personal, using: appState)))
        #expect(model.phase == .idle)
    }

    /// Only the menu downloads behind the cover, and its prompt hides meanwhile.
    @Test(arguments: [BudgetSwitcherModel.Host.budgetMenu, .settings])
    func anEncryptedBudgetAsksForItsPasswordOnTheHostThatAsked(_ host: BudgetSwitcherModel.Host) async {
        let appState = makeAppState()
        appState.settings.selectedLocalFirstFileID = "file-a"
        var outcomes: [BudgetOpenOutcome] = [.needsEncryptionPassword, .failed(message: "Wrong password"), .opened]
        var passwords: [String?] = []
        var covered: [Bool] = []
        var model: BudgetSwitcherModel!
        model = BudgetSwitcherModel(select: { _, _, password in
            passwords.append(password)
            covered.append(model.download != nil && model.prompt(for: host) == nil)
            return outcomes.removeFirst()
        }, isDownloaded: { _, _ in false })
        let otherHost: BudgetSwitcherModel.Host = host == .budgetMenu ? .settings : .budgetMenu

        model.encryptionPassword = "left over"
        if host == .budgetMenu {
            await model.switchBudget(to: personal, using: appState)
        } else {
            #expect(!(await model.select(personal, using: appState)))
        }
        #expect(model.prompt(for: host) == .init(budget: personal, host: host))
        #expect(model.prompt(for: otherHost) == nil)
        #expect(model.encryptionPassword.isEmpty)

        model.encryptionPassword = "wrong"
        #expect(!(await model.unlock(using: appState)))
        #expect(model.prompt(for: host)?.error == "Wrong password")
        #expect(model.encryptionPassword == "wrong")

        model.encryptionPassword = "right"
        #expect(await model.unlock(using: appState))
        #expect(model.phase == .idle)
        #expect(model.encryptionPassword.isEmpty)
        #expect(passwords == [nil, "wrong", "right"])
        #expect(covered == Array(repeating: host == .budgetMenu, count: 3))
    }

    /// The watchdog's stall and the cover's Cancel both cancel the switch's
    /// transition, which stays in flight until the open returns.
    @Test(arguments: [true, false])
    func aStalledOrCancelledDownloadEndsWithItsTransition(stalls: Bool) async {
        let appState = makeAppState()
        appState.settings.selectedLocalFirstFileID = "file-a"
        appState.budgets = [household, personal]
        let started = TestLatch()
        let ended = TestLatch()
        var coveredAndDisabled = false
        var model: BudgetSwitcherModel!
        model = BudgetSwitcherModel(select: { appState, budget, _ in
            await appState.budgetSessionTransitions.run(.select, budgetID: budget.syncID) {
                coveredAndDisabled = model.download?.budget == budget
                    && model.rows(using: appState).allSatisfy { !$0.isEnabled }
                started.trip()
                // An open that ends only when its transition is cancelled.
                await withTaskCancellationHandler { await ended.wait() } onCancel: { ended.trip() }
                return BudgetOpenOutcome.failed(message: nil)
            } ?? .busy
        }, openIdleTimeout: stalls ? .milliseconds(200) : .seconds(600), isDownloaded: { _, _ in false })

        let switching = Task { await model.switchBudget(to: personal, using: appState) }
        #expect(await started.wait(timeout: TestWait.defaultTimeout))
        #expect(coveredAndDisabled)
        if !stalls {
            model.cancelDownload(using: appState)
            #expect(model.download?.isCancelling == true)
            #expect(appState.budgetSessionTransitions.isTransitionInFlight)
        }
        await switching.value

        #expect(ended.isOpen)
        #expect(!appState.budgetSessionTransitions.isTransitionInFlight)
        #expect(model.phase == (stalls ? .failed(message: BudgetOpenWatchdog.stallMessage) : .idle))
    }

    struct MonthCase: Sendable, CustomTestStringConvertible {
        let testDescription: String
        let wide: Bool
        let viewed: Int
        let expected: Int
        var hasCurrent = true
        var rollback = false
    }

    /// Months are offsets from the current month. The new budget may lack today’s month.
    @Test(arguments: [
        MonthCase(testDescription: "compact keeps the month", wide: false, viewed: -1, expected: -1),
        MonthCase(testDescription: "wide keeps its first month", wide: true, viewed: 1, expected: 1),
        MonthCase(testDescription: "compact rollback", wide: false, viewed: -1, expected: -1, rollback: true),
        MonthCase(testDescription: "wide rollback", wide: true, viewed: 1, expected: 1, rollback: true),
        MonthCase(testDescription: "a month the budget lacks opens the current one", wide: false, viewed: -5, expected: 0),
        MonthCase(testDescription: "wide falls back to current", wide: true, viewed: -5, expected: 0),
        MonthCase(testDescription: "neither month available", wide: true, viewed: -5, expected: 1, hasCurrent: false),
    ])
    func aSwitchKeepsTheViewedMonth(_ monthCase: MonthCase) async {
        let current = YearMonth(date: Date()).rawValue
        func month(_ offset: Int) -> String { YearMonth.shiftedID(current, by: offset) }
        let repository = BudgetViewportTestRepository()
        for offset in [-5, -1, 0, 1] { await repository.set(BudgetViewportFixtures.loaded(month(offset))) }
        await repository.setAvailableMonths(monthCase.hasCurrent ? [month(-1), current, month(1)] : [month(-1), month(1)])
        let session = AdaptiveBudgetSession(repository: repository)
        let appState = makeAppState()
        let mode: AdaptiveRootPresentationMode = monthCase.wide ? .sidebar : .compact
        appState.settings.selectBudget(household)

        await session.update(mode: mode, budgetID: household.syncID, appState: appState).value
        if monthCase.wide {
            await session.viewport.load(budgetID: household.syncID, anchorMonth: month(monthCase.viewed))
        } else {
            await session.compactModel.selectMonth(
                month(monthCase.viewed), budgetID: household.syncID, repository: repository
            )
        }
        if monthCase.rollback {
            // The switch was cancelled after the swap. The original ID opens again.
            let previous = session.compactModel
            appState.localFirstStore.reset()
            await session.update(mode: mode, budgetID: household.syncID, appState: appState).value
            #expect(session.compactModel !== previous)
            #expect(session.compactModel.loadedBudgetID == household.syncID)
            #expect(session.compactModel.selectedMonth == month(monthCase.expected))
            if monthCase.wide { #expect(session.viewport.anchorMonth == month(monthCase.expected)) }
            return
        }
        appState.settings.selectBudget(personal)
        let outgoingWorkspace = BudgetWorkspaceActions(viewport: session.viewport)
        if monthCase.wide {
            // The old workspace can still run after the selected budget is published.
            await outgoingWorkspace.activate(budgetID: household.syncID, using: appState, monthCount: 2)
            await session.viewport.activate(budgetID: personal.syncID, monthCount: 2)
            #expect(session.viewport.budgetID == household.syncID)
            #expect(session.viewport.anchorMonth == month(monthCase.viewed))
            #expect(session.viewport.resolvedMonthCount == 1)
        }
        await session.update(mode: mode, budgetID: personal.syncID, appState: appState).value

        #expect(session.compactModel.loadedBudgetID == personal.syncID)
        #expect(session.compactModel.selectedMonth == month(monthCase.expected))
        if monthCase.wide {
            await outgoingWorkspace.activate(budgetID: household.syncID, using: appState, monthCount: 2)
            #expect(session.viewport.budgetID == personal.syncID)
            #expect(session.viewport.anchorMonth == month(monthCase.expected))
            #expect(session.viewport.resolvedMonthCount == 1)
        }
    }

    @Test func aResizeDuringASwitchKeepsTheOutgoingMonth() async {
        let current = YearMonth(date: Date()).rawValue
        let previous = YearMonth.shiftedID(current, by: -1)
        let repository = BudgetViewportTestRepository()
        await repository.set(BudgetViewportFixtures.loaded(current, budgeted: 100))
        await repository.set(BudgetViewportFixtures.loaded(previous, budgeted: 200))
        let session = AdaptiveBudgetSession(repository: repository)
        let appState = makeAppState()
        appState.settings.selectBudget(household)
        await session.update(mode: .sidebar, budgetID: household.syncID, appState: appState).value
        await session.viewport.load(budgetID: household.syncID, anchorMonth: previous)

        await repository.set(BudgetViewportFixtures.loaded(previous, budgeted: 300))
        let entered = await repository.block(previous)
        appState.settings.selectBudget(personal)
        let opening = session.update(mode: .sidebar, budgetID: personal.syncID, appState: appState)
        let readStarted = await entered.wait(timeout: TestWait.defaultTimeout)
        #expect(readStarted)
        guard readStarted else {
            opening.cancel()
            await repository.release(previous)
            await opening.value
            return
        }
        let folding = session.update(mode: .compact, budgetID: personal.syncID, appState: appState)
        await repository.release(previous)
        await opening.value
        await folding.value

        #expect(session.presentedContext == .init(
            mode: .compact, budgetID: personal.syncID, generation: appState.localFirstStore.budgetSessionGeneration
        ))
        #expect(session.compactModel.selectedMonth == previous)
        #expect(session.compactModel.budgetMonth?.totalBudgeted == 300)

        await repository.set(BudgetViewportFixtures.loaded(previous, budgeted: 400))
        let returning = await repository.block(previous)
        appState.settings.selectBudget(household)
        let compact = session.update(mode: .compact, budgetID: household.syncID, appState: appState)
        #expect(await returning.wait(timeout: TestWait.defaultTimeout))
        let widening = session.update(mode: .sidebar, budgetID: household.syncID, appState: appState)
        await repository.release(previous)
        await compact.value
        await widening.value
        #expect(session.compactModel.budgetMonth?.totalBudgeted == 400)
        #expect(session.viewport.anchorMonth == previous)
        #expect(session.viewport.snapshot(for: previous)?.month.totalBudgeted == 400)
    }
}
