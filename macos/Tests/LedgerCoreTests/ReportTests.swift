import XCTest
@testable import LedgerCore

/// Cases from test/models/income_statement_test.rb, budget_test.rb and balance_sheet_test.rb.
final class ReportTests: XCTestCase {
    var f = Fixture()
    var income = LedgerCore.Category(name: "Income", flow: .income)
    var food = LedgerCore.Category(name: "Food")
    var groceries = LedgerCore.Category(name: "Groceries")
    var checking: Account!
    var card: Account!
    let month = DaySpan(today - 30, today)

    override func setUp() {
        f = Fixture()
        groceries.parentID = food.id
        for category in [income, food, groceries] { f.book.categories.put(category) }
        checking = f.account(name: "Checking")
        card = f.account(.creditCard, name: "Card")
    }

    private func addBase() {
        f.transaction(checking, today, -1000, category: income)
        f.transaction(checking, today, 200, category: groceries)
        f.transaction(card, today, 300, category: groceries)
        f.transaction(card, today, 400, category: groceries)
    }

    private func check(income: Decimal, expense: Decimal, count: Int, line: UInt = #line) {
        let statement = f.snapshot.incomeStatement
        XCTAssertEqual(statement.total(.income).total, income, line: line)
        XCTAssertEqual(statement.total(.expense).total, expense, line: line)
        XCTAssertEqual(f.snapshot.reportable().count, count, line: line)
    }

    func testTotals() {
        addBase()
        check(income: 1000, expense: 900, count: 4)
        let expenses = f.snapshot.incomeStatement.total(.expense, in: month)
        XCTAssertEqual(expenses.total(for: groceries.id), 900)
        XCTAssertEqual(expenses.total(for: food.id), 900, "a parent includes its subcategories")
        XCTAssertEqual(expenses.topLevel.map(\.category.name), ["Food"])
        XCTAssertEqual(expenses.topLevel[0].weight, 100)
    }

    func testTransfersCardPaymentsOneTimeAndExcludedAreLeftOut() {
        addBase()
        f.transaction(checking, today, 500, kind: .fundsMovement)
        f.transaction(card, today, -500, kind: .fundsMovement)
        f.transaction(checking, today, 300, kind: .cardPayment)
        f.transaction(checking, today, 250, category: groceries, kind: .oneTime)
        f.transaction(checking, today, 250, category: groceries, excluded: true)
        check(income: 1000, expense: 900, count: 4)
    }

    func testLoanPaymentsAndUncategorizedCount() {
        addBase()
        f.transaction(checking, today, 1000, kind: .loanPayment)
        f.transaction(checking, today, 150)
        check(income: 1000, expense: 2050, count: 6)
        XCTAssertEqual(f.snapshot.incomeStatement.total(.expense).total(for: Category.uncategorizedID), 1150)
    }

    func testInactiveAccountsAreLeftOut() {
        addBase()
        f.book.accounts.update(card.id) { $0.isActive = false }
        check(income: 1000, expense: 200, count: 2)
    }

    func testMedianAndAverageUseMonthlyTotals() {
        for amount in [100, 200, 300, 400, 500] { f.transaction(checking, today, Decimal(amount), category: groceries) }
        let statement = f.snapshot.incomeStatement
        XCTAssertEqual(statement.median(.expense), 1500)
        XCTAssertEqual(statement.median(.expense, categoryID: groceries.id), 1500)
        XCTAssertEqual(statement.median(.expense, categoryID: "missing"), 0)
        XCTAssertEqual(statement.median(.income), 0)

        f.transaction(checking, Day(2024, 12, 3), 500)
        f.transaction(checking, Day(2024, 11, 3), 100)
        XCTAssertEqual(f.snapshot.incomeStatement.median(.expense), 500)
        XCTAssertEqual(f.snapshot.incomeStatement.average(.expense), 700)
        f.transaction(checking, Day(2024, 10, 3), 700)
        XCTAssertEqual(f.snapshot.incomeStatement.median(.expense), 600, "even count: middle of the two middle months")
    }

