import Foundation
import Testing
@testable import Actualist

/// The status a provider answer or failure leaves on a Bank Sync account, and how a stored status reads,
/// against Actual's own handlers and desktop client. The reviewed and the background run of the store are
/// compared after every step of a case. Sources, cases and limits: `scripts/bank-sync-status-parity/README.md`.
@MainActor
struct BankSyncStatusOracleReplayTests {
    typealias IDs = BankSyncStatusOracleCaseIDs
    typealias Replay = BankSyncStatusOracleReplay

    // MARK: Registered differences. Each set is the cases one difference accounts for; a listed case
    // always runs its known-issue block, so a difference that stops occurring fails until its marker
    // and registry entry go (`config/parity/known-divergences.json`).

    /// A code Actualist knows beside a type Actual does not take it from: Actual stores failed, Actualist the status of the code.
    private static let typeMismatchCases: Set<String> = [
        "map-sfin-account-login-required-other-type", "map-sfin-whole-login-required-other-type",
        "map-eb-login-required-other-type", "map-sfin-account-invalid-token-other-type",
        "map-sfin-whole-invalid-token-other-type", "map-eb-invalid-token-other-type",
        "map-sfin-account-needs-attention-code-only", "map-sfin-whole-needs-attention-code-only",
        "map-eb-needs-attention-code-only", "map-sfin-account-rate-limit-code-only",
        "map-sfin-whole-rate-limit-code-only", "map-eb-rate-limit-code-only",
        "map-sfin-account-timed-out-code-only", "map-sfin-whole-timed-out-code-only",
        "map-eb-timed-out-code-only", "map-sfin-account-account-missing-code-only",
        "map-sfin-whole-account-missing-code-only", "map-eb-account-missing-code-only"
    ]
    /// A type Actual maps beside an unknown code: Actual stores the status of the type, Actualist failed.
    private static let typeOnlyCases: Set<String> = [
        "map-sfin-account-invalid-token-type-only", "map-sfin-whole-invalid-token-type-only",
        "map-eb-invalid-token-type-only", "map-sfin-account-needs-attention-type-only",
        "map-sfin-whole-needs-attention-type-only", "map-eb-needs-attention-type-only",
        "map-sfin-account-rate-limit-type-only", "map-sfin-whole-rate-limit-type-only",
        "map-eb-rate-limit-type-only", "map-sfin-account-timed-out-type-only",
        "map-sfin-whole-timed-out-type-only", "map-eb-timed-out-type-only",
        "map-sfin-account-account-missing-type-only", "map-sfin-whole-account-missing-type-only",
        "map-eb-account-missing-type-only", "map-sfin-account-not-configured-type-only",
        "map-sfin-whole-not-configured-type-only", "map-eb-not-configured-type-only"
    ]
    /// SERVER_DOWN: Actual stores server-down, Actualist failed.
    private static let serverDownCases: Set<String> = [
        "map-sfin-account-server-down", "map-sfin-whole-server-down", "map-eb-server-down"
    ]
    /// GOCARDLESS_NOT_CONFIGURED as type or code: Actual stores not-configured, Actualist failed.
    private static let goCardlessNotConfiguredCases: Set<String> = [
        "map-sfin-account-gocardless-not-configured", "map-sfin-whole-gocardless-not-configured",
        "map-eb-gocardless-not-configured", "map-sfin-account-gocardless-not-configured-code-only",
        "map-sfin-whole-gocardless-not-configured-code-only", "map-eb-gocardless-not-configured-code-only",
        "map-sfin-account-gocardless-not-configured-type-only",
        "map-sfin-whole-gocardless-not-configured-type-only", "map-eb-gocardless-not-configured-type-only"
    ]
    /// UNAUTHORIZED and INVALID_CREDENTIALS: Actualist stores reauth-required, Actual failed.
    private static let rejectedCodeCases: Set<String> = [
        "map-sfin-account-unauthorized-code", "map-sfin-whole-unauthorized-code", "map-eb-unauthorized-code",
        "map-sfin-account-invalid-credentials-code", "map-sfin-whole-invalid-credentials-code",
        "map-eb-invalid-credentials-code"
    ]
    /// A code in lower case: Actualist reads it as upper case, Actual does not recognise it.
    private static let lowercaseCases: Set<String> = [
        "map-sfin-account-lowercase-timed-out", "map-sfin-whole-lowercase-timed-out",
        "map-eb-lowercase-timed-out", "map-sfin-account-lowercase-login-required",
        "map-sfin-whole-lowercase-login-required", "map-eb-lowercase-login-required",
        "map-sfin-account-lowercase-rate-limit", "map-sfin-whole-lowercase-rate-limit",
        "map-eb-lowercase-rate-limit"
    ]
    /// A SimpleFIN request that fails other than by timeout: Actual stores timed-out, Actualist failed.
    private static let simpleFINRequestFailureCases: Set<String> = [
        "map-sfin-throw-http-401", "map-sfin-throw-http-500", "map-sfin-throw-offline",
        "map-sfin-throw-parse-json", "map-sfin-throw-rejected"
    ]
    /// An Enable Banking request that times out: Actual stores failed, Actualist timed-out.
    private static let enableBankingTimeoutCases: Set<String> = [
        "map-eb-throw-timeout", "life-eb-failure-then-ok"
    ]
    /// An Enable Banking request refused for the sign-in: Actual stores failed, Actualist stores nothing.
    private static let enableBankingSessionCases: Set<String> = [
        "map-eb-throw-http-401"
    ]
    /// An answer with an empty error code: Actual imports it as a good download, Actualist fails the account.
    private static let emptyErrorCodeCases: Set<String> = [
        "life-sfin-empty-error-code", "life-eb-empty-error-code"
    ]
    /// An empty SimpleFIN answer: Actual stores failed, Actualist account-missing.
    private static let emptyAnswerCases: Set<String> = [
        "life-sfin-no-data", "life-sfin-no-data-then-ok"
    ]
    /// Relinking an account: Actual downloads and stores ok, Actualist keeps the stored status.
    private static let relinkCases: Set<String> = [
        "life-sfin-relink-after-failed", "life-sfin-relink-after-reauth-required",
        "life-sfin-relink-after-attention-required"
    ]

