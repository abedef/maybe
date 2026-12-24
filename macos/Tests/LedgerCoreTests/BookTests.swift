import XCTest
@testable import LedgerCore

/// Cases from test/models/family/auto_transfer_matchable_test.rb and transfer_test.rb.
final class TransferTests: XCTestCase {
    var f = Fixture()
    var checking: Account!
    var card: Account!

    override func setUp() {
        f = Fixture()
        checking = f.account(name: "Checking")
        card = f.account(.creditCard, name: "Card")
    }

    private func match() -> Int { f.book.autoMatchTransfers(rates: RateTable(f.book.rates.all)) }
    private func kind(_ entry: Entry) -> TransactionKind? { f.book.entries[entry.id]?.transaction?.kind }

    func testMatches() {
        let outflow = f.transaction(checking, today - 1, 500), inflow = f.transaction(card, today, -500)
        XCTAssertEqual(match(), 1)
        XCTAssertEqual(kind(outflow), .cardPayment)
        XCTAssertEqual(kind(inflow), .fundsMovement)
        XCTAssertEqual(f.book.transfer(for: inflow.id)?.status, .pending)
        XCTAssertEqual(match(), 0)
    }

    func testMatchedLoanPaymentStaysAnExpense() {
        let loan = f.account(.loan, name: "Loan")
        let outflow = f.transaction(checking, today, 500)
        f.transaction(loan, today, -500)
        XCTAssertEqual(match(), 1)
        XCTAssertEqual(kind(outflow), .loanPayment)
    }

    func testMultiCurrencyWithinFivePercent() {
        for (offset, rate) in [(4, "1.36"), (3, "1.37"), (2, "1.38"), (1, "1.39"), (0, "1.40")] { f.rate("USD", "CAD", today - offset, rate) }
        for (out, into, expected) in [(500, 700, 1), (1000, 1330, 1), (1500, 2189, 1), (1000, 1320, 0)] {
            f.transaction(checking, today - 1, Decimal(out))
            f.transaction(card, today, Decimal(-into), currency: "CAD")
            XCTAssertEqual(match(), expected, "\(out) to \(into)")
        }
    }

    func testPrefersSameCurrency() {
        f.rate("USD", "CAD", today - 1, "1.39")
        f.transaction(checking, today - 1, 500)
        let wrong = f.transaction(card, today, -500, currency: "CAD")
        let right = f.transaction(card, today, -500)
        XCTAssertEqual(match(), 1)
        XCTAssertNil(f.book.transfer(for: wrong.id))
        XCTAssertNotNil(f.book.transfer(for: right.id))
    }

    func testClosestDatesWinAndEachIsUsedOnce() {
        let out1 = f.transaction(checking, today - 1, 500), in1 = f.transaction(card, today - 1, -500)
        f.transaction(checking, today, 500)
        f.transaction(card, today, -500)
        XCTAssertEqual(match(), 2)
        XCTAssertEqual(f.book.transfer(for: out1.id)?.inflowID, in1.id)
    }

    func testNoMatch() {
        f.transaction(checking, today - 10, 500)
        f.transaction(card, today, -500)
        f.transaction(card, today, -700, currency: "GBP")
        f.transaction(checking, today, 700)
        XCTAssertEqual(match(), 0)
    }

    func testInactiveAccountsDoNotMatch() {
        f.book.accounts.update(checking.id) { $0.isActive = false }
        f.transaction(checking, today, 500)
        f.transaction(card, today, -500)
        XCTAssertEqual(match(), 0)
    }

    func testRejectedPairIsNotMatchedAgain() {
        let outflow = f.transaction(checking, today, 500)
        f.transaction(card, today, -500)
        XCTAssertEqual(match(), 1)
        f.book.rejectTransfer(f.book.transfers.all.first!.id)
        XCTAssertEqual(kind(outflow), .standard)
        XCTAssertEqual(match(), 0)
    }

    func testCreateTransfer() throws {
        let rates = RateTable([ExchangeRate(from: "USD", to: "EUR", date: today, rate: d("0.9"))])
        let euro = f.account(name: "Euro", currency: "EUR")
        try f.book.addTransfer(from: checking.id, to: euro.id, amount: 100, date: today, rates: rates, today: today)
        let transfer = f.book.transfers.all.first!
        XCTAssertEqual(f.book.entries[transfer.inflowID]?.amount, -90)
        XCTAssertEqual(f.book.entries[transfer.inflowID]?.name, "Transfer from Checking")
        XCTAssertEqual(f.book.entries[transfer.outflowID]?.name, "Transfer to Euro")
        XCTAssertThrowsError(try f.book.addTransfer(from: checking.id, to: checking.id, amount: 1, date: today, rates: rates, today: today))
    }

