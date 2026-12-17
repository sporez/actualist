import Foundation
import Testing
@testable import Actualist

/// Import size caps: 10 MB and 50,000 rows. The pipeline
/// entry points take the caps as parameters, so the boundary is exercised with
/// a few bytes rather than a 10 MB file.
@MainActor
struct TransactionCSVImportLimitsTests {
    private func writeFile(byteCount: Int) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "csv-limits-\(UUID().uuidString).csv")
        try Data(repeating: UInt8(ascii: "a"), count: byteCount).write(to: url)
        return url
    }

    private func csv(rows: Int) -> Data {
        var text = "Date,Payee,Amount\n"
        for index in 0..<rows {
            text += "2026-09-27,Payee \(index),-1.00\n"
        }
        return Data(text.utf8)
    }

    // Oracle gap: untrusted statement limits, all-or-nothing rejection and the review error.
    @Test func statementLimitsAndMissingDateRejectTheEntireFile() async throws {
        let rows = """
            <OFX><BANKMSGSRSV1><STMTTRNRS><STMTRS><BANKTRANLIST>
            <STMTTRN><DTPOSTED>20260101</DTPOSTED><TRNAMT>10</TRNAMT></STMTTRN>
            <STMTTRN><TRNAMT>1</TRNAMT></STMTTRN>
            </BANKTRANLIST></STMTRS></STMTTRNRS></BANKMSGSRSV1></OFX>
            """
        let data = Data(rows.utf8)
        let options = ImportSettings(startDate: "2026-03-01", format: .ofx)
        for blank in ["<DTPOSTED>   </DTPOSTED>", "<DTPOSTED>\n"] {
            let qfx = rows.replacingOccurrences(of: "<STMTTRN><TRNAMT>", with: "<STMTTRN>" + blank + "<TRNAMT>")
            await #expect(throws: TransactionCSVImportError.invalidRow(line: 2, reason: .missingDate)) {
                _ = try await TransactionCSVImportPipeline.rows(from: Data(qfx.utf8), settings: .init(format: .qfx))
            }
        }
        await #expect(throws: TransactionCSVImportError.tooManyRows) {
            _ = try await TransactionCSVImportPipeline.rows(from: data, settings: options, maxRows: 1)
        }
        await #expect(throws: TransactionCSVImportError.fileTooLarge) {
            _ = try await TransactionCSVImportPipeline.rows(from: data, settings: options, maxBytes: data.count - 1)
        }
        for malformed in ["<!DOCTYPE OFX>" + rows, String(rows.dropLast(6))] {
            await #expect(throws: TransactionCSVImportError.unreadableStatement) {
                _ = try await TransactionCSVImportPipeline.rows(from: Data(malformed.utf8), settings: options)
            }
        }
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).ofx")
        try data.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let repo = FakeTransactionCSVImportRepository()
        repo.prepare = { request in
            _ = try await TransactionCSVImportPipeline.prepare(from: request.data, settings: options, generation: 1)
            return TransactionCSVImportReview(rows: [], sessionGeneration: 1)
        }
        let coordinator = TransactionCSVImportCoordinator()
        await coordinator.load(contentsOf: file, accountID: "checking", budgetID: "group-1", repository: repo)
        #expect(coordinator.failureMessage == "Transaction 2 is missing its posting date. Nothing was imported.")
        #expect(!coordinator.canSubmit && repo.applyRequests.isEmpty)
    }

    // Oracle gap: the input cap counts incomplete records before QIF discards them.
    @Test func qifLimitsApplyBeforeFilteringAndDateCorrection() async throws {
        let data = Data("!Type:Bank\nT2\n^\nD19/01/2026\nT-4.75\n^\n".utf8)
        let settings = ImportSettings(savedDateFormat: "mm dd yyyy", format: .qif)
        await #expect(throws: TransactionCSVImportError.fileTooLarge) {
            _ = try await TransactionCSVImportPipeline.rows(from: data, settings: settings, maxBytes: data.count - 1)
        }
        await #expect(throws: TransactionCSVImportError.tooManyRows) {
            _ = try await TransactionCSVImportPipeline.rows(from: data, settings: settings, maxRows: 1)
        }
        do {
            _ = try await TransactionCSVImportPipeline.prepare(from: data, settings: settings, generation: 7)
            Issue.record("The saved month-first format should require correction")
        } catch TransactionCSVImportError.needsSettings(let configuration) {
            #expect(configuration.sessionGeneration == 7)
            let editor = TransactionCSVSettingsEditor(configuration: configuration)
            #expect(!editor.canReview)
            editor.setDateFormat(.ddMMyyyy)
            #expect(editor.canReview)
            let rows = try await TransactionCSVImportPipeline.rows(from: data, settings: editor.settings, maxRows: 2)
            #expect(rows.map(\.dateText) == ["2026-01-19"])
            #expect(rows.first?.sourceLine == 2)
        }
    }

    @Test func capsMatchTheDecision() {
        #expect(TransactionCSVImportLimits.maxFileBytes == 10 * 1_024 * 1_024)
        #expect(TransactionCSVImportLimits.maxRows == 50_000)
    }

    @Test func fileExactlyAtTheByteCapIsRead() async throws {
        let data = try await TransactionCSVImportPipeline.readFile(
            at: try writeFile(byteCount: 10),
            maxBytes: 10
        )
        #expect(data.count == 10)
    }

    @Test func fileOneByteOverTheCapThrowsFileTooLarge() async throws {
        let url = try writeFile(byteCount: 11)
        await #expect(throws: TransactionCSVImportError.fileTooLarge) {
            _ = try await TransactionCSVImportPipeline.readFile(at: url, maxBytes: 10)
        }
    }

    @Test func parseRejectsDataOverTheByteCap() async {
        await #expect(throws: TransactionCSVImportError.fileTooLarge) {
            _ = try await TransactionCSVImportPipeline.rows(
                from: Data(count: 11),
                maxBytes: 10
            )
        }
    }

    @Test func rowCountAtTheCapMapsAndOneOverThrows() async throws {
        let atCap = try await TransactionCSVImportPipeline.rows(
            from: csv(rows: 3),
            maxRows: 3
        )
        #expect(atCap.count == 3)
        await #expect(throws: TransactionCSVImportError.tooManyRows) {
            _ = try await TransactionCSVImportPipeline.rows(
                from: csv(rows: 4),
                maxRows: 3
            )
        }
    }

    @Test func rowCapIsEnforcedBeforeAnyRowIsMapped() async {
        // The last row is invalid; the cap error must win over the row error.
        let data = Data("Date,Payee,Amount\n2026-09-27,A,-1.00\n2026-09-27,B,-1.00\nnot-a-date,C,-1.00\n".utf8)
        await #expect(throws: TransactionCSVImportError.tooManyRows) {
            _ = try await TransactionCSVImportPipeline.rows(
                from: data,
                maxRows: 2
            )
        }
    }

    @Test func oversizedFileFailsTheCoordinatorWithoutCallingPrepare() async throws {
        let repository = FakeTransactionCSVImportRepository()
        let coordinator = TransactionCSVImportCoordinator(maxFileBytes: 10)
        await coordinator.load(
            contentsOf: try writeFile(byteCount: 11),
            accountID: "checking",
            budgetID: "group-1",
            repository: repository
        )
        #expect(repository.prepareCallCount == 0)
        #expect(coordinator.failureMessage == TransactionCSVImportError.fileTooLarge.message)
    }

    @Test func fileAtTheCapReachesPrepare() async throws {
        let repository = FakeTransactionCSVImportRepository()
        let coordinator = TransactionCSVImportCoordinator(maxFileBytes: 10)
        await coordinator.load(
            contentsOf: try writeFile(byteCount: 10),
            accountID: "checking",
            budgetID: "group-1",
            repository: repository
        )
        #expect(repository.prepareCallCount == 1)
        #expect(coordinator.summary?.insert == 1)
    }
}
