import Foundation
import Testing
@testable import Actualist

/// Import size caps: 10 MB and 2,500 transactions. The pipeline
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

    // Oracle gap: expansion must respect the review limit even for filtered batches.
    @Test func camtLimitsApplyBeforeTheCutoffAndRejectUnsafeXML() async throws {
        let detail = "<TxDtls><Amt Ccy=\"USD\">1.50</Amt></TxDtls>"
        let batch = """
            <Document><Ntry><Amt Ccy="USD">3.00</Amt><CdtDbtInd>DBIT</CdtDbtInd><ValDt><Dt>2026-01-03</Dt></ValDt>
            <AcctSvcrRef>batch</AcctSvcrRef><NtryDtls>\(detail)\(detail)</NtryDtls></Ntry></Document>
            """
        let data = Data(batch.utf8)
        var settings = ImportSettings(format: .camt)
        let rows = try await TransactionCSVImportPipeline.rows(from: data, settings: settings, maxRows: 2)
        #expect(rows.map(\.amountMinorUnits) == [-150, -150])
        #expect(rows.map(\.sourceLine) == [1, 2] && rows.allSatisfy { $0.importedID == nil })
        for invalid in ["<TxDtls><AmtDtls><InstdAmt><Amt Ccy=\"USD\">1.50</Amt></InstdAmt></AmtDtls></TxDtls>", detail.replacingOccurrences(of: "USD", with: "EUR"),
                        detail.replacingOccurrences(of: "1.50", with: "1.25")] {
            let text = batch.replacingOccurrences(of: detail + detail, with: detail + invalid)
            await #expect(throws: TransactionCSVImportError.invalidRow(
                line: invalid.contains("1.25") ? 1 : 2, reason: .ambiguousBookedAmount
            )) {
                _ = try await TransactionCSVImportPipeline.rows(from: Data(text.utf8), settings: settings)
            }
        }
        settings.startDate = "2026-02-01"
        await #expect(throws: TransactionCSVImportError.tooManyRows) {
            _ = try await TransactionCSVImportPipeline.rows(from: data, settings: settings, maxRows: 1)
        }
        await #expect(throws: TransactionCSVImportError.fileTooLarge) {
            _ = try await TransactionCSVImportPipeline.rows(from: data, settings: settings, maxBytes: data.count - 1)
        }
        for malformed in ["<!DOCTYPE Document>" + batch, String(batch.dropLast(11))] {
            await #expect(throws: TransactionCSVImportError.unreadableCAMT) {
                _ = try await TransactionCSVImportPipeline.rows(from: Data(malformed.utf8), settings: settings)
            }
        }
    }

    // Oracle gap: the first invalid transaction stops the review, even before the cutoff.
    @Test func camtReportsTheFirstBadTransactionWithoutSubmitting() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).xml")
        defer { try? FileManager.default.removeItem(at: file) }
        let entry = """
            <Ntry><Amt Ccy="USD">9.50</Amt><CdtDbtInd>DBIT</CdtDbtInd>
            <BookgDt><Dt>2026-01-03</Dt></BookgDt></Ntry>
            """
        let repo = FakeTransactionCSVImportRepository()
        repo.prepare = { request in
            let settings = ImportSettings(startDate: "2026-02-01", format: .camt)
            _ = try await TransactionCSVImportPipeline.prepare(from: request.data, settings: settings, generation: 1)
            return TransactionCSVImportReview(rows: [], sessionGeneration: 1)
        }
        let coordinator = TransactionCSVImportCoordinator()
        for (value, replacement, field) in [
            ("9.50", "invalid", "amount"), ("DBIT", "invalid", "debit or credit"), ("2026-01-03", "2026-02-29", "date"),
            ("9.50", "9.50</Amt><Amt Ccy=\"USD\">1.00", "amount"),
            ("DBIT", "DBIT</CdtDbtInd><CdtDbtInd>CRDT", "debit or credit"),
            ("2026-01-03", "2026-01-03</Dt><Dt>2026-01-04", "date"),
        ] {
            let invalid = entry.replacingOccurrences(of: value, with: replacement)
            try Data("<Document>\(entry)\(invalid)<Ntry/></Document>".utf8).write(to: file)
            await coordinator.load(contentsOf: file, accountID: "checking", budgetID: "group-1", repository: repo)
            let message = try #require(coordinator.failureMessage)
            #expect(message.contains("Transaction 2") && message.contains(field) && message.contains("Nothing was imported"))
            #expect(!coordinator.canSubmit && repo.applyRequests.isEmpty)
        }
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

    // Oracle gap: an unrepresentable amount must block the entire local review.
    @Test(arguments: [TransactionImportFormat.csv, .qif, .ofx, .qfx, .camt])
    func unsafeAmountCannotBeSubmitted(format: TransactionImportFormat) async throws {
        let huge = "92233720368547758.08"
        let file = switch format {
        case .csv: "Date,Payee,Amount\n2026-12-15,Giant,-\(huge)\n"
        case .qif: "!Type:Bank\nD12/15/2026\nT-1.00\nPGiant\n^\n"
        case .ofx, .qfx:
            "<OFX><BANKMSGSRSV1><STMTTRNRS><STMTRS><BANKTRANLIST><STMTTRN><DTPOSTED>20261215</DTPOSTED>"
                + "<TRNAMT>-\(huge)</TRNAMT></STMTTRN></BANKTRANLIST></STMTRS></STMTTRNRS></BANKMSGSRSV1></OFX>"
        case .camt:
            "<Document><Ntry><Amt Ccy=\"USD\">\(huge)</Amt><CdtDbtInd>DBIT</CdtDbtInd>"
                + "<BookgDt><Dt>2026-12-15</Dt></BookgDt></Ntry></Document>"
        }
        let settings = ImportSettings(multiplier: format == .qif ? huge : "", format: format)
        await #expect(throws: TransactionCSVImportError.self) {
            _ = try await TransactionCSVImportPipeline.prepare(from: Data(file.utf8), settings: settings, generation: 1)
        }
    }

    // Oracle gap: local review limit and recovery without picking the file again.
    @Test func laterStartDateBringsFileWithinReviewLimit() async throws {
        var data = csv(rows: 2_500)
        data.append(Data("2026-09-26,Older,1.00\n".utf8))
        do {
            _ = try await TransactionCSVImportPipeline.prepare(from: data, settings: .init(), generation: 7)
            Issue.record("Expected settings for 2,501 transactions")
        } catch TransactionCSVImportError.needsSettings(let configuration) {
            let editor = TransactionCSVSettingsEditor(configuration: configuration)
            let message = try #require(editor.message(isPrivacyModeEnabled: false))
            #expect(message.contains("2,501") && message.contains("Import up to 2,500 at a time"))
            editor.startDateEnabled = true
            editor.startDate = try #require(ActualDateOnly.noonDate(fromDayID: "2026-09-27"))
            #expect(editor.canReview)
            let result = try await TransactionCSVImportPipeline.prepare(from: data, settings: editor.settings, generation: 7)
            #expect(result.rows.count == 2_500)
        }
    }

    @Test func capsMatchTheDecision() {
        #expect(TransactionCSVImportLimits.maxFileBytes == 10 * 1_024 * 1_024)
        #expect(TransactionCSVImportLimits.maxRows == 2_500)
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
