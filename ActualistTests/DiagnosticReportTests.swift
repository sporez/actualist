import Foundation
import GRDB
import Security
import Testing
@testable import Actualist

@MainActor
struct DiagnosticReportTests {
    @Test func redactorRemovesKnownAndCommonSensitiveValues() {
        let redactor = DiagnosticReportRedactor(
            sensitiveValues: ["My Family Budget", "account-secret-id", "actual.private.example"]
        )

        let result = redactor.redact(
            "My Family Budget failed for account-secret-id at https://actual.private.example/sync "
                + "from 10.0.0.7 user@example.com token=topsecret "
                + "file /Users/person/Budgets/db.sqlite amount $4,294.87\nretrying"
        )

        #expect(!result.contains("My Family Budget"))
        #expect(!result.contains("account-secret-id"))
        #expect(!result.contains("actual.private.example"))
        #expect(!result.contains("10.0.0.7"))
        #expect(!result.contains("user@example.com"))
        #expect(!result.contains("topsecret"))
        #expect(!result.contains("/Users/person"))
        #expect(!result.contains("4,294.87"))
        #expect(!result.contains("\n"))
    }

    @Test func reportIncludesComprehensiveStateWithoutUserData() async throws {
        let fixture = try TestDatabaseFixtures.makeLedgerFixture(extraSQL: """
            UPDATE accounts SET id = 'private-account-id', name = 'My Checking', tombstone = 1;
            UPDATE transactions SET acct = 'private-account-id', amount = 429487;
            """)
        let database = try await TestDatabaseFixtures.openedDatabase(at: fixture)
        let state = makeAppState()
        state.setupPhase = .ready
        state.connectionStatus = .offline
        state.settings.localFirstServerURLString = "https://actual.private.example"
        state.settings.selectedBudgetID = "private-budget-id"
        state.settings.selectedBudgetName = "My Family Budget"
        state.settings.selectedLocalFirstFileID = "private-file-id"
        state.settings.selectedLocalFirstGroupID = "private-group-id"
        state.settings.backgroundTransactionRefreshEnabled = true
        state.settings.simplefinBackgroundSyncEnabled = true
        state.settings.pendingNewTransactionIDsByAccount = [
            "private-budget-id|private-account-id": ["transaction-one", "transaction-two"]
        ]
        state.settings.localFirstSyncDebug = LocalFirstSyncDebugInfo(
            totalEventCount: 12,
            recentEvents: [
                LocalFirstSyncDebugEvent(
                    id: UUID(),
                    date: Date(timeIntervalSince1970: 1_700_000_000),
                    outcome: .failed,
                    pendingBefore: 3,
                    uploadedCount: 0,
                    downloadedCount: 0,
                    pendingAfter: 3,
                    message: "My Checking failed at https://actual.private.example/sync"
                )
            ]
        )
        state.settings.backgroundRefreshDebug = BackgroundRefreshDebugInfo(
            totalWakeCount: 4,
            recentRuns: [
                BackgroundRefreshDebugRun(
                    id: UUID(),
                    wakeDate: Date(timeIntervalSince1970: 1_700_000_100),
                    completionDate: Date(timeIntervalSince1970: 1_700_000_101),
                    succeeded: false,
                    message: "My Checking failed for private-account-id",
                    diagnosticDetails: {
                        var details = BackgroundRefreshDiagnosticDetails(alertsEnabled: true)
                        details.refreshOutcome = .succeeded
                        details.serverInsertedCount = 2
                        details.notificationCandidateCount = 2
                        details.durablePendingIDCount = 2
                        details.notificationOutcome = .accepted
                        return details
                    }()
                )
            ],
            totalScheduleAttemptCount: 5,
            recentScheduleAttempts: [],
            recentPendingIDClears: [
                BackgroundPendingIDClearEvent(id: UUID(), date: Date(timeIntervalSince1970: 1_700_000_102), scope: .account, clearedCount: 2)
            ]
        )
        state.lastErrorMessage = "Could not reach actual.private.example for private-budget-id"
        state.budgets = [
            ActualBudget(
                budgetID: "private-file-id",
                cloudFileId: "private-file-id",
                groupId: "private-group-id",
                name: "My Family Budget",
                state: nil
            )
        ]
        state.selectedBudget = state.budgets[0]

        let store = state.localFirstStore
        store.installTestSession(
            database: database,
            budgetID: "private-budget-id",
            groupID: "private-group-id",
            nodeID: "private-node-id",
            localClockWallTime: "2027-10-07T12:00:00.000Z"
        )
        store.openedServerURLString = "https://actual.private.example"
        store.cachedBudgets = state.budgets
        #expect(ActualistDiagnosticReportBuilder.make(appState: state).text.contains("Cached account budget count: 0"))
        try await store.accounts.refreshAccountsWithBalances(budgetID: "private-budget-id")
        #expect(ActualistDiagnosticReportBuilder.make(appState: state).text.contains("Cached account budget count: 1"))
        #expect(store.accounts.cachedAccountDisplays?.isEmpty == true)
        try await database.queue.write { try $0.execute(sql: "UPDATE accounts SET tombstone = 0") }
        try await store.accounts.refreshAccountsWithBalances(budgetID: "private-budget-id")
        let sensitive = ActualistDiagnosticReportBuilder.sensitiveValues(appState: state)
        #expect(sensitive.contains("private-account-id"))
        #expect(sensitive.contains("My Checking"))
        store.session?.sync.status = LocalFirstSyncStatus(
            fileID: "private-file-id",
            groupID: "private-group-id",
            lastSyncedAt: Date(timeIntervalSince1970: 1_700_000_000),
            lastAppliedMessageCount: 8,
            lastUploadedMessageCount: 2,
            lastSyncAttemptAt: Date(timeIntervalSince1970: 1_700_000_010),
            lastError: "My Checking failed at https://actual.private.example",
            encryptionKeyID: "private-encryption-id",
            pendingLocalMessageCount: 3
        )

        let report = ActualistDiagnosticReportBuilder.make(
            appState: state,
            generatedAt: Date(timeIntervalSince1970: 1_700_000_200),
            reportID: try #require(UUID(uuidString: "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE"))
        )

        #expect(report.filename == "Actualist-Diagnostics-20231114-221640Z.txt")
        #expect(report.text.contains("Actualist Diagnostic Report"))
        #expect(report.text.contains("Setup phase: ready"))
        #expect(report.text.contains("Connection status: offline"))
        #expect(report.text.contains("Background bank sync: yes"))
        #expect(!report.text.contains("Experimental features"))
        #expect(report.text.contains("Pending local messages: 3"))
        #expect(report.text.contains("Newest stored change at open (UTC): 2027-10-07T12:00:00.000Z"))
        #expect(report.text.contains("Total recorded events: 12"))
        #expect(report.text.contains("Total schedule attempts: 5"))
        #expect(report.text.contains("Total wakes: 4"))
        #expect(report.text.contains("Transaction count: 2"))
        #expect(report.text.contains("Server new transactions: 2"))
        #expect(report.text.contains("Notification request: accepted"))
        #expect(report.text.contains("Pending IDs recorded for budget: 2"))
        #expect(report.text.contains("scope account | cleared 2"))
        #expect(report.text.contains("Cached account count: 1"))
        #expect(report.text.contains("History row count: 0"))
        #expect(report.text.contains("History newest age seconds: none"))
        #expect(!report.text.contains("actual.private.example"))
        #expect(!report.text.contains("private-budget-id"))
        #expect(!report.text.contains("private-file-id"))
        #expect(!report.text.contains("private-group-id"))
        #expect(!report.text.contains("private-node-id"))
        #expect(!report.text.contains("private-account-id"))
        #expect(!report.text.contains("private-encryption-id"))
        #expect(!report.text.contains("My Family Budget"))
        #expect(!report.text.contains("My Checking"))
        #expect(!report.text.contains("429487"))
    }