    /// A stored server-down shows as Failed, where Actual names the server.
    private static let serverDownDisplayCases: Set<String> = ["display-server-down"]
    /// A stored pending or sync-requested shows as Failed on the Bank Sync screen, though not as a failure.
    private static let inFlightDisplayCases: Set<String> = ["display-pending", "display-sync-requested"]
    /// A stored failure on an account without a link: Actual still flags it, Actualist does not.
    private static let unlinkedDisplayCases: Set<String> = ["display-failed-unlinked"]

    @Test
    func manifestPartitionsEveryContractCase() throws {
        let manifest = try OracleManifest(domain: Replay.domain, manifestName: Replay.manifestName, fileName: Replay.fileName)
        let problems = manifest.partitionProblems(fixtureIDs: try Replay.fixture().ids, replayed: IDs.sync + IDs.display)
        #expect(problems.isEmpty, Comment(rawValue: problems.joined(separator: "\n")))
    }

    @Test(arguments: IDs.sync)
    func syncsTheReviewedRun(caseID: String) async throws {
        try await compare(caseID, path: .review)
    }

    @Test(arguments: IDs.sync)
    func syncsTheBackgroundRun(caseID: String) async throws {
        try await compare(caseID, path: .background)
    }

    @Test(arguments: IDs.display)
    func readsTheStoredStatus(caseID: String) throws {
        try compareDisplay(caseID)
    }

