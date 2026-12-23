import Testing
@testable import Actualist

struct ShortcutTextImportParserTests {
    struct Case: Sendable {
        let text: String
        let currency: BudgetCurrency
        let expected: Result<ShortcutTextImportParse, ShortcutsError>

        init(
            _ text: String, _ amount: Int, _ payee: String? = nil, _ account: String? = nil,
            to destination: String? = nil, direction: ShortcutTransactionDirection = .spend,
            category: String? = nil, currency: BudgetCurrency = .usd
        ) {
            self.text = text
            self.currency = currency
            expected = .success(.init(
                amountMinorUnits: amount, direction: destination == nil ? direction : .transfer,
                payeeText: payee, accountText: account, destinationAccountText: destination,
                categoryText: category, notes: nil, date: nil
            ))
        }

        init(_ text: String, error: ShortcutsError, currency: BudgetCurrency = .usd) {
            self.text = text
            self.currency = currency
            expected = .failure(error)
        }
    }

    static let spaceComma = BudgetCurrency.catalog(code: "USD", numberFormat: .spaceComma)
    static let dotComma = BudgetCurrency.catalog(code: "USD", numberFormat: .dotComma)
    static let apostropheDot = BudgetCurrency.catalog(code: "USD", numberFormat: .apostropheDot)
    static let commaDotIn = BudgetCurrency.catalog(code: "USD", numberFormat: .commaDotIn)

