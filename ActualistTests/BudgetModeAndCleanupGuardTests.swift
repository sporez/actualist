import Foundation
import Testing
@testable import Actualist

@MainActor
struct BudgetModeAndCleanupGuardTests {
    private let fixtures = LocalFirstActualStoreTests()

    @Test func tombstonedTrackingPreferenceReadsAsEnvelope() async throws {
        let fixtureURL = try fixtures.makeSQLiteFixture(extraSQL: """
            CREATE TABLE preferences (id TEXT PRIMARY KEY, value TEXT, tombstone INTEGER DEFAULT 0);
            INSERT INTO preferences VALUES ('budgetType', 'tracking', 1);
            """)
        let database = try await TestDatabaseFixtures.openedDatabase(at: fixtureURL, localNodeID: "node1")
        #expect(try await database.isTrackingBudget() == false)
    }

    @Test func liveTrackingPreferenceStillReadsAsTracking() async throws {
        let fixtureURL = try fixtures.makeSQLiteFixture(extraSQL: """
            CREATE TABLE preferences (id TEXT PRIMARY KEY, value TEXT, tombstone INTEGER DEFAULT 0);
            INSERT INTO preferences VALUES ('budgetType', 'tracking', 0);
            """)
        let database = try await TestDatabaseFixtures.openedDatabase(at: fixtureURL, localNodeID: "node1")
        #expect(try await database.isTrackingBudget() == true)
    }
}
