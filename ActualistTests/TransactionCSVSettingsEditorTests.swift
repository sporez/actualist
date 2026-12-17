import Foundation
import Testing
@testable import Actualist

@MainActor
struct TransactionCSVSettingsEditorTests {
    // Oracle gap: the modal's interactive layout changes and incomplete split selection.
    @Test func amountLayoutsClearInactiveFieldsAndKeepOtherColumnChoices() async throws {
        let config = try await TransactionCSVImportPipeline.sample(
            from: Data("Date,Payee,Amount,Credit,Direction\n2026-03-04,Market,12,,OUT\n".utf8),
            settings: ImportSettings(), generation: 1
        )
        let editor = TransactionCSVSettingsEditor(configuration: config)
        editor.selectColumn(1, for: .notes)
        editor.setAmountMode(.split)
        #expect(editor.selectedColumn(for: .amount) == nil)
        #expect(editor.selectedColumn(for: .outflow) == 2)
        editor.selectColumn(nil, for: .outflow)
        #expect(editor.amountMode == .split && !editor.canReview)
        editor.selectColumn(3, for: .inflow)
        #expect(editor.canReview)

        editor.setAmountMode(.inOut)
        editor.selectColumn(4, for: .inOut)
        editor.outValue = "OUT"
        #expect(editor.settings.inOutMode && editor.settings.outValue == "OUT")
        #expect(editor.selectedColumn(for: .inflow) == nil)
        #expect(editor.selectedColumn(for: .amount) == 2)
        editor.setAmountMode(.single)
        #expect(!editor.settings.inOutMode)
        #expect(editor.selectedColumn(for: .payee) == 1)
        #expect(editor.selectedColumn(for: .notes) == 1)
        editor.setMultiplierEnabled(true)
        editor.setMultiplier("2.1234")
        editor.setMultiplier("2.12345")
        #expect(editor.settings.multiplier == "2.1234")
        editor.setMultiplierEnabled(false)
        #expect(editor.settings.multiplier.isEmpty)

        #expect(editor.mergeExisting && editor.reimportDeleted)
        editor.reimportDeleted = false
        editor.mergeExisting = false
        #expect(!editor.settings.mergeExisting)
        editor.mergeExisting = true
        #expect(editor.settings.mergeExisting && !editor.settings.reimportDeleted)
    }