    static let cases: [Case] = [
        .init("spent £12 at Cafe in Card 2", 1_200, "Cafe", "Card 2"),
        .init("spent $5 200 Degrees in Checking", 500, "200", "Checking"),
        .init("12.50.00", error: .amountInvalid),
        .init("$12.50.", 1_250),
        .init("12.50,", 1_250),
        .init("(12.50)", 1_250),
        .init("12.50€", 1_250),
        .init("12.50USD", 1_250),
        .init("£12", 1_200),
        .init("-$5", 500),
        .init("$-5", -500),
        .init("USD 12", 1_200),
        .init("$1,250", 125_000),
        .init("-12.50", -1_250),
        .init("coffee 12.50", 1_250, "coffee"),
        .init("7-Eleven 12.50", error: .amountInvalid),
        .init("Pier 1 20", 100, "Pier", category: "20"),
        .init("5 Guys 12", 500, "Guys", category: "12"),
        .init("2026-04-01 coffee 12.50", 1_250, "coffee"),
        .init("12:30 coffee 12.50", error: .amountInvalid),
        .init("12/23 10.00", error: .amountInvalid),
        .init("coffee 5 200 Main St", 500, "coffee", "Main", category: "200"),
        .init("12-5 coffee", error: .amountInvalid),
        .init("12,50", 1_250),
        .init("1.250,75", 125_075, currency: dotComma),
        .init("spent 5 at 5 Guys in Card 5", 500, "5 Guys", "Card 5"),
        .init("transfer: 50", error: .textImportTransferIncomplete),
        .init("transfer USD 50 in Checking", error: .textImportTransferIncomplete),
        .init("1,250", 125_000),
        .init("1 250", 100, "250"),
        .init("spent 5 at Transfer Station", 500, "Transfer Station"),
        .init("transfer 50", error: .textImportTransferIncomplete),
        .init("1,25,0", error: .amountInvalid),
        .init("transfer £50 from Checking to Savings", 5_000, nil, "Checking", to: "Savings"),
        .init("transfer nope from Checking to Savings", error: .amountInvalid),
        .init("12.567", 1_257),
        .init("1,250", 125, currency: dotComma),
        .init("$12.50 coffee", 1_250, "coffee"),
        .init("12.50 at Starbucks", 1_250, "Starbucks"),
        .init("Coffee 12.50", 1_250, "Coffee"),
        .init("spent 12.50 on coffee in Checking", 1_250, "coffee", "Checking"),
        .init("received 200 paycheck", 20_000, "paycheck", direction: .inflow),
        .init("12.50 coffee Groceries Checking", 1_250, "coffee", "Checking", category: "Groceries"),
        .init("transfer 50 from Checking to Savings", 5_000, nil, "Checking", to: "Savings"),
        .init("coffee at Starbucks", error: .textImportAmountMissing),
        .init("SPENT $12.5 ON Coffee", 1_250, "Coffee"),
        .init("12.50 at Starbucks Reserve", 1_250, "Starbucks Reserve"),
        .init("   ", error: .textImportAmountMissing),
        .init("got 15 paycheck", 1_500, "paycheck", direction: .inflow),
        .init("inflow 20 bonus", 2_000, "bonus", direction: .inflow),
        .init("spend 8 snacks", 800, "snacks"),
        .init("$1,250.50 coffee", 125_050, "coffee"),
        .init("spent 9 on coffee in Checking Extra", 900, "coffee", "Checking Extra"),
        .init("2026-04-01 - 12,50 at Cafe", 1_250, "Cafe", category: "-"),
        .init("TRANSFER 12,50 from Checking", error: .textImportTransferIncomplete),
        .init("transfer from Checking to Savings 5", error: .textImportTransferIncomplete),
        .init("transfer to Savings 50", error: .textImportTransferIncomplete),
        .init("transfer 50-5 from Checking to Savings", error: .amountInvalid),
        .init("transfer 12 34 from Checking to Savings", error: .amountInvalid),
        .init("transfer 12.3'4 from Checking to Savings", error: .amountInvalid),
        .init("transfer 9999999999999999 from Checking to Savings", error: .amountInvalid),
        .init("transfer 0 from Checking to Savings", error: .amountInvalid),
        .init("transfer -5 from Checking to Savings", error: .amountInvalid),
        .init("transfer -$5 from Checking to Savings", error: .amountInvalid),
        .init("transfer $-5 from Checking to Savings", error: .amountInvalid),
        .init("transfer 12.50.00 from Checking to Savings", error: .amountInvalid),
        .init("12,50 coffee", 1_250, "coffee"),
        .init("transfer 12,50 from Checking to Savings", 1_250, nil, "Checking", to: "Savings"),
        .init("1,250 coffee", 125_000, "coffee"),
        .init("transfer 1,250 from Checking to Savings", 125_000, nil, "Checking", to: "Savings"),
        .init("$1,250.75 coffee", 125_075, "coffee"),
        .init("transfer $1,250.75 from Checking to Savings", 125_075, nil, "Checking", to: "Savings"),
        .init("12.567 coffee", 1_257, "coffee"),
        .init("transfer 12.567 from Checking to Savings", 1_257, nil, "Checking", to: "Savings"),
        .init("12,50 coffee", 1_250, "coffee", currency: dotComma),
        .init("transfer 12,50 from Checking to Savings", 1_250, nil, "Checking", to: "Savings", currency: dotComma),
        .init("1.250,75 coffee", 125_075, "coffee", currency: dotComma),
        .init("transfer 1.250,75 from Checking to Savings", 125_075, nil, "Checking", to: "Savings", currency: dotComma),
        .init("12,50 coffee", 1_250, "coffee", currency: spaceComma),
        .init("transfer 12,50 from Checking to Savings", 1_250, nil, "Checking", to: "Savings", currency: spaceComma),
        .init("1 250,75 coffee", 125_075, "coffee", currency: spaceComma),
        .init("transfer 1 250,75 from Checking to Savings", 125_075, nil, "Checking", to: "Savings", currency: spaceComma),
        .init("12,50 coffee", 1_250, "coffee", currency: apostropheDot),
        .init("transfer 12,50 from Checking to Savings", 1_250, nil, "Checking", to: "Savings", currency: apostropheDot),
        .init("1’250.75 coffee", 125_075, "coffee", currency: apostropheDot),
        .init("transfer 1’250.75 from Checking to Savings", 125_075, nil, "Checking", to: "Savings", currency: apostropheDot),
        .init("12,50 coffee", 1_250, "coffee", currency: commaDotIn),
        .init("transfer 12,50 from Checking to Savings", 1_250, nil, "Checking", to: "Savings", currency: commaDotIn),
        .init(".50", 50),
        .init(",50", 50),
        .init("$.50", 50),
        .init("-.50", 50),
        .init(".500", error: .amountInvalid),
        .init(".50.00", error: .amountInvalid),
        .init("..50", error: .amountInvalid),
        .init("x.50", error: .amountInvalid),
        .init("5+6", error: .amountInvalid),
        .init("usd 12", 1_200, "usd"),
        .init("1'234", 123_400, currency: apostropheDot),
        .init("12 345 678,50", 1_234_567_850, currency: spaceComma),
        .init("12,50", 1_250, currency: dotComma),
        .init("1,23,456.78", 12_345_678, currency: commaDotIn),
        .init("spent $5 200 Degrees in Checking", 520_000, "Degrees", "Checking", currency: spaceComma),
        .init("spent at Joe$5 in Checking", error: .amountInvalid),
        .init("spent at CVS$5 in Checking", error: .amountInvalid),
        .init("spent at KFC$5 in Checking", error: .amountInvalid),
        .init("spent at Cafe in Travel € 12.50", 1_250, "Cafe", "Travel €"),
        .init("spent at Cafe in Travel US$ 12.50", 1_250, "Cafe", "Travel US$"),
        .init("spent at Cafe in Travel R$ 12.50", 1_250, "Cafe", "Travel R$"),
        .init("spent at Cafe in Transfer USD 12.50", 1_250, "Cafe", "Transfer USD"),
        .init("in Checking received 50", 5_000, nil, "Checking", direction: .inflow),
        .init("2026-04-01 transfer USD 50 from A to B", 5_000, nil, "A", to: "B"),
        .init("spent at Cafe in Travel USD 12.50", 1_250, "Cafe", "Travel USD"),
        .init("spent $5\n200 Degrees in Checking", 500, "200", "Checking", currency: spaceComma),
        .init("spent $5\t200 Degrees in Checking", 500, "200", "Checking", currency: spaceComma),
        .init("spent 80000000000000.01 at Cafe in Checking", 8_000_000_000_000_002, "Cafe", "Checking"),
        .init("spent US$12 at Cafe in Checking", 1_200, "Cafe", "Checking"),
        .init("spent A$12.50 at Cafe in Checking", 1_250, "Cafe", "Checking"),
        .init("spent −12.50 at Cafe in Checking", -1_250, "Cafe", "Checking"),
        .init("spent at 一蘭 in Checking 12.50", 1_250, "一蘭", "Checking"),
        .init("spent 12.999 at Cafe in Checking", 1_300, "Cafe", "Checking"),
        .init("transfer - 12 in Checking", error: .textImportTransferIncomplete),
        .init("2026-04-01 transfer 12 from A to Vault 2026-02-01", 1_200, nil, "A", to: "Vault 2026-02-01"),
        .init("Card ending 1234: $12.50 at Cafe", error: .amountInvalid),
        .init("Card ending 1234 $12.50 at Cafe", 123_400, "Cafe", "ending", category: "Card"),
        .init("Card ending 1234 $12.50", 123_400, "Card", "$12.50", category: "ending"),
        .init("spent 12.50 at Forgotten Cafe in Checking", 1_250, "Forgotten Cafe", "Checking"),
        .init("spent 12.50 at Forgotten Cafe", 1_250, "Forgotten Cafe"),
        .init("US$12", 1_200),
        .init("A$12.50", 1_250),
        .init("R$ 12", 1_200),
        .init("12.50 USD at Cafe", 1_250, "Cafe"),
        .init("£12.50/£3 tip", error: .amountInvalid),
        .init("−12.50", -1_250),
        .init("12.999", 1_300),
        .init("1,500", 150_000, currency: .jpy),
        .init("1\u{00A0}500", 150_000, currency: spaceComma),
        .init("1\u{202F}500", 150_000, currency: spaceComma),
        .init("１２.５０", error: .amountInvalid),
        .init("١٢.٥٠", error: .amountInvalid),
        .init("spent 12 at 🍜 in Checking", 1_200, "🍜", "Checking"),
        .init("spent 12 at transfer in Checking", 1_200, "transfer", "Checking"),
        .init("transfer 12 from From Here 5 to To There 2", 1_200, nil, "From Here 5", to: "To There 2"),
        .init("transfer 12 from Card from 2026-01-02 to Vault to 2026-02-01", 1_200, nil, "Card from 2026-01-02", to: "Vault to 2026-02-01"),
        .init("transfer −12 from A to B", error: .amountInvalid),
        .init("transfer − 12 in Checking", error: .textImportTransferIncomplete),
        .init("transfer + 12 in Checking", error: .textImportTransferIncomplete),
        .init("transfer USD 12 from A to B", 1_200, nil, "A", to: "B"),
        .init("transfer\t12 from Travel\tUSD to Vault\nSavings", 1_200, nil, "Travel USD", to: "Vault Savings"),
        .init("transfer 5\n200 from A to B", error: .amountInvalid, currency: spaceComma),
        .init("spent ABCD$12 at Cafe", error: .amountInvalid),
        .init("spent USD12 at Cafe in Travel USD", 1_200, "Cafe", "Travel USD"),
        .init("spent 12.50 USD at Cafe in Travel USD", 1_250, "Cafe", "Travel USD"),
        .init("spent 12.50 at Cafe in Travel USD", 1_250, "Cafe", "Travel USD"),
        .init("spent 12.50 at Cafe in Travel USD 5", 1_250, "Cafe", "Travel USD 5")
    ]

    @Test(arguments: cases)
    func parse(_ input: Case) throws {
        switch input.expected {
        case let .success(expected):
            let parsed = try ShortcutTextImportParser.parse(input.text, currency: input.currency)
            #expect(parsed == expected)
        case let .failure(error):
            #expect(throws: error) {
                try ShortcutTextImportParser.parse(input.text, currency: input.currency)
            }
        }
    }
}