    func testWeeklyMedian() {
        for (offset, amount) in [(21, 100), (20, 200), (14, 400), (13, 600), (7, 800)] {
            f.transaction(checking, Day(2025, 1, 14) - offset, Decimal(amount), category: groceries)
        }
        XCTAssertEqual(f.snapshot.incomeStatement.median(.expense, interval: .week), 800)
    }

    func testForeignSpendingConvertsAtItsDay() {
        f.rate("EUR", "USD", today - 10, "1.10")
        f.rate("EUR", "USD", today, "1.50")
        f.transaction(checking, today - 8, 100, currency: "EUR")
        XCTAssertEqual(f.snapshot.incomeStatement.total(.expense).total, 110)
        XCTAssertTrue(f.snapshot.missingRates.isEmpty)
    }

    func testMissingRateIsReported() {
        f.transaction(checking, today, 100, currency: "GBP")
        XCTAssertEqual(f.snapshot.incomeStatement.total(.expense).total, 100)
        XCTAssertEqual(f.snapshot.missingRates.map { $0.from + $0.to }, ["GBPUSD"])
    }

    func testBalanceSheet() {
        f.valuation(checking, today - 5, 1000, .openingAnchor)
        f.valuation(card, today - 5, 250, .openingAnchor)
        let house = f.account(.property, name: "House")
        f.valuation(house, today - 5, 3000, .openingAnchor)
        let hidden = f.account(name: "Old")
        f.valuation(hidden, today - 5, 9999, .openingAnchor)
        f.book.accounts.update(hidden.id) { $0.isActive = false }
        let sheet = f.snapshot.balanceSheet
        XCTAssertEqual(sheet.assets.total, 4000)
        XCTAssertEqual(sheet.liabilities.total, 250)
        XCTAssertEqual(sheet.netWorth, 3750)
        XCTAssertEqual(sheet.assets.groups.map(\.kind), [.depository, .property])
        XCTAssertEqual(sheet.assets.groups.map(\.weight), [25, 75])
    }

    func testNetWorthSeriesFillsForwardAndConverts() {
        f.valuation(checking, today - 3, 1000, .openingAnchor)
        f.transaction(checking, today - 1, -500)
        f.valuation(card, today - 2, 100, .openingAnchor)
        let euro = f.account(name: "Euro", currency: "EUR")
        f.valuation(euro, today - 1, 100, .openingAnchor)
        f.rate("EUR", "USD", today - 1, "1.2")
        f.rate("EUR", "USD", today, "1.3")
        let series = f.snapshot.netWorthSeries(DaySpan(today - 4, today))
        XCTAssertEqual(series.map(\.value), [0, 1000, 900, 1520, 1530])
        XCTAssertEqual(f.snapshot.accountSeries(card, span: DaySpan(today, today)).map(\.value), [100], "a debt shows as a positive amount")
    }

    func testLongSeriesIsWeeklyAndEndsOnLastDay() {
        let series = f.snapshot.netWorthSeries(DaySpan(today - 800, today))
        XCTAssertEqual(series[1].day - series[0].day, 7)
        XCTAssertEqual(series.last?.day, today)
    }

    func testBudgetReport() {
        addBase()
        f.transaction(checking, today, 60)
        f.book.budgets.put(Budget(month: today, currency: "USD", spending: 2000, expectedIncome: 1500, allocations: [food.id: 1200, groceries.id: 800]))
        let report = f.snapshot.budgetReport(month: today)
        XCTAssertEqual(report.actualSpending, 960)
        XCTAssertEqual(report.availableToSpend, 1040)
        XCTAssertEqual(report.allocated, 1200)
        XCTAssertEqual(report.availableToAllocate, 800)
        XCTAssertEqual(report.uncategorized.budgeted, 800)
        XCTAssertEqual(report.uncategorized.actual, 60)
        XCTAssertEqual(report.remainingIncome, 500)
        XCTAssertEqual(report.groups[0].parent.percentSpent, 75)
        XCTAssertEqual(report.groups[0].children[0].available, -100)
        XCTAssertTrue(report.allocationsAreValid)
        XCTAssertEqual(report.groups[0].parent.median, report.groups[0].parent.actual, "a parent's usual month includes its subcategories")
    }