    private func compare(_ caseID: String, path: Replay.Path) async throws {
        let entry = try Replay.fixture().entry(caseID)
        var comparison = OracleComparison()
        comparison.compare(expected: try Replay.expected(entry), actual: try await Replay.actual(entry, path: path))

        // Each registered difference takes the mismatches of the cases it accounts for; whatever is left
        // must match.
        var remaining = comparison.mismatches
        func take(_ cases: Set<String>) -> [ReplayMismatch]? {
            guard cases.contains(caseID) else { return nil }
            defer { remaining = [] }
            return remaining
        }
        let typeMismatch = take(Self.typeMismatchCases)
        let typeOnly = take(Self.typeOnlyCases)
        let serverDown = take(Self.serverDownCases)
        let goCardlessNotConfigured = take(Self.goCardlessNotConfiguredCases)
        let rejectedCode = take(Self.rejectedCodeCases)
        let lowercase = take(Self.lowercaseCases)
        let simpleFINRequestFailure = take(Self.simpleFINRequestFailureCases)
        let enableBankingTimeout = take(Self.enableBankingTimeoutCases)
        let enableBankingSession = take(Self.enableBankingSessionCases)
        let emptyErrorCode = take(Self.emptyErrorCodeCases)
        let emptyAnswer = take(Self.emptyAnswerCases)
        let relink = take(Self.relinkCases)

        #expect(remaining.isEmpty, Comment(rawValue: OracleComparison.report(caseID, remaining)))
        if let typeMismatch {
            withKnownIssue("OP-237: an error code Actualist knows beside an error type that Actual does not map from it is stored as the code's status, where Actual stores failed") {
                #expect(typeMismatch.isEmpty, Comment(rawValue: OracleComparison.report(caseID, typeMismatch)))
            }
        }
        if let typeOnly {
            withKnownIssue("OP-238: an error type Actual maps with an unfamiliar code is stored as failed, where Actual stores the type's status") {
                #expect(typeOnly.isEmpty, Comment(rawValue: OracleComparison.report(caseID, typeOnly)))
            }
        }
        if let serverDown {
            withKnownIssue("OP-239: a SERVER_DOWN error is stored as failed, where Actual stores server-down") {
                #expect(serverDown.isEmpty, Comment(rawValue: OracleComparison.report(caseID, serverDown)))
            }
        }
        if let goCardlessNotConfigured {
            withKnownIssue("OP-240: GOCARDLESS_NOT_CONFIGURED is stored as failed, where Actual stores not-configured") {
                #expect(goCardlessNotConfigured.isEmpty, Comment(rawValue: OracleComparison.report(caseID, goCardlessNotConfigured)))
            }
        }
        if let rejectedCode {
            withKnownIssue("OP-241: UNAUTHORIZED and INVALID_CREDENTIALS are stored as reauth-required, where Actual stores failed") {
                #expect(rejectedCode.isEmpty, Comment(rawValue: OracleComparison.report(caseID, rejectedCode)))
            }
        }
        if let lowercase {
            withKnownIssue("OP-242: a lower-case error code is read as upper case, where Actual does not recognise it and stores failed") {
                #expect(lowercase.isEmpty, Comment(rawValue: OracleComparison.report(caseID, lowercase)))
            }
        }
        if let simpleFINRequestFailure {
            withKnownIssue("OP-243: a SimpleFIN request that fails other than by timing out is stored as failed, where Actual stores timed-out") {
                #expect(simpleFINRequestFailure.isEmpty, Comment(rawValue: OracleComparison.report(caseID, simpleFINRequestFailure)))
            }
        }
        if let enableBankingTimeout {
            withKnownIssue("OP-244: an Enable Banking request that times out is stored as timed-out, where Actual stores failed") {
                #expect(enableBankingTimeout.isEmpty, Comment(rawValue: OracleComparison.report(caseID, enableBankingTimeout)))
            }
        }
        if let enableBankingSession {
            withKnownIssue("OP-245: an Enable Banking request refused for the sign-in leaves the stored status alone, where Actual stores failed") {
                #expect(enableBankingSession.isEmpty, Comment(rawValue: OracleComparison.report(caseID, enableBankingSession)))
            }
        }
        if let emptyErrorCode {
            withKnownIssue("OP-246: an answer with an empty error code fails the account, where Actual imports it as a good download") {
                #expect(emptyErrorCode.isEmpty, Comment(rawValue: OracleComparison.report(caseID, emptyErrorCode)))
            }
        }
        if let emptyAnswer {
            withKnownIssue("OP-247: an empty SimpleFIN answer is stored as account-missing, where Actual stores failed") {
                #expect(emptyAnswer.isEmpty, Comment(rawValue: OracleComparison.report(caseID, emptyAnswer)))
            }
        }
        if let relink {
            withKnownIssue("OP-248: relinking an account keeps its stored status and last sync, where Actual downloads at once and stores ok") {
                #expect(relink.isEmpty, Comment(rawValue: OracleComparison.report(caseID, relink)))
            }
        }
    }

    private func compareDisplay(_ caseID: String) throws {
        let entry = try Replay.fixture().entry(caseID)
        var comparison = OracleComparison()
        comparison.compare(expected: try Replay.expectedDisplay(entry), actual: try Replay.actualDisplay(entry))

        var remaining = comparison.mismatches
        func take(_ cases: Set<String>) -> [ReplayMismatch]? {
            guard cases.contains(caseID) else { return nil }
            defer { remaining = [] }
            return remaining
        }
        let serverDownDisplay = take(Self.serverDownDisplayCases)
        let inFlightDisplay = take(Self.inFlightDisplayCases)
        let unlinkedDisplay = take(Self.unlinkedDisplayCases)

        #expect(remaining.isEmpty, Comment(rawValue: OracleComparison.report(caseID, remaining)))
        if let serverDownDisplay {
            withKnownIssue("OP-249: a stored server-down shows as Failed, where Actual shows that the server could not be reached") {
                #expect(serverDownDisplay.isEmpty, Comment(rawValue: OracleComparison.report(caseID, serverDownDisplay)))
            }
        }
        if let inFlightDisplay {
            withKnownIssue("OP-250: a stored pending or sync-requested status shows as Failed on the Bank Sync screen, where Actual shows no failure") {
                #expect(inFlightDisplay.isEmpty, Comment(rawValue: OracleComparison.report(caseID, inFlightDisplay)))
            }
        }
        if let unlinkedDisplay {
            withKnownIssue("OP-251: a stored failure on an account without a link is not shown, where Actual still flags it") {
                #expect(unlinkedDisplay.isEmpty, Comment(rawValue: OracleComparison.report(caseID, unlinkedDisplay)))
            }
        }
    }
}