    @Test func bankSyncSectionListsStatusAndCauseWithoutNamesOrIDs() {
        let state = makeAppState()
        let snapshot = BankSyncDiagnosticSnapshot(
            accounts: [
                .init(status: "failed", lastSync: Date(timeIntervalSince1970: 1_700_000_000)),
                .init(status: "reauth-required", lastSync: nil),
                .init(status: "text from a hostile server", lastSync: nil)
            ],
            lastRun: BankSyncLastRun(
                finishedAt: Date(timeIntervalSince1970: 1_700_000_100),
                trigger: .background,
                summary: "My Checking could not sync $4,294.87",
                failure: .serverDown
            )
        )
        let report = ActualistDiagnosticReportBuilder.make(appState: state, bankSync: snapshot).text
        #expect(report.contains("[Bank Sync]"))
        #expect(report.contains("Linked accounts: 3"))
        #expect(report.contains("1. status failed | last sync 2023-11-14T22:13:20.000Z"))
        #expect(report.contains("2. status reauth-required | last sync never"))
        #expect(report.contains("3. status unrecognized | last sync never"))
        #expect(report.contains("Last run: 2023-11-14T22:15:00.000Z | background | whole-request failure server-down"))
        #expect(!report.contains("My Checking"))
        #expect(!report.contains("4,294.87"))
        #expect(!report.contains("hostile"))

        let none = ActualistDiagnosticReportBuilder.make(appState: state, bankSync: nil).text
        #expect(none.contains("Status available: no"))
        #expect(none.contains("Pending sync flush active: no"))
        #expect(none.contains("Pending sync flush requested again: no"))
        #expect(none.contains("Pending sync waiter count: 0"))
        #expect(none.contains("[Bank Sync]"))
        #expect(none.contains("Bank Sync details unavailable"))
    }