    // Oracle gap: correcting row 1 in the editor, privacy masking and in-place file refresh.
    @Test func datePreviewAndColumnIdentitiesFollowTheActiveFileOptions() async throws {
        let data = Data("Date,Posted,Amount\nprivate,03/04/2026,12\n".utf8)
        let config = try await TransactionCSVImportPipeline.sample(from: data, settings: ImportSettings(), generation: 1)
        let editor = TransactionCSVSettingsEditor(configuration: config)
        #expect(!editor.canReview)
        editor.selectColumn(1, for: .date)
        #expect(editor.canReview)
        let monthFirst = editor.datePreview(isPrivacyModeEnabled: false)
        editor.setDateFormat(.ddMMyyyy)
        #expect(editor.datePreview(isPrivacyModeEnabled: false) != monthFirst)
        #expect(!editor.datePreview(isPrivacyModeEnabled: true).contains("2026"))
        #expect(editor.columnLabels(isPrivacyModeEnabled: true) == ["Column 1", "Column 2", "Column 3"])

        #expect(!editor.startDateEnabled && editor.settings.startDate == nil)
        editor.startDateEnabled = true
        #expect(editor.settings.startDate == TestLocalDay.today())
        let leapDay = try #require(ActualDateOnly.noonDate(fromDayID: "2024-02-29"))
        editor.startDate = leapDay
        #expect(editor.settings.startDate == "2024-02-29")

        let revised = editor.settings
        editor.skipEndLines = 1
        #expect(editor.settings.mapping == revised.mapping)
        editor.setHeaderRow(false)
        #expect(editor.settings.mapping == .guess && editor.settings.savedDateFormat == nil)
        #expect(editor.isUpdatingSample && !editor.canReview)
        editor.skipEndLines = 0
        editor.setHeaderRow(true)
        #expect(editor.settings == revised && editor.canReview)

        editor.setHeaderRow(false)
        editor.skipStartLines = 1
        editor.updateSample(config)
        #expect(editor.isUpdatingSample)
        let refreshed = try await TransactionCSVImportPipeline.sample(from: data, settings: editor.settings, generation: 1)
        editor.setFlipAmount(true)
        editor.updateSample(refreshed)
        #expect(editor.canReview && editor.settings.flipAmount)
        #expect(editor.selectedColumn(for: .date) == 1)
        #expect(editor.columnLabels(isPrivacyModeEnabled: false).first == "Column 1 (private)")
        #expect(editor.columnLabels(isPrivacyModeEnabled: true).first == "Column 1")
        #expect(editor.startDate == leapDay)
        editor.startDateEnabled = false
        editor.startDate = leapDay
        #expect(!editor.startDateEnabled && editor.settings.startDate == nil)

        editor.skipStartLines = 10
        editor.updateSample(try await TransactionCSVImportPipeline.sample(from: data, settings: editor.settings, generation: 1))
        #expect(!editor.isUpdatingSample && !editor.canReview)
        #expect(editor.message(isPrivacyModeEnabled: true) != nil)

        // QIF supplies its own date, which may come from a later failing
        // record. Correct it without a column picker or another sample read.
        let qifSettings = ImportSettings(savedDateFormat: ImportDateFormat.mmDDyyyy.rawValue, format: .qif)
        let qif = TransactionCSVSettingsEditor(configuration: .init(
            settings: qifSettings, sample: .init(entries: [.init(key: "date", value: "19/01/2026")]),
            problem: "Record 2 has an invalid date 19/01/2026.", sessionGeneration: 1
        ))
        #expect(!qif.canReview)
        #expect(qif.message(isPrivacyModeEnabled: true) == "Check the QIF date format.")
        #expect(!qif.datePreview(isPrivacyModeEnabled: true).contains("2026"))
        qif.setDateFormat(.ddMMyyyy)
        #expect(qif.message(isPrivacyModeEnabled: false) == nil)
        #expect(qif.datePreview(isPrivacyModeEnabled: false).contains("19/01/2026"))
        #expect(!qif.datePreview(isPrivacyModeEnabled: true).contains("2026"))
        qif.swapPayeeAndMemo = true
        qif.setFlipAmount(true)
        #expect(qif.canReview && !qif.isUpdatingSample)
        #expect(qif.settings.mapping == .guess && qif.settings.savedDateFormat == "dd mm yyyy")
        #expect(qif.settings.flipAmount && qif.settings.swapPayeeAndMemo)
        let emptyQIF = TransactionCSVSettingsEditor(configuration: .init(
            settings: qifSettings, sample: nil, problem: nil, sessionGeneration: 1
        ))
        #expect(!emptyQIF.canReview)
        #expect(emptyQIF.message(isPrivacyModeEnabled: false) == "No transactions with both a date and an amount were found.")

        // A statement without a column sample is ready for review.
        for format in [TransactionImportFormat.ofx, .qfx, .camt] {
            let statement = TransactionCSVSettingsEditor(configuration: .init(
                settings: ImportSettings(format: format), sample: nil, problem: nil, sessionGeneration: 1
            ))
            #expect(!statement.hasSample && statement.canReview)
            #expect(statement.message(isPrivacyModeEnabled: true) == nil)
            #expect(!statement.swapPayeeAndMemo)
            if format.isOFX {
                #expect(statement.fallbackMissingPayeeToMemo)
                statement.fallbackMissingPayeeToMemo = false
                #expect(!statement.settings.fallbackMissingPayeeToMemo)
            }
            statement.swapPayeeAndMemo = true
            statement.importNotes = false
            #expect(statement.settings.swapPayeeAndMemo)
            #expect(!statement.settings.importNotes && statement.settings.clearTransactions)
            #expect(!statement.isUpdatingSample && statement.canReview)
        }
    }
}
