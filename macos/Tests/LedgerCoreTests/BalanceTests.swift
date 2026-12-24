import XCTest
@testable import LedgerCore

/// Cases and expected values from test/models/balance/forward_calculator_test.rb.
final class BalanceTests: XCTestCase {
    var f = Fixture()
    override func setUp() { f = Fixture() }

    func testNoEntries() {
        let a = f.account()
        assertBalances(f.balances(a), [Expected(day: today, start: (0, 0), end: (0, 0))])
    }

    func testWithoutOpeningStartsAtZero() {
        let a = f.account()
        f.transaction(a, today - 2, -1000)
        assertBalances(f.balances(a), [
            Expected(day: today - 3, start: (0, 0), end: (0, 0)),
            Expected(day: today - 2, start: (0, 0), end: (1000, 0), cashIn: 1000),
        ])
    }

    func testReconciliationSetsBalance() {
        let a = f.account()
        f.valuation(a, today - 3, 18000, .reconciliation)
        f.transaction(a, today - 2, -1000)
        assertBalances(f.balances(a), [
            Expected(day: today - 3, start: (0, 0), end: (18000, 0), cashAdjustment: 18000),
            Expected(day: today - 2, start: (18000, 0), end: (19000, 0), cashIn: 1000),
        ])
    }

    func testCashAccountsValuations() {
        for kind in [AccountKind.depository, .creditCard, .investment] {
            f = Fixture()
            let a = f.account(kind)
            f.valuation(a, today - 3, 17000, .openingAnchor)
            f.valuation(a, today - 2, 18000, .reconciliation)
            assertBalances(f.balances(a), [
                Expected(day: today - 3, start: (17000, 0), end: (17000, 0)),
                Expected(day: today - 2, start: (17000, 0), end: (18000, 0), cashAdjustment: 1000),
            ])
        }
    }

    func testNonCashAccountsValuations() {
        for kind in [AccountKind.property, .loan] {
            f = Fixture()
            let a = f.account(kind)
            f.valuation(a, today - 3, 17000, .openingAnchor)
            f.valuation(a, today - 2, 18000, .reconciliation)
            assertBalances(f.balances(a), [
                Expected(day: today - 3, start: (0, 17000), end: (0, 17000)),
                Expected(day: today - 2, start: (0, 17000), end: (0, 18000), nonCashAdjustment: 1000),
            ])
        }
    }

    func testDepositoryTransactions() {
        let a = f.account()
        f.valuation(a, today - 5, 20000, .openingAnchor)
        f.transaction(a, today - 4, -500)
        f.transaction(a, today - 2, 100)
        assertBalances(f.balances(a), [
            Expected(day: today - 5, start: (20000, 0), end: (20000, 0)),
            Expected(day: today - 4, start: (20000, 0), end: (20500, 0), cashIn: 500),
            Expected(day: today - 3, start: (20500, 0), end: (20500, 0)),
            Expected(day: today - 2, start: (20500, 0), end: (20400, 0), cashOut: 100),
        ])
    }

    func testCreditCardTransactionsAreInverse() {
        let a = f.account(.creditCard)
        f.valuation(a, today - 5, 1000, .openingAnchor)
        f.transaction(a, today - 4, -500)
        f.transaction(a, today - 2, 100)
        assertBalances(f.balances(a), [
            Expected(day: today - 5, start: (1000, 0), end: (1000, 0)),
            Expected(day: today - 4, start: (1000, 0), end: (500, 0), cashIn: 500),
            Expected(day: today - 3, start: (500, 0), end: (500, 0)),
            Expected(day: today - 2, start: (500, 0), end: (600, 0), cashOut: 100),
        ])
    }

    func testTransactionsAndReconciliations() {
        let a = f.account()
        f.valuation(a, today - 4, 20000, .openingAnchor)
        f.transaction(a, today - 3, -5000)
        f.valuation(a, today - 2, 17000, .reconciliation)
        f.transaction(a, today - 1, -500)
        assertBalances(f.balances(a), [
            Expected(day: today - 4, start: (20000, 0), end: (20000, 0)),
            Expected(day: today - 3, start: (20000, 0), end: (25000, 0), cashIn: 5000),
            Expected(day: today - 2, start: (25000, 0), end: (17000, 0), cashAdjustment: -8000),
            Expected(day: today - 1, start: (17000, 0), end: (17500, 0), cashIn: 500),
        ])
    }