    func testDeletingOrChangingOneSideUnlinksTheOther() throws {
        let outflow = f.transaction(checking, today, 500), inflow = f.transaction(card, today, -500)
        XCTAssertEqual(match(), 1)
        f.book.deleteEntries([inflow.id])
        XCTAssertEqual(kind(outflow), .standard)
        XCTAssertTrue(f.book.transfers.isEmpty)

        f.transaction(card, today, -500)
        XCTAssertEqual(match(), 1)
        var edited = f.book.entries[outflow.id]!
        edited.amount = 501
        try f.book.saveEntry(edited, today: today)
        XCTAssertTrue(f.book.transfers.isEmpty)
        XCTAssertEqual(kind(outflow), .standard)
        XCTAssertEqual(f.book.entries[outflow.id]?.amount, 501)
    }
}

final class BookTests: XCTestCase {
    var book = Book()
    override func setUp() { book = Book() }

    func testOpeningBalance() throws {
        let a = try book.addAccount(Account(name: "A", kind: .property, currency: "USD"), openingBalance: 100, today: today)
        XCTAssertEqual(book.openingEntry(accountID: a.id)?.date, Day(2023, 1, 15))
        XCTAssertEqual(book.openingEntry(accountID: a.id)?.name, "Original purchase price")
        try book.reconcile(accountID: a.id, balance: 120, date: today - 5)
        XCTAssertThrowsError(try book.setOpeningBalance(accountID: a.id, balance: 1, date: today - 5, today: today))
        try book.setOpeningBalance(accountID: a.id, balance: 90, date: today - 6, today: today)
        XCTAssertEqual(book.openingEntry(accountID: a.id)?.amount, 90)
    }

    func testOlderEntryMovesTheOpeningBack() throws {
        let a = try book.addAccount(Account(name: "A", kind: .depository, currency: "USD"), openingBalance: 100, openingDate: today - 10, today: today)
        try book.saveEntry(Entry(accountID: a.id, date: today - 20, name: "Old", amount: 30, currency: "USD"), today: today)
        XCTAssertEqual(book.openingEntry(accountID: a.id)?.date, today - 21)
        XCTAssertEqual(Snapshot(book: book, today: today).currentBalance(a.id), 70)
    }

    func testSecondBalanceOnADayReplacesTheFirst() throws {
        let a = try book.addAccount(Account(name: "A", kind: .depository, currency: "USD"), openingBalance: 0, today: today)
        try book.reconcile(accountID: a.id, balance: 10, date: today)
        try book.reconcile(accountID: a.id, balance: 20, date: today)
        XCTAssertEqual(book.entries.count, 2)
        XCTAssertEqual(Snapshot(book: book, today: today).currentBalance(a.id), 20)
    }

    func testTrades() throws {
        let a = try book.addAccount(Account(name: "A", kind: .investment, currency: "USD"), openingBalance: 1000, today: today)
        try book.addTrade(accountID: a.id, ticker: " voo ", isSale: false, quantity: 2, price: 100, date: today - 2, today: today)
        let sale = try book.addTrade(accountID: a.id, ticker: "VOO", isSale: true, quantity: 1, price: 150, date: today - 1, today: today)
        XCTAssertEqual(sale.name, "Sell 1 shares of VOO")
        XCTAssertEqual(sale.amount, -150)
        XCTAssertEqual(book.securities.count, 1)
        let snapshot = Snapshot(book: book, today: today)
        XCTAssertEqual(snapshot.currentCash(a.id), 950)
        XCTAssertEqual(snapshot.currentBalance(a.id), 1100)
        let cash = try book.addAccount(Account(name: "B", kind: .depository, currency: "USD"), openingBalance: 0, today: today)
        XCTAssertThrowsError(try book.addTrade(accountID: cash.id, ticker: "VOO", isSale: false, quantity: 1, price: 1, date: today, today: today))
    }

    func testCategoryRules() throws {
        let food = Category(name: "Food", colorHex: "#111111")
        try book.saveCategory(food)
        let groceries = Category(name: "Groceries", parentID: food.id)
        try book.saveCategory(groceries)
        XCTAssertEqual(book.categories[groceries.id]?.colorHex, "#111111")
        XCTAssertThrowsError(try book.saveCategory(Category(name: "Deep", parentID: groceries.id)))
        XCTAssertThrowsError(try book.saveCategory(Category(name: "Pay", flow: .income, parentID: food.id)))
        XCTAssertThrowsError(try book.saveCategory(Category(name: "Food")))
    }

