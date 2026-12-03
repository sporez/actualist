import Foundation
import GRDB
import Testing
@testable import Actualist

/// The names the payee oracle's budget does not cover: the one rules are
/// evaluated with, which is not Actual's display name, and schedules.
@MainActor
struct PayeeDisplayNameVariantTests {
    @Test func ruleInputKeepsTheStoredNameThenAnyAccountName() {
        #expect(PayeeDisplayName.ruleInput(storedName: "Nickname", transferAccountName: "Savings") == "Nickname")
        #expect(PayeeDisplayName.ruleInput(storedName: "", transferAccountName: "Gone") == "Gone")
        #expect(PayeeDisplayName.ruleInput(storedName: "", transferAccountName: nil) == "")
    }

    @Test func schedulesShowTheListedNameAndKeepTheStoredOneForPosting() async throws {
        let schedules = ScheduleAdvancementTests()
        let fixture = try schedules.makeDatabase(
            extraSQL: ScheduleAdvancementTests.schemaSQL + """
                CREATE TABLE payee_mapping (id TEXT PRIMARY KEY, targetId TEXT);
                INSERT INTO accounts VALUES ('savings', 'Savings', 0, 0, 0, 3);
                INSERT INTO payees VALUES ('xfer', 'Nickname', 'savings', 0);
                INSERT INTO payee_mapping VALUES ('xfer', 'xfer');
                """ + schedules.scheduleInsertSQL(
                    scheduleID: "move",
                    conditions: #"[{"op":"is","field":"description","value":"xfer"},{"op":"is","field":"date","value":"2026-11-15"}]"#,
                    actions: #"[{"op":"link-schedule","value":"move"}]"#,
                    nextDayID: "2026-11-15"
                )
        )
        let loaded = try await ScheduleSQL.fetchSchedules(
            budgetID: "budget", today: "2026-11-15", in: fixture.database
        )
        let payee = try #require(loaded.detail(id: "move")?.payee)

        #expect(payee.displayName == "Savings")
        #expect(payee.name == "Nickname")
    }
}