    func testForeignTransactionsConvert() {
        let a = f.account()
        f.valuation(a, today - 4, 100, .openingAnchor)
        f.transaction(a, today - 3, -100)
        f.transaction(a, today - 2, -300)
        f.transaction(a, today - 1, -500, currency: "EUR")
        f.rate("EUR", "USD", today - 1, "1.2")
        assertBalances(f.balances(a), [
            Expected(day: today - 4, start: (100, 0), end: (100, 0)),
            Expected(day: today - 3, start: (100, 0), end: (200, 0), cashIn: 100),
            Expected(day: today - 2, start: (200, 0), end: (500, 0), cashIn: 300),
            Expected(day: today - 1, start: (500, 0), end: (1100, 0), cashIn: 600),
        ])
    }

    func testLoanPaymentsReducePrincipal() {
        let a = f.account(.loan)
        f.valuation(a, today - 2, 20000, .openingAnchor)
        f.transaction(a, today - 1, -2000)
        assertBalances(f.balances(a), [
            Expected(day: today - 2, start: (0, 20000), end: (0, 20000)),
            Expected(day: today - 1, start: (0, 20000), end: (0, 18000), nonCashIn: 2000),
        ])
    }

    func testOtherNonCashAccountsIgnoreTransactions() {
        for kind in [AccountKind.property, .vehicle, .otherAsset, .otherLiability] {
            f = Fixture()
            let a = f.account(kind)
            f.valuation(a, today - 3, 500_000, .openingAnchor)
            f.transaction(a, today - 2, -50000)
            assertBalances(f.balances(a), [
                Expected(day: today - 3, start: (0, 500_000), end: (0, 500_000)),
                Expected(day: today - 2, start: (0, 500_000), end: (0, 500_000)),
            ])
        }
    }

    private func holding(_ day: Day, _ price: Decimal) -> Holding { Holding(securityID: "AAPL", date: day, quantity: 10, price: price) }

    func testInvestmentTradesAndMarketChange() {
        let a = f.account(.investment)
        f.valuation(a, today - 3, 5000, .openingAnchor)
        f.trade(a, today - 1, "AAPL", 10, 100)
        assertBalances(f.balances(a, holdings: [holding(today - 1, 100), holding(today, 110)]), [
            Expected(day: today - 3, start: (5000, 0), end: (5000, 0)),
            Expected(day: today - 2, start: (5000, 0), end: (5000, 0)),
            Expected(day: today - 1, start: (5000, 0), end: (4000, 1000), cashOut: 1000, nonCashIn: 1000),
            Expected(day: today, start: (4000, 1000), end: (4000, 1100), market: 100),
        ])
    }

    func testInvestmentValuationOverridesCash() {
        let a = f.account(.investment)
        f.valuation(a, today - 2, 5000, .openingAnchor)
        f.valuation(a, today - 1, 10000, .reconciliation)
        assertBalances(f.balances(a, holdings: [holding(today - 3, 100), holding(today - 2, 100), holding(today - 1, 110), holding(today, 120)]), [
            Expected(day: today - 2, start: (4000, 1000), end: (4000, 1000)),
            Expected(day: today - 1, start: (4000, 1000), end: (8900, 1100), market: 100, cashAdjustment: 4900),
            Expected(day: today, start: (8900, 1100), end: (8900, 1200), market: 100),
        ])
    }

    /// The parts of every day must add up, on a ledger with every kind of account.
    func testPartsAddUpOnDemoData() throws {
        let snapshot = Snapshot(book: try DemoData.book(today: today), today: today)
        for account in snapshot.book.accounts.all {
            let sign: Decimal = account.isAsset ? 1 : -1
            var previous: DailyBalance?
            for b in snapshot.balances[account.id]! {
                XCTAssertEqual(b.startCash + (b.cashInflows - b.cashOutflows) * sign + b.cashAdjustment, b.endCash, "\(account.name) \(b.date)")
                let nonCash = b.startNonCash + (b.nonCashInflows - b.nonCashOutflows) * sign + b.marketChange + b.nonCashAdjustment
                XCTAssertEqual(nonCash, b.endNonCash, "\(account.name) \(b.date)")
                XCTAssertEqual(b.steps(account.kind).reduce(b.start) { $0 + $1.amount }, b.end, "\(account.name) \(b.date)")
                if let previous {
                    XCTAssertEqual(previous.end, b.start)
                    XCTAssertEqual(previous.date + 1, b.date)
                }
                previous = b
            }
        }
    }
}