    @Test func legacyEventIsConservativelyReadAndExportedWithoutChangingMetadata() throws {
        let hostile = "unlabeled-token-qq7 password-qq7 synthetic-payee-qq7 synthetic-address-qq7\r\n"
        let original = LocalFirstSyncDebugEvent(
            id: UUID(), date: Date(timeIntervalSince1970: 1_700_000_000), outcome: .failed,
            pendingBefore: 4, uploadedCount: 2, downloadedCount: 1,
            pendingAfter: 3, message: hostile, endpoint: .fallback
        )
        let data = try JSONEncoder().encode(original)
        let loaded = try JSONDecoder().decode(LocalFirstSyncDebugEvent.self, from: data)
        #expect(loaded.id == original.id)
        #expect(loaded.date == original.date)
        #expect(loaded.outcome == .failed)
        #expect(loaded.pendingBefore == 4)
        #expect(loaded.pendingAfter == 3)
        #expect(loaded.uploadedCount == 2)
        #expect(loaded.downloadedCount == 1)
        #expect(loaded.endpoint == .fallback)
        #expect(loaded.message == SafeSyncDiagnostic.previousFailure)
        #expect(original.diagnosticMessage == SafeSyncDiagnostic.previousFailure)
        #expect(loaded.diagnosticMessage == SafeSyncDiagnostic.previousFailure)

        let state = makeAppState()
        state.settings.localFirstSyncDebug = .init(totalEventCount: 7, recentEvents: [original])
        state.lastErrorMessage = hostile
        let report = ActualistDiagnosticReportBuilder.make(appState: state)
        #expect(report.text.contains("Total recorded events: 7"))
        #expect(report.text.contains("pending 4->3 | uploaded 2 | downloaded 1"))
        #expect(report.text.contains(SafeSyncDiagnostic.previousFailure))
        for secret in ["unlabeled-token-qq7", "password-qq7", "synthetic-payee-qq7", "synthetic-address-qq7"] {
            #expect(!report.text.contains(secret))
        }
    }

    @Test func newGenericSyncEventKeepsSafeDescriptionAcrossReadAndExport() throws {
        let event = LocalFirstSyncDebugEvent(
            id: UUID(), date: Date(timeIntervalSince1970: 1_700_000_000), outcome: .failed,
            pendingBefore: 2, uploadedCount: 0, downloadedCount: 0,
            pendingAfter: 2, message: SafeSyncDiagnostic.genericFailure
        )
        let restored = try JSONDecoder().decode(LocalFirstSyncDebugEvent.self, from: JSONEncoder().encode(event))
        #expect(restored.message == SafeSyncDiagnostic.genericFailure)
        #expect(restored.diagnosticMessage == SafeSyncDiagnostic.genericFailure)
        let state = makeAppState()
        state.settings.localFirstSyncDebug = .init(totalEventCount: 1, recentEvents: [restored])
        let report = ActualistDiagnosticReportBuilder.make(appState: state)
        #expect(report.text.contains(SafeSyncDiagnostic.genericFailure))
        #expect(report.text.contains("pending 2->2"))
    }

    @Test func unavailableCredentialKeepsCanonicalDescriptionAcrossPersistenceAndExport() throws {
        let accessFailure = KeychainReadError.unavailable(errSecInteractionNotAllowed)
        let anotherFailure = KeychainReadError.unavailable(errSecAuthFailed)
        let safeText = SafeSyncDiagnostic.description(for: accessFailure)
        #expect(safeText == SafeSyncDiagnostic.description(for: anotherFailure))
        #expect(SafeSyncDiagnostic.storedError(safeText) == safeText)
        let event = LocalFirstSyncDebugEvent(
            id: UUID(), date: Date(timeIntervalSince1970: 1_700_000_000), outcome: .failed,
            pendingBefore: 1, uploadedCount: 0, downloadedCount: 0,
            pendingAfter: 1, message: safeText
        )
        let loaded = try JSONDecoder().decode(LocalFirstSyncDebugEvent.self, from: JSONEncoder().encode(event))
        #expect(loaded.diagnosticMessage == safeText)
        let state = makeAppState()
        state.settings.localFirstSyncDebug = .init(totalEventCount: 1, recentEvents: [loaded])
        let report = ActualistDiagnosticReportBuilder.make(appState: state)
        #expect(report.text.contains(safeText))
        #expect(!report.text.contains("OSStatus"))
    }

