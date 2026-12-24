import Foundation
import Testing
@testable import Actualist

/// A whole-request `/simplefin/transactions` failure is one cause for the
/// run, classified from the server's code. The server's `reason` text is
/// untrusted and never decoded, stored or shown.
struct BankSyncWholeRequestFailureTests {
    @Test func codesClassifyIntoPlainCauses() {
        #expect(BankSyncWholeRequestFailure.classify(errorCode: nil) == nil)
        #expect(BankSyncWholeRequestFailure.classify(errorCode: "") == nil)
        #expect(BankSyncWholeRequestFailure.classify(errorCode: "SERVER_DOWN") == .serverDown)
        #expect(BankSyncWholeRequestFailure.classify(errorCode: "server_down") == .serverDown)
        for code in ["INVALID_ACCESS_TOKEN", "UNAUTHORIZED", "INVALID_CREDENTIALS"] {
            #expect(BankSyncWholeRequestFailure.classify(errorCode: code) == .accessRejected)
        }
        #expect(BankSyncWholeRequestFailure.classify(errorCode: "TIMED_OUT") == .timedOut)
        #expect(BankSyncWholeRequestFailure.classify(errorCode: "RATE_LIMIT_EXCEEDED") == .rateLimited)
        #expect(BankSyncWholeRequestFailure.classify(errorCode: "SOMETHING_NEW") == .other)
    }

    @Test func everyCauseHasItsOwnPlainSummary() {
        #expect(BankSyncWholeRequestFailure.serverDown.summary(on: .server)
            == "Bank Sync could not run. Your Actual server could not reach SimpleFIN. Try again later.")
        #expect(BankSyncWholeRequestFailure.accessRejected.summary(on: .server)
            == "Bank Sync could not run. SimpleFIN no longer accepts the saved access. Set up SimpleFIN again, then relink your accounts.")
        #expect(BankSyncWholeRequestFailure.timedOut.summary(on: .server)
            == "Bank Sync could not run. SimpleFIN took too long to answer. Try again later.")
        #expect(BankSyncWholeRequestFailure.rateLimited.summary(on: .server)
            == "Bank Sync could not run. SimpleFIN is limiting requests. Try again later.")
        #expect(BankSyncWholeRequestFailure.other.summary(on: .server)
            == "Bank Sync failed on your Actual server. Try again later.")
        #expect(Set(BankSyncWholeRequestFailure.allCases.map { $0.summary(on: .server) }).count
            == BankSyncWholeRequestFailure.allCases.count)
    }

    /// A key saved on this device produces the same codes, and the copy says which side failed.
    @Test func deviceRouteCopyNamesThisDevice() {
        #expect(BankSyncWholeRequestFailure.serverDown.summary(on: .device)
            == "Bank Sync could not run. This device could not reach SimpleFIN. Try again later.")
        #expect(BankSyncWholeRequestFailure.accessRejected.summary(on: .device)
            == "Bank Sync could not run. SimpleFIN no longer accepts the key saved on this device. Enter a new setup token.")
        #expect(BankSyncWholeRequestFailure.other.summary(on: .device)
            == "Bank Sync failed. SimpleFIN sent an answer this device could not use. Try again later.")
        for failure in BankSyncWholeRequestFailure.allCases {
            for text in [failure.summary(on: .device), failure.otherAccountsNote(on: .device)] {
                #expect(!text.contains("Actual server"), "\(failure)")
                #expect(!text.contains("iPhone"), "\(failure)")
            }
        }
    }

    @Test func transportClassifiesWholeRequestErrorAndDropsServerReason() throws {
        let body = """
        {"status": "ok", "data": {"error_type": "SERVER_DOWN", "error_code": "SERVER_DOWN",
         "reason": "synthetic-reason-qq7 from 10.0.0.9"}}
        """
        let response = try SimpleFINDownloadDecoder.decodeTransactionsResponse(from: Data(body.utf8))
        #expect(response.wholeRequestFailure == .serverDown)
        #expect(!String(describing: response).contains("synthetic-reason-qq7"))

        let flat = try SimpleFINDownloadDecoder.decodeTransactionsResponse(
            from: Data(#"{"error_type": "SimplefinError", "error_code": "INVALID_ACCESS_TOKEN"}"#.utf8)
        )
        #expect(flat.wholeRequestFailure == .accessRejected)

        let perAccountOnly = try SimpleFINDownloadDecoder.decodeTransactionsResponse(
            from: Data(#"{"errors": {"acct_1": [{"error_type": "SimplefinError", "error_code": "TIMED_OUT"}]}}"#.utf8)
        )
        #expect(perAccountOnly.wholeRequestFailure == nil)
    }

    @Test func accountStatusTextDoesNotRepeatTheWholeRequestFailure() {
        #expect(BankSyncCopy.statusText(durableStatus: "failed") == "Failed")
        #expect(BankSyncCopy.statusText(durableStatus: "failed", lastRunFailure: .serverDown) == "Not synced")
        #expect(BankSyncCopy.statusText(durableStatus: "reauth-required", lastRunFailure: .accessRejected)
            == "Reconnect required")
        #expect(BankSyncCopy.statusText(durableStatus: "ok", lastRunFailure: .serverDown) == nil)
        #expect(BankSyncCopy.statusText(durableStatus: "server-down", lastRunFailure: .serverDown) == "Not synced")
    }
}