    func testAllocatingKeepsParentsAboveChildren() {
        f.book.allocate(100, to: groceries.id, month: today)
        XCTAssertEqual(f.book.budgets[today.startOfMonth.description]?.allocations[food.id], 100)
        f.book.allocate(50, to: food.id, month: today)
        XCTAssertEqual(f.book.budgets[today.startOfMonth.description]?.allocations[food.id], 100)
        f.book.allocate(300, to: food.id, month: today)
        XCTAssertEqual(f.book.budgets[today.startOfMonth.description]?.allocations[food.id], 300)
    }

    func testBudgetMonthLimits() {
        XCTAssertTrue(f.snapshot.isValidBudgetMonth(today.adding(years: -2)))
        XCTAssertFalse(f.snapshot.isValidBudgetMonth(today.adding(years: -3)))
        XCTAssertFalse(f.snapshot.isValidBudgetMonth(today.adding(months: 2)))
        f.transaction(checking, today.adding(years: -3), 1)
        XCTAssertTrue(f.snapshot.isValidBudgetMonth(today.adding(years: -3)))
    }

    func testSearch() {
        addBase()
        f.transaction(checking, today - 1, 500, name: "Move to savings", kind: .fundsMovement)
        f.transaction(checking, today - 2, d("12.34"), name: "Coffee shop")

        var filter = TransactionFilter()
        XCTAssertEqual(f.snapshot.search(filter).entries.count, 6)
        XCTAssertEqual(f.snapshot.search(filter).income, 1000)
        XCTAssertEqual(f.snapshot.search(filter).expenses, d("912.34"))
        filter.text = "COFFEE"
        XCTAssertEqual(f.snapshot.search(filter).entries.map(\.name), ["Coffee shop"])
        filter = TransactionFilter()
        filter.types = [.transfer]
        XCTAssertEqual(f.snapshot.search(filter).entries.map(\.name), ["Move to savings"])
        filter = TransactionFilter()
        filter.categoryIDs = [Category.uncategorizedID]
        XCTAssertEqual(f.snapshot.search(filter).entries.map(\.name), ["Coffee shop"])
        filter = TransactionFilter()
        filter.amount = 300
        filter.amountTest = .greater
        XCTAssertEqual(Set(f.snapshot.search(filter).entries.map { abs($0.amount) }), [1000, 400, 500])
        XCTAssertEqual(filter.activeCount, 1)
    }

    /// From test/models/transaction/search_test.rb: only transfers and card payments need no category.
    func testUncategorizedSearchIncludesOneTimeAndLoanPayments() {
        f.transaction(checking, today, 10, name: "Standard")
        f.transaction(checking, today, 10, name: "One-time", kind: .oneTime)
        f.transaction(checking, today, 10, name: "Loan", kind: .loanPayment)
        f.transaction(checking, today, 10, name: "Transfer", kind: .fundsMovement)
        f.transaction(checking, today, 10, name: "Card", kind: .cardPayment)
        f.transaction(checking, today, 10, name: "Food", category: food)
        var filter = TransactionFilter()
        filter.categoryIDs = [Category.uncategorizedID]
        XCTAssertEqual(Set(f.snapshot.search(filter).entries.map(\.name)), ["Standard", "One-time", "Loan"])
        filter.text = "loan"
        filter.clear()
        XCTAssertEqual(filter.activeCount, 0)
        XCTAssertEqual(filter.text, "loan")
    }

    func testSnapshotReuseGivesTheSameResult() throws {
        let first = Snapshot(book: try DemoData.book(today: today), today: today)
        var book = first.book
        let entry = book.entries.all.first { $0.transaction != nil }!
        book.entries.update(entry.id) { $0.amount += 10 }
        let reused = Snapshot(book: book, today: today, previous: first), fresh = Snapshot(book: book, today: today)
        XCTAssertEqual(reused.balances, fresh.balances)
        XCTAssertNotEqual(reused.balances, first.balances)
    }
}
