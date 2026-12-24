import XCTest
@testable import LedgerCore

let today = Day(2025, 1, 15)

func d(_ text: String) -> Decimal { Decimal(plain: text)! }

/// A small ledger for one test, in the shape of the Rails suite's `LedgerTestingHelper`.
struct Fixture {
    var book = Book(currency: "USD")
    private var clock = 0.0

    mutating func account(_ kind: AccountKind = .depository, name: String = "Test", currency: String = "USD", id: String = newID()) -> Account {
        let account = Account(id: id, name: name, kind: kind, currency: currency)
        book.accounts.put(account)
        return account
    }

    @discardableResult
    mutating func transaction(_ account: Account, _ day: Day, _ amount: Decimal, currency: String? = nil, name: String = "Transaction",
                              category: LedgerCore.Category? = nil, kind: TransactionKind = .standard, excluded: Bool = false) -> Entry {
        clock += 1
        let entry = Entry(accountID: account.id, date: day, name: name, amount: amount, currency: currency ?? account.currency, excluded: excluded,
                          createdAt: clock, payload: .transaction(TransactionInfo(categoryID: category?.id, kind: kind)))
        book.entries.put(entry)
        return entry
    }

    mutating func trade(_ account: Account, _ day: Day, _ ticker: String, _ quantity: Decimal, _ price: Decimal) {
        clock += 1
        let security = try! book.security(ticker: ticker)
        book.entries.put(Entry(accountID: account.id, date: day, name: "Trade", amount: quantity * price, currency: account.currency, createdAt: clock,
                               payload: .trade(TradeInfo(securityID: security.id, quantity: quantity, price: price))))
    }

    mutating func valuation(_ account: Account, _ day: Day, _ amount: Decimal, _ kind: ValuationKind) {
        clock += 1
        book.entries.put(Entry(accountID: account.id, date: day, name: "Valuation", amount: amount, currency: account.currency, createdAt: clock, payload: .valuation(kind)))
    }

    mutating func price(_ ticker: String, _ day: Day, _ price: Decimal) {
        let security = try! book.security(ticker: ticker)
        book.prices.put(SecurityPrice(securityID: security.id, date: day, price: price, currency: "USD"))
    }

    mutating func rate(_ from: String, _ to: String, _ day: Day, _ rate: String) {
        book.rates.put(ExchangeRate(from: from, to: to, date: day, rate: d(rate)))
    }

    var snapshot: Snapshot { Snapshot(book: book, today: today) }

    func balances(_ account: Account, holdings: [Holding] = []) -> [DailyBalance] {
        LedgerEngine.balances(account: account, entries: LedgerEngine.chronological(book.entries.all.filter { $0.accountID == account.id }),
                              holdings: holdings, rates: RateTable(book.rates.all), today: today)
    }
}

/// Expected values of one day; everything left out must be zero.
struct Expected {
    var day: Day
    var start: (cash: Decimal, nonCash: Decimal)
    var end: (cash: Decimal, nonCash: Decimal)
    var cashIn: Decimal = 0, cashOut: Decimal = 0, nonCashIn: Decimal = 0, nonCashOut: Decimal = 0
    var market: Decimal = 0, cashAdjustment: Decimal = 0, nonCashAdjustment: Decimal = 0
}

func assertBalances(_ actual: [DailyBalance], _ expected: [Expected], isAsset: Bool = true, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(actual.map(\.date), expected.map(\.day), file: file, line: line)
    for (a, e) in zip(actual, expected) {
        let day = "\(e.day)"
        XCTAssertEqual(a.startCash, e.start.cash, "start cash \(day)", file: file, line: line)
        XCTAssertEqual(a.startNonCash, e.start.nonCash, "start non-cash \(day)", file: file, line: line)
        XCTAssertEqual(a.endCash, e.end.cash, "end cash \(day)", file: file, line: line)
        XCTAssertEqual(a.endNonCash, e.end.nonCash, "end non-cash \(day)", file: file, line: line)
        XCTAssertEqual(a.cashInflows, e.cashIn, "cash in \(day)", file: file, line: line)
        XCTAssertEqual(a.cashOutflows, e.cashOut, "cash out \(day)", file: file, line: line)
        XCTAssertEqual(a.nonCashInflows, e.nonCashIn, "non-cash in \(day)", file: file, line: line)
        XCTAssertEqual(a.nonCashOutflows, e.nonCashOut, "non-cash out \(day)", file: file, line: line)
        XCTAssertEqual(a.marketChange, e.market, "market \(day)", file: file, line: line)
        XCTAssertEqual(a.cashAdjustment, e.cashAdjustment, "cash adjustment \(day)", file: file, line: line)
        XCTAssertEqual(a.nonCashAdjustment, e.nonCashAdjustment, "non-cash adjustment \(day)", file: file, line: line)
    }
}