extension LocalFirstActualStoreTests {
    private func wholeRequestTransport(code: String) -> StubSimpleFINTransport {
        StubSimpleFINTransport(
            remoteAccounts: [remoteAccount()],
            response: SimpleFINTransactionsResponse(downloads: [:], errorType: code, errorCode: code)
        )
    }

    private func linkedStore(_ transport: StubSimpleFINTransport) async throws -> OpenedWritableStoreBundle {
        let bundle = try await makeBankSyncStore(transport: transport)
        try await bundle.store.bankSync.linkBankAccount("savings", to: remoteAccount(), budgetID: "group-1")
        return bundle
    }

    @Test func planningReportsOneWholeRequestFailureAndKeepsDurableStatus() async throws {
        let bundle = try await linkedStore(wholeRequestTransport(code: "SERVER_DOWN"))
        let plans = try await bundle.store.bankSyncPlans.downloadBankSyncPlans(accountIDs: ["savings"], budgetID: "group-1")
        let plan = try #require(plans.first)
        #expect(plan.wholeRequestFailure == .serverDown)
        #expect(plan.durableStatus == .serverDown)

        let token = try await linkedStore(wholeRequestTransport(code: "INVALID_ACCESS_TOKEN"))
        let tokenPlan = try #require(
            try await token.store.bankSyncPlans.downloadBankSyncPlans(accountIDs: ["savings"], budgetID: "group-1").first
        )
        #expect(tokenPlan.wholeRequestFailure == .accessRejected)
        #expect(tokenPlan.durableStatus == .reauthRequired)
    }

    @Test func perAccountErrorIsNotAWholeRequestFailure() async throws {
        let transport = StubSimpleFINTransport(
            remoteAccounts: [remoteAccount()],
            response: SimpleFINTransactionsResponse(
                downloads: ["sfin-1": BankSyncAccountDownload(
                    transactions: [], startingBalance: nil, errorType: "TIMED_OUT", errorCode: "TIMED_OUT"
                )],
                errorType: nil,
                errorCode: nil
            )
        )
        let bundle = try await linkedStore(transport)
        let plan = try #require(
            try await bundle.store.bankSyncPlans.downloadBankSyncPlans(accountIDs: ["savings"], budgetID: "group-1").first
        )
        #expect(plan.wholeRequestFailure == nil)
        #expect(plan.durableStatus == .timedOut)
    }

    @MainActor
    @Test func syncAllSaysOnceWhyTheRunCouldNotRun() async throws {
        for (code, failure, rowText) in [
            ("SERVER_DOWN", BankSyncWholeRequestFailure.serverDown, "Not synced"),
            ("INVALID_ACCESS_TOKEN", .accessRejected, "Reconnect required"),
            ("BRAND_NEW_CODE", .other, "Not synced")
        ] {
            let bundle = try await linkedStore(wholeRequestTransport(code: code))
            let model = BankSyncViewModel(store: bundle.store, budgetID: "group-1", currency: .usd)
            await model.load()
            await model.syncAll()

            #expect(model.resultLines.isEmpty)
            #expect(model.lastRun?.summary == "No accounts synced\n" + failure.summary(on: .server))
            #expect(model.lastRun?.failure == failure)
            #expect(model.phase == .ready)
            #expect(model.accountLines.first { $0.id == "savings" }?.statusText == rowText)

            // The cause survives a later visit to the screen.
            let reopened = BankSyncViewModel(store: bundle.store, budgetID: "group-1", currency: .usd)
            await reopened.load()
            #expect(reopened.lastRun?.failure == failure)
            #expect(reopened.accountLines.first { $0.id == "savings" }?.statusText == rowText)
        }
    }

    @MainActor
    @Test func perAccountFailureAppearsOnceInAccounts() async throws {
        let transport = StubSimpleFINTransport(
            remoteAccounts: [remoteAccount()],
            response: SimpleFINTransactionsResponse(
                downloads: ["sfin-1": BankSyncAccountDownload(
                    transactions: [], startingBalance: nil, errorType: "TIMED_OUT", errorCode: "TIMED_OUT"
                )],
                errorType: nil,
                errorCode: nil
            )
        )
        let bundle = try await linkedStore(transport)
        let model = BankSyncViewModel(store: bundle.store, budgetID: "group-1", currency: .usd)
        await model.load()
        await model.syncAll()
        #expect(model.lastRun?.failure == nil)
        #expect(model.resultLines.isEmpty)
        #expect(model.accountLines.first { $0.id == "savings" }?.statusText == "Timed out")
        #expect(await model.prepareAccount("savings"))
        model.updatePrivacyMode(true)
        let name = PrivacyDisplay.sampleName(for: .account, id: "savings")
        #expect(await model.syncAccount("savings") == "\(name) didn’t sync\nTimed out")
    }

    @Test func backgroundRunRecordsTheSameCause() async throws {
        let bundle = try await linkedStore(wholeRequestTransport(code: "SERVER_DOWN"))
        let result = try await bundle.store.bankSync.backgroundBankSyncApply(budgetID: "group-1")
        #expect(result.insertedTransactionIDsByAccount.values.allSatisfy { $0.isEmpty })
        let run = try #require(try await bundle.store.bankSync.bankSyncLastRun(budgetID: "group-1"))
        #expect(run.trigger == .background)
        #expect(run.failure == .serverDown)
        #expect(run.summary == "No accounts synced\n" + BankSyncWholeRequestFailure.serverDown.summary(on: .server))
    }

    @Test func deviceDownloadFailureReachesTheRunSummary() async throws {
        let transport = StubSimpleFINTransport(
            remoteAccounts: [remoteAccount()],
            response: SimpleFINTransactionsResponse(
                downloads: [:], errorType: "INVALID_ACCESS_TOKEN", errorCode: "INVALID_ACCESS_TOKEN", route: .device
            )
        )
        let bundle = try await linkedStore(transport)
        _ = try await bundle.store.bankSync.backgroundBankSyncApply(budgetID: "group-1")
        let run = try #require(try await bundle.store.bankSync.bankSyncLastRun(budgetID: "group-1"))
        #expect(run.failure == .accessRejected)
        #expect(run.summary == "No accounts synced\n" + BankSyncWholeRequestFailure.accessRejected.summary(on: .device))
    }

    @Test func diagnosticSnapshotHoldsStatusTimeAndCauseWithoutNamesOrIDs() async throws {
        let bundle = try await linkedStore(wholeRequestTransport(code: "SERVER_DOWN"))
        _ = try await bundle.store.bankSync.backgroundBankSyncApply(budgetID: "group-1")
        let snapshot = try #require(await bundle.store.bankSync.bankSyncDiagnosticSnapshot())
        #expect(snapshot.accounts.count == 1)
        #expect(snapshot.accounts.first?.status == "server-down")
        #expect(snapshot.lastRun?.failure == .serverDown)
        let cancelled = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            return await bundle.store.bankSync.bankSyncDiagnosticSnapshot()
        }
        #expect(await cancelled.value == nil)
        let text = String(describing: snapshot)
        for forbidden in ["savings", "Savings", "sfin-1", "Chase", "chase.example"] {
            #expect(!text.contains(forbidden))
        }
    }
}