    func testDeletingACategoryCleansUp() throws {
        let a = try book.addAccount(Account(name: "A", kind: .depository, currency: "USD"), openingBalance: 0, today: today)
        let old = Category(name: "Old"), new = Category(name: "New")
        try book.saveCategory(old)
        try book.saveCategory(new)
        let entry = Entry(accountID: a.id, date: today, name: "X", amount: 1, currency: "USD", payload: .transaction(TransactionInfo(categoryID: old.id)))
        try book.saveEntry(entry, today: today)
        try book.saveRule(Rule(id: "r", actions: [.init(kind: .setCategory, value: old.id)]))
        book.deleteCategory(old.id, replacement: new.id)
        XCTAssertEqual(book.entries[entry.id]?.transaction?.categoryID, new.id)
        XCTAssertEqual(book.rules["r"]?.isActive, false)
    }

    func testRulesRespectUserEdits() throws {
        let a = try book.addAccount(Account(name: "A", kind: .depository, currency: "USD"), openingBalance: 0, today: today)
        let food = Category(name: "Food"), fun = Category(name: "Fun")
        try book.saveCategory(food)
        try book.saveCategory(fun)
        var free = Entry(id: "free", accountID: a.id, date: today, name: "Harvest Market", amount: 50, currency: "USD")
        try book.saveEntry(free, today: today)
        free.id = "edited"
        try book.saveEntry(free, today: today)
        free.transaction = TransactionInfo(categoryID: fun.id)
        try book.saveUserEdit(free, today: today)
        free = Entry(id: "small", accountID: a.id, date: today, name: "Harvest Market", amount: 5, currency: "USD")
        try book.saveEntry(free, today: today)

        let rule = Rule(groups: [.init(conditions: [.init(field: .name, op: .contains, value: "market")]),
                                 .init(matchAny: true, conditions: [.init(field: .amount, op: .greater, value: "40"), .init(field: .amount, op: .equal, value: "1")])],
                        actions: [.init(kind: .setCategory, value: food.id)])
        try book.saveRule(rule)
        XCTAssertEqual(book.matchCount(rule), 2)
        XCTAssertEqual(book.applyActiveRules(), 1)
        XCTAssertEqual(book.entries["free"]?.transaction?.categoryID, food.id)
        XCTAssertEqual(book.entries["edited"]?.transaction?.categoryID, fun.id)
        XCTAssertNil(book.entries["small"]?.transaction?.categoryID)
        XCTAssertEqual(book.apply(rule, overwriteEdits: true), 1)
        XCTAssertEqual(book.entries["edited"]?.transaction?.categoryID, food.id)
        XCTAssertThrowsError(try book.saveRule(Rule(actions: [])))
    }

    func testAddTransactionRunsRulesAndMatchesTransfers() throws {
        var f = Fixture()
        let checking = f.account(name: "Checking"), savings = f.account(name: "Savings", currency: "EUR")
        let food = LedgerCore.Category(name: "Food"), fun = LedgerCore.Category(name: "Fun")
        f.book.categories.put(food)
        f.book.categories.put(fun)
        try f.book.saveRule(Rule(groups: [Rule.Group(conditions: [Rule.Condition(field: .name, op: .contains, value: "cafe")])],
                                 actions: [Rule.Action(kind: .setCategory, value: food.id)]))
        let rates = RateTable([])
        let ruled = try f.book.addTransaction(accountID: checking.id, name: "Cafe", amount: 5, date: today, rates: rates, today: today)
        XCTAssertEqual(ruled.transaction?.categoryID, food.id)
        let chosen = try f.book.addTransaction(accountID: checking.id, name: "Cafe", amount: 6, date: today, categoryID: fun.id, rates: rates, today: today)
        XCTAssertEqual(chosen.transaction?.categoryID, fun.id, "the user's category wins over a rule")

        try f.book.addTransaction(accountID: checking.id, name: "Out", amount: 50, date: today, rates: rates, today: today)
        let inflow = try f.book.addTransaction(accountID: savings.id, name: "In", amount: -50, currency: "USD", date: today, rates: rates, today: today)
        XCTAssertEqual(inflow.transaction?.kind, .fundsMovement)
        XCTAssertEqual(try f.book.addTransaction(accountID: savings.id, name: "Own currency", amount: 1, date: today, rates: rates, today: today).currency, "EUR")
        XCTAssertThrowsError(try f.book.addTransaction(accountID: "nowhere", name: "X", amount: 1, date: today, rates: rates, today: today))
    }
}