    @Test func oldBackgroundMessagesDoNotTurnSuccessfulRunsIntoFailures() {
        let hostile = "unlabeled-token-qq7 synthetic-payee-qq7"
        #expect(SafeSyncDiagnostic.backgroundMessage(hostile, succeeded: true)
                == "Previous background task completed.")
        #expect(SafeSyncDiagnostic.backgroundMessage(hostile, succeeded: nil)
                == "Previous background task started.")
        #expect(SafeSyncDiagnostic.backgroundMessage(hostile, succeeded: false)
                == "Previous background attempt failed. Details are unavailable.")
        #expect(SafeSyncDiagnostic.backgroundMessage("Skipped: credentials unavailable on this device", succeeded: true)
                == "Skipped: credentials unavailable on this device")
    }

    private func makeAppState() -> AppState {
        let defaults = UserDefaults(suiteName: "ActualistDiagnosticReportTests.\(UUID().uuidString)")!
        return AppState(
            settingsStore: AppSettingsStore(defaults: defaults),
            keychain: KeychainStore(
                service: "com.sporez.actualist.diagnostic-tests",
                account: UUID().uuidString
            )
        )
    }
}

struct ActualServerErrorRedactionTests {
    @Test func decodingErrorDoesNotExposeResponseOrServerURL() async throws {
        let client = makeClient(host: "invalid.actual.private.example")

        do {
            _ = try await client.loginMethods()
            Issue.record("Expected invalid JSON to fail decoding")
        } catch {
            let message = error.localizedDescription
            #expect(message == "Actualist could not understand the server's reply. Try again later.")
            #expect(!message.contains("private-token"))
            #expect(!message.contains("123456789"))
            #expect(!message.contains("actual.private.example"))
        }
    }

    @Test func HTTPErrorDoesNotExposeResponseOrServerURL() async throws {
        let client = makeClient(host: "denied.actual.private.example")

        do {
            _ = try await client.loginMethods()
            Issue.record("Expected the HTTP response to fail")
        } catch {
            let message = error.localizedDescription
            #expect(message == "Your sign-in has expired. Sign in again to resume syncing.")
            #expect(!message.contains("private-token"))
            #expect(!message.contains("123456789"))
            #expect(!message.contains("actual.private.example"))
        }
    }

    @Test func transportErrorDoesNotExposeFailingURL() async throws {
        // Empty retry delays so this first-attempt transport failure surfaces
        // immediately as `.localNetworkDenied` without waiting on real backoff.
        let client = makeClient(host: "offline.actual.private.example", retryDelays: [])

        do {
            _ = try await client.loginMethods()
            Issue.record("Expected the transport to fail")
        } catch {
            let message = error.localizedDescription
            #expect(message == "Actualist could not reach the server. If you tapped \"Don't Allow\" for Local Network access, turn it on for Actualist in Settings > Privacy & Security > Local Network. Otherwise, check that the server is running and the address is correct.")
            #expect(!message.contains("offline.actual.private.example"))
            #expect(!message.contains("private-token"))
        }
    }

    private func makeClient(host: String, retryDelays: [Duration] = [.milliseconds(1), .milliseconds(1), .milliseconds(1)]) -> ActualServerSyncClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SensitiveResponseURLProtocol.self]
        let session = URLSession(configuration: configuration)
        return ActualServerSyncClient(
            baseURL: URL(string: "https://\(host)/base?token=private-token")!,
            session: session,
            firstConnectionRetryDelays: retryDelays
        )
    }
}

private final class SensitiveResponseURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }

        switch url.host {
        case "invalid.actual.private.example":
            send(
                statusCode: 200,
                body: #"{not-json "token":"private-token","accountNumber":"123456789"}"#
            )
        case "denied.actual.private.example":
            send(
                statusCode: 401,
                body: #"private-token account 123456789 at https://actual.private.example"#
            )
        default:
            client?.urlProtocol(
                self,
                didFailWithError: URLError(
                    .cannotConnectToHost,
                    userInfo: [
                        NSURLErrorFailingURLErrorKey: url,
                        // Keep coverage for errors carrying the legacy string key.
                        "NSErrorFailingURLStringKey": url.absoluteString
                    ]
                )
            )
        }
    }

    override func stopLoading() {}

    private func send(statusCode: Int, body: String) {
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: statusCode,
            httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
