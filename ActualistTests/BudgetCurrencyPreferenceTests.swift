import Foundation
import Testing
@testable import Actualist

@MainActor
struct BudgetCurrencyPreferenceTests {
    @Test func missingPreferencesTableUsesCurrencyNeutralDisplay() async throws {
        let fixtureURL = try LocalFirstActualStoreTests().makeSQLiteFixture()
        let database = try await TestDatabaseFixtures.openedDatabase(at: fixtureURL)
        let currency = try await BudgetCurrencySQL.fetchBudgetCurrency(in: database)
        #expect(currency == .none)
    }

    @Test func readsYenAndHideFractionFromPreferences() async throws {
        let fixtureURL = try LocalFirstActualStoreTests().makeSQLiteFixture(extraSQL: """
            CREATE TABLE preferences (id TEXT PRIMARY KEY, value TEXT);
            INSERT INTO preferences VALUES ('defaultCurrencyCode', 'jpy');
            INSERT INTO preferences VALUES ('hideFraction', 'true');
            """)
        let database = try await TestDatabaseFixtures.openedDatabase(at: fixtureURL)
        let currency = try await BudgetCurrencySQL.fetchBudgetCurrency(in: database)
        #expect(currency.code == "JPY")
        #expect(currency.displayDecimalPlaces == 0)
        #expect(currency.hideFraction)
    }

    @Test(arguments: [
        ("comma-dot", ActualNumberFormat.commaDot), ("dot-comma", .dotComma), ("space-comma", .spaceComma),
        ("apostrophe-dot", .apostropheDot), ("comma-dot-in", .commaDotIn), ("nonsense", .commaDot)
    ])
    func readsTheNumberFormatPreference(stored: String, expected: ActualNumberFormat) async throws {
        let fixtureURL = try LocalFirstActualStoreTests().makeSQLiteFixture(extraSQL: """
            CREATE TABLE preferences (id TEXT PRIMARY KEY, value TEXT);
            INSERT INTO preferences VALUES ('numberFormat', '\(stored)');
            """)
        let database = try await TestDatabaseFixtures.openedDatabase(at: fixtureURL)
        #expect(try await BudgetCurrencySQL.fetchBudgetCurrency(in: database).numberFormat == expected)
    }

    @Test func absentNumberFormatPreferenceReadsAsCommaDot() async throws {
        let fixtureURL = try LocalFirstActualStoreTests().makeSQLiteFixture(extraSQL: """
            CREATE TABLE preferences (id TEXT PRIMARY KEY, value TEXT);
            INSERT INTO preferences VALUES ('hideFraction', 'false');
            """)
        let database = try await TestDatabaseFixtures.openedDatabase(at: fixtureURL)
        #expect(try await BudgetCurrencySQL.fetchBudgetCurrency(in: database).numberFormat == .commaDot)
    }

    @Test func launchSnapshotKeepsTheNumberFormatAndReadsOlderSnapshots() throws {
        let currency = BudgetCurrency.catalog(code: "EUR", hideFraction: true, numberFormat: .apostropheDot)
        let snapshot = BudgetLaunchSnapshot.Currency(currency)
        let data = try JSONEncoder().encode(snapshot)
        #expect(try JSONDecoder().decode(BudgetLaunchSnapshot.Currency.self, from: data).budgetCurrency == currency)
        let older = Data(#"{"code":"EUR","decimalPlaces":2,"hideFraction":true}"#.utf8)
        #expect(try JSONDecoder().decode(BudgetLaunchSnapshot.Currency.self, from: older).budgetCurrency.numberFormat == .commaDot)
    }

    @Test func emptyCurrencyCodeUsesCurrencyNeutralDisplay() async throws {
        let fixtureURL = try LocalFirstActualStoreTests().makeSQLiteFixture(extraSQL: """
            CREATE TABLE preferences (id TEXT PRIMARY KEY, value TEXT);
            INSERT INTO preferences VALUES ('defaultCurrencyCode', '');
            """)
        let database = try await TestDatabaseFixtures.openedDatabase(at: fixtureURL)
        #expect(try await BudgetCurrencySQL.fetchBudgetCurrency(in: database) == .none)
    }

    @Test func templateEngineStoresYenAmountsWithTwoImpliedDecimals() throws {
        let engine = BudgetTemplateEngine(currency: .jpy)
        #expect(try engine.amountToMinorUnits(1_234) == 123_400)
        #expect(try engine.amountToMinorUnits(12.34) == 1_234)
    }

    @Test func ruleAmountRoundTripsYenAndDollars() throws {
        let yen = try #require(RuleEditorDraftState.amountValue(fromText: "1234", currency: .jpy))
        #expect(RuleEditorDraftState.amountEditText(yen, currency: .jpy) == "1,234")
        #expect(RuleEditorDraftState.minorUnits(in: yen) == 123_400)

        let dollars = try #require(RuleEditorDraftState.amountValue(fromText: "12.34", currency: .usd))
        #expect(RuleEditorDraftState.minorUnits(in: dollars) == 1_234)
    }

    @Test func shortcutMoneyUsesBudgetScaleNotDeviceLocale() throws {
        #expect(try ShortcutMoney.minorUnits(from: Decimal(1_234), currency: .jpy) == 123_400)
        #expect(try ShortcutMoney.minorUnits(from: Decimal(string: "12.34")!, currency: .usd) == 1_234)
        let yen = ShortcutMoney.intentAmount(minorUnits: 123_400, currency: .jpy)
        #expect(yen.amount == Decimal(1_234))
        #expect(yen.currencyCode == "JPY")
    }

    @Test func privacySamplesFollowCurrencyScale() {
        let yen = PrivacyDisplay.amount(1, seed: "transaction", currency: .jpy)
        #expect(yen == PrivacyDisplay.amount(1, seed: "transaction", currency: .jpy))
        // Stored with two implied decimals, shown as whole yen.
        #expect((400...90_000).contains(abs(yen)))
        #expect(abs(yen) % 100 == 0)

        let dollars = PrivacyDisplay.amount(1, seed: "transaction", currency: .usd)
        #expect(abs(dollars) >= 400)
        #expect(abs(dollars) % 100 == dollars.magnitude % 100)
    }
}