/// Cases from test/models/holding/forward_calculator_test.rb.
final class HoldingTests: XCTestCase {
    var f = Fixture()
    override func setUp() { f = Fixture() }

    private func values(_ a: Account, _ ticker: String) -> [[Decimal]] {
        let id = f.book.securities.all.first { $0.ticker == ticker }!.id
        return f.snapshot.holdings[a.id]!.filter { $0.securityID == id }.map { [Decimal($0.date - today), $0.quantity, $0.price, $0.amount] }
    }

    func testNoHoldings() {
        let a = f.account(.investment)
        XCTAssertEqual(f.snapshot.holdings[a.id], [])
    }

    func testPortfolio() {
        let a = f.account(.investment)
        for offset in 0...4 {
            f.price("VOO", today - offset, Decimal(500 - offset * 10))
            f.price("WMT", today - offset, 100)
            f.price("AMZN", today - offset, 200)
        }
        f.trade(a, today - 3, "VOO", 20, 470)
        f.trade(a, today - 2, "VOO", -15, 480)
        f.trade(a, today - 1, "VOO", 5, 490)
        f.trade(a, today - 2, "AMZN", 1, 200)
        f.trade(a, today - 1, "AMZN", -1, 200)
        f.trade(a, today - 1, "WMT", 100, 100)
        XCTAssertEqual(values(a, "VOO"), [[-4, 0, 460, 0], [-3, 20, 470, 9400], [-2, 5, 480, 2400], [-1, 10, 490, 4900], [0, 10, 500, 5000]])
        XCTAssertEqual(values(a, "WMT"), [[-4, 0, 100, 0], [-3, 0, 100, 0], [-2, 0, 100, 0], [-1, 100, 100, 10000], [0, 100, 100, 10000]])
        XCTAssertEqual(values(a, "AMZN"), [[-4, 0, 200, 0], [-3, 0, 200, 0], [-2, 1, 200, 200], [-1, 0, 200, 0], [0, 0, 200, 0]])
    }

    func testMissingPriceCarriesForward() {
        let a = f.account(.investment)
        f.price("WMT", today - 2, 100)
        f.price("WMT", today - 1, 100)
        f.trade(a, today - 1, "WMT", 100, 100)
        XCTAssertEqual(values(a, "WMT"), [[-2, 0, 100, 0], [-1, 100, 100, 10000], [0, 100, 100, 10000]])
    }

    func testUnlistedSecurityUsesLastTradePrice() {
        let a = f.account(.investment)
        f.trade(a, today - 3, "OFFLINE", 1, 90)
        f.trade(a, today - 1, "OFFLINE", 1, 100)
        XCTAssertEqual(values(a, "OFFLINE"), [[-3, 1, 90, 90], [-2, 1, 90, 90], [-1, 2, 100, 200], [0, 2, 100, 200]])
    }

    /// Rails' Trade#unrealized_gain_loss: what a purchase cost against the price now, and nothing for a sale.
    func testGainOnAPurchase() {
        let a = f.account(.investment)
        f.trade(a, today - 3, "OFFLINE", 10, 90)
        f.trade(a, today - 1, "OFFLINE", -2, 100)
        let trades = f.book.entries.all.sorted { $0.date < $1.date }
        XCTAssertEqual(f.snapshot.gain(on: trades[0]), Trend(current: 1000, previous: 900))
        XCTAssertNil(f.snapshot.gain(on: trades[1]))
    }

    func testChangeSincePurchase() {
        let house = f.account(.property)
        f.valuation(house, today - 30, 1000, .openingAnchor)
        f.valuation(house, today - 5, 1200, .reconciliation)
        XCTAssertEqual(f.snapshot.changeSincePurchase(house), Trend(current: 1200, previous: 1000))
    }

    func testAverageCostIsWeightedByShares() {
        let a = f.account(.investment)
        f.trade(a, today - 3, "VOO", 30, 100)
        f.trade(a, today - 2, "VOO", 10, 200)
        f.trade(a, today - 1, "VOO", -5, 300)
        let id = f.book.securities.all.first!.id
        XCTAssertEqual(f.snapshot.averageCost(accountID: a.id, securityID: id), 125)
    }
}
