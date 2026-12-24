import XCTest
@testable import LedgerCore

/// Statements here are invented. They copy only the layout of RBC's statements, never a real one's contents.
final class StatementParserTests: XCTestCase {
    /// Puts text on a page. Every character is 5 points wide and a line is 10 points high.
    private struct Page {
        var number = 0
        var words: [StatementWord] = []

        /// Each piece starts at `x`, or ends there when `x` is negative.
        mutating func line(_ y: Double, _ pieces: (x: Double, text: String)...) {
            for (x, text) in pieces {
                var left = x < 0 ? -x - Double(text.count) * 5 : x
                for word in text.split(separator: " ") {
                    let width = Double(word.count) * 5
                    words.append(StatementWord(String(word), page: number, minX: left, maxX: left + width, minY: y, maxY: y + 10))
                    left += width + 5
                }
            }
        }

        mutating func bankHeading(_ y: Double) {
            line(y, (40, "Date"), (110, "Description"), (300, "Withdrawals ($)"), (400, "Deposits ($)"), (500, "Balance ($)"))
        }
    }

    private func bankTop() -> Page {
        var page = Page()
        page.line(20, (40, "Royal Bank of Canada"))
        page.line(40, (40, "From December 13, 2024 to January 14, 2025"))
        page.line(60, (40, "Your account number: 01234-5550199"))
        page.line(80, (40, "Your opening balance on December 13, 2024"), (-570, "$1,000.00"))
        page.line(100, (40, "Your closing balance on January 14, 2025"), (-570, "= $2,404.50"))
        page.bankHeading(140)
        page.line(155, (110, "Opening balance"), (-570, "1,000.00"))
        return page
    }

    func testBankAccountWithAmountsOnTheLastLine() throws {
        var page = bankTop()
        page.line(170, (40, "16 Dec"), (110, "Interac purchase - 4821"))
        page.line(182, (110, "MAPLE GROCER"), (-370, "45.50"))
        page.line(194, (110, "Monthly fee"), (-370, "10.00"), (-570, "944.50"))
        page.line(700, (40, "1 of 2"))
        var second = Page(number: 1)
        second.line(20, (40, "Details of your account activity - continued"))
        second.bankHeading(40)
        second.line(55, (40, "2 Jan"), (110, "Payroll Deposit ACME WIDGETS"), (-470, "1,500.00"), (-570, "2,444.50"))
        second.line(67, (40, "3 Jan"), (110, "ATM withdrawal"), (-370, "40.00"), (-570, "2,404.50"))
        second.line(79, (110, "Closing balance"), (-570, "$2,404.50"))
        second.line(95, (110, "Not a row"), (-370, "99.99"))

        let statement = try StatementParser.parse(page.words + second.words)
        XCTAssertEqual(statement.lines.map(\.date), [Day(2024, 12, 16), Day(2024, 12, 16), Day(2025, 1, 2), Day(2025, 1, 3)])
        XCTAssertEqual(statement.lines.map(\.amount), [d("45.5"), 10, -1500, 40])
        XCTAssertEqual(statement.lines.map(\.name), ["Interac purchase - 4821 MAPLE GROCER", "Monthly fee", "Payroll Deposit ACME WIDGETS", "ATM withdrawal"])
        XCTAssertEqual(statement.openingBalance, 1000)
        XCTAssertEqual(statement.closingBalance, d("2404.5"))
        XCTAssertEqual(statement.openingDate, Day(2024, 12, 13))
        XCTAssertEqual(statement.closingDate, Day(2025, 1, 14))
        XCTAssertEqual(statement.accountNumber, "0199")
        XCTAssertEqual(statement.accountKind, .depository)
        XCTAssertEqual(statement.currency, "CAD")
        XCTAssertEqual(statement.warnings, [])
    }

    func testBankAccountWithAmountsOnTheFirstLine() throws {
        var page = bankTop()
        page.line(170, (40, "16 Dec"), (110, "Interac purchase - 4821"), (-370, "95.50"), (-570, "904.50"))
        page.line(182, (110, "MAPLE GROCER"))
        page.line(194, (40, "2 Jan"), (110, "Payroll Deposit"), (-470, "1,500.00"), (-570, "2,404.50"))
        page.line(206, (110, "Closing balance"), (-570, "$2,404.50"))
        let statement = try StatementParser.parse(page.words)
        XCTAssertEqual(statement.lines.map(\.name), ["Interac purchase - 4821 MAPLE GROCER", "Payroll Deposit"])
        XCTAssertEqual(statement.lines.map(\.amount), [d("95.5"), -1500])
        XCTAssertEqual(statement.warnings, [])
    }

    func testMisreadAmountsAreReported() throws {
        var page = bankTop()
        page.line(170, (40, "16 Dec"), (110, "Groceries"), (-370, "59.50"), (-570, "904.50"))
        page.line(182, (40, "2 Jan"), (110, "Payroll Deposit"), (-470, "1,500.00"), (-570, "2,404.50"))
        page.line(194, (110, "Closing balance"), (-570, "$2,404.50"))
        let warnings = try StatementParser.parse(page.words).warnings
        XCTAssertEqual(warnings.count, 2)
        XCTAssertTrue(warnings[0].contains("2024-12-16"))
        XCTAssertTrue(warnings[1].contains("don't add up"))
    }

    func testOverdrawnBalance() throws {
        var page = Page()
        page.line(20, (40, "Royal Bank of Canada"))
        page.line(40, (40, "From March 1, 2025 to March 31, 2025"))
        page.bankHeading(140)
        page.line(155, (110, "Opening balance"), (-570, "20.00"))
        page.line(170, (40, "5 Mar"), (110, "Cheque - 12"), (-370, "50.00"), (-570, "- 30.00"))
        page.line(182, (110, "Closing balance"), (-570, "-$30.00"))
        let statement = try StatementParser.parse(page.words)
        XCTAssertEqual(statement.closingBalance, -30)
        XCTAssertEqual(statement.warnings, [])
    }

    func testCreditCardWithASummaryBesideTheRows() throws {
        var page = Page()
        page.line(20, (40, "RBC Example Visa"), (300, "4500 12** **** 0199"))
        page.line(40, (40, "STATEMENT FROM DEC 10 TO JAN 09, 2025"))
        page.line(80, (40, "TRANSACTION"), (100, "POSTING"))
        page.line(92, (40, "DATE"), (100, "DATE"), (160, "ACTIVITY DESCRIPTION"), (330, "AMOUNT ($)"), (430, "Minimum payment"), (-590, "$10.00"))
        page.line(107, (40, "DEC 08"), (100, "DEC 11"), (160, "MAPLE GROCER TORONTO ON"), (-380, "$45.50"), (430, "Previous Statement Balance"), (-620, "$200.00"))
        page.line(119, (160, "74500000000000000000001"))
        page.line(131, (40, "DEC 20"), (100, "DEC 20"), (160, "PAYMENT - THANK YOU"), (-380, "-$200.00"))
        page.line(143, (40, "JAN 02"), (100, "JAN 03"), (160, "EXAMPLE SOFTWARE"), (-380, "$14.00"))
        page.line(155, (160, "74500000000000000000002"))
        page.line(167, (160, "Foreign Currency-USD 10.00"), (430, "Total Account Balance"), (-620, "$59.50"))

        let statement = try StatementParser.parse(page.words)
        XCTAssertEqual(statement.lines.map(\.date), [Day(2024, 12, 8), Day(2024, 12, 20), Day(2025, 1, 2)])
        XCTAssertEqual(statement.lines.map(\.amount), [d("45.5"), -200, 14])
        XCTAssertEqual(statement.lines.map(\.name), ["MAPLE GROCER TORONTO ON", "PAYMENT - THANK YOU", "EXAMPLE SOFTWARE"])
        XCTAssertEqual(statement.lines.map(\.notes), ["", "", "Foreign Currency-USD 10.00"])
        XCTAssertEqual(statement.openingBalance, 200)
        XCTAssertEqual(statement.closingBalance, d("59.5"))
        XCTAssertEqual(statement.accountNumber, "0199")
        XCTAssertEqual(statement.accountKind, .creditCard)
        XCTAssertEqual(statement.warnings, [])
    }

    func testCurrencyComesFromTheFirstPage() throws {
        func statement(_ card: String) throws -> Statement {
            var page = Page()
            page.line(20, (40, card))
            page.line(40, (40, "STATEMENT FROM DEC 10 TO JAN 09, 2025"))
            page.line(92, (40, "DATE"), (100, "DATE"), (160, "ACTIVITY DESCRIPTION"), (330, "AMOUNT ($)"))
            page.line(107, (40, "DEC 12"), (100, "DEC 13"), (160, "MAPLE GROCER TORONTO ON"), (-380, "$45.50"))
            var finePrint = Page(number: 1)
            finePrint.line(20, (40, "Call us about a lost card. For U.S. Dollar Visa cards, call collect."))
            return try StatementParser.parse(page.words + finePrint.words)
        }
        XCTAssertEqual(try statement("RBC Example Mastercard").currency, "CAD")
        XCTAssertEqual(try statement("RBC U.S. Dollar Visa Example").currency, "USD")
    }

    /// A statement that is imported twice adds nothing the second time, and finds its account by itself.
    func testStatementGoesThroughTheImport() throws {
        var page = bankTop()
        page.line(170, (40, "16 Dec"), (110, "Interac purchase"), (-370, "95.50"), (-570, "904.50"))
        page.line(182, (40, "2 Jan"), (110, "Payroll Deposit"), (-470, "1,500.00"), (-570, "2,404.50"))
        page.line(194, (110, "Closing balance"), (-570, "$2,404.50"))
        let statement = try StatementParser.parse(page.words)
        XCTAssertTrue(statement.addsUp)
        var book = Book(currency: "CAD")
        var draft = try ImportDraft(fileName: "s.pdf", statement: statement, book: book)
        for key in draft.accountKeys { draft.accountTargets[key] = .create }
        draft.suggestTargets(book)
        draft.findDuplicates(in: book)
        try draft.apply(to: &book, today: today)
        let account = try XCTUnwrap(book.accounts.all.first)
        XCTAssertEqual(account.kind, .depository)
        XCTAssertEqual(Snapshot(book: book, today: today).currentBalance(account.id), d("2404.5"))

        var again = try ImportDraft(fileName: "s.pdf", statement: statement, book: book)
        XCTAssertEqual(again.accountTargets.values.first, .existing(account.id))
        again.findDuplicates(in: book)
        XCTAssertEqual(again.includedRows.count, 0)
    }

    /// The order in which statements are imported must not change the balance.
    func testOlderStatementImportedLater() throws {
        func statement(_ opening: Decimal, _ start: Day, _ closing: Decimal, _ rows: [(Day, Decimal)]) -> Statement {
            Statement(bank: "RBC", accountNumber: "0199", accountKind: .creditCard, currency: "CAD", openingBalance: opening, openingDate: start,
                      closingBalance: closing, closingDate: start + 30, lines: rows.map { .init(date: $0.0, amount: $0.1, name: "SHOP \($0.1)") })
        }
        // The first row of the later statement is from before its period, and from before the older one's rows.
        let later = statement(150, Day(2024, 12, 10), 190, [(Day(2024, 11, 5), 30), (Day(2024, 12, 15), 10)])
        let older = statement(100, Day(2024, 11, 10), 150, [(Day(2024, 11, 20), 70), (Day(2024, 12, 1), -20)])
        for order in [[later, older], [older, later]] {
            var book = Book(currency: "CAD")
            for statement in order {
                XCTAssertTrue(statement.addsUp)
                var draft = try ImportDraft(fileName: "s.pdf", statement: statement, book: book)
                for key in draft.unresolvedAccounts { draft.accountTargets[key] = .create }
                draft.findDuplicates(in: book)
                try draft.apply(to: &book, today: today)
            }
            let account = try XCTUnwrap(book.accounts.all.first)
            XCTAssertEqual(book.accounts.all.count, 1)
            XCTAssertEqual(Snapshot(book: book, today: today).currentBalance(account.id), 190)
        }
    }

    func testCIBCBankAccount() throws {
        var page = Page()
        page.line(20, (40, "CIBC Account Statement"))
        page.line(40, (40, "For Dec 15 to Jan 14, 2025"))
        page.line(60, (40, "Account number"), (120, "12-34567"), (300, "Branch transit number 00123"))
        page.line(80, (40, "Opening balance on Dec 15, 2024"), (-560, "-$50.00"))
        page.line(140, (40, "Date"), (110, "Description"), (300, "Withdrawals ($)"), (400, "Deposits ($)"), (500, "Balance ($)"))
        page.line(155, (40, "Dec 15"), (110, "Opening balance"), (-570, "-$50.00"))
        page.line(167, (40, "Dec 16"), (110, "PREAUTHORIZED DEBIT"))
        page.line(179, (110, "RBC INSURANCE"), (-370, "25.00"), (-570, "-75.00"))
        page.line(191, (110, "(continued on next page)"))
        var second = Page(number: 1)
        second.line(20, (40, "Transaction details (continued)"))
        second.line(40, (40, "Date"), (110, "Description"), (300, "Withdrawals ($)"), (400, "Deposits ($)"), (500, "Balance ($)"))
        second.line(55, (110, "Balance forward"), (-570, "-$75.00"))
        second.line(67, (40, "Jan 2"), (110, "DEPOSIT"))
        second.line(79, (110, "ACME WIDGETS"), (-470, "1,000.00"), (-570, "925.00"))
        second.line(91, (110, "Closing balance"), (-570, "$925.00"))
        let statement = try StatementParser.parse(page.words + second.words)
        XCTAssertEqual(statement.bank, "CIBC")
        XCTAssertEqual(statement.accountNumber, "4567")
        XCTAssertEqual(statement.lines.map(\.date), [Day(2024, 12, 16), Day(2025, 1, 2)])
        XCTAssertEqual(statement.lines.map(\.amount), [25, -1000])
        XCTAssertEqual(statement.lines.map(\.name), ["PREAUTHORIZED DEBIT RBC INSURANCE", "DEPOSIT ACME WIDGETS"])
        XCTAssertEqual(statement.openingBalance, -50)
        XCTAssertEqual(statement.closingBalance, 925)
        XCTAssertEqual(statement.warnings, [])
    }

    /// Payments have no sign of their own, and the columns move from page to page.
    func testCIBCCreditCard() throws {
        var first = Page()
        first.line(20, (40, "CIBC Example Visa Card"))
        first.line(40, (40, "December 10 to January 9, 2025"))
        first.line(80, (40, "Previous balance"), (-300, "$200.00"))
        first.line(95, (40, "Total balance"), (-300, "$9.50 CR"))
        func second(category: Double, end: Double) -> Page {
            var page = Page(number: 1)
            page.line(20, (40, "Your payments"))
            page.line(32, (40, "Trans date"), (100, "Post date"), (160, "Description"), (end - 50, "Amount($)"))
            page.line(44, (40, "Dec 20"), (100, "Dec 21"), (160, "PAYMENT THANK YOU"), (-end, "200.00"))
            page.line(56, (40, "Total payments"), (-end, "$200.00"))
            page.line(80, (40, "Your new charges and credits"))
            page.line(92, (40, "Trans date"), (100, "Post date"), (160, "Description"), (category, "Spend Categories"), (end - 50, "Amount($)"))
            page.line(104, (40, "Card number 4500 XXXX XXXX 0199"))
            page.line(116, (40, "Dec 08"), (100, "Dec 11"), (160, "MAPLE GROCER TORONTO ON"), (category, "Retail and Grocery"), (-end, "40.50"))
            page.line(128, (40, "Jan 02"), (100, "Jan 03"), (160, "EXAMPLE STORE"), (category, "Retail"), (-end, "-50.00"))
            page.line(140, (40, "Total for 4500 XXXX XXXX 0199"), (-end, "-$9.50"))
            return page
        }
        for (category, end) in [(330.0, 560.0), (300.0, 520.0)] {
            let statement = try StatementParser.parse(first.words + second(category: category, end: end).words)
            XCTAssertEqual(statement.bank, "CIBC")
            XCTAssertEqual(statement.accountKind, .creditCard)
            XCTAssertEqual(statement.accountNumber, "0199")
            XCTAssertEqual(statement.lines.map(\.date), [Day(2024, 12, 20), Day(2024, 12, 8), Day(2025, 1, 2)])
            XCTAssertEqual(statement.lines.map(\.amount), [-200, d("40.5"), -50])
            XCTAssertEqual(statement.lines.map(\.name), ["PAYMENT THANK YOU", "MAPLE GROCER TORONTO ON", "EXAMPLE STORE"])
            XCTAssertEqual(statement.openingBalance, 200)
            XCTAssertEqual(statement.closingBalance, d("-9.5"))
            XCTAssertEqual(statement.warnings, [])
        }
    }

    func testScotiabankBankAccount() throws {
        var page = Page()
        page.line(20, (40, "Scotiabank"))
        page.line(40, (40, "December 15 2024 to January 14, 2025"))
        page.line(60, (40, "Your account number:"), (145, "12345 67890 12"))
        page.line(80, (40, "Opening Balance on December 15, 2024"), (-560, "$100.00"))
        page.line(92, (40, "Minus total withdrawals"), (-560, "$25.00"))
        page.line(104, (40, "Plus total deposits"), (-560, "$1,000.00"))
        page.line(116, (40, "Closing Balance on January 14, 2025"), (-560, "$1,075.00"))
        page.line(140, (40, "Date"), (110, "Transactions"), (250, "Amounts withdrawn ($)"), (370, "Amounts deposited ($)"), (500, "Balance ($)"))
        page.line(155, (40, "Dec 15"), (110, "Opening Balance"), (-560, "$100.00"))
        page.line(167, (40, "Dec 16"), (110, "Point of sale purchase"), (-355, "25.00"), (-560, "75.00"))
        page.line(179, (110, "MAPLE GROCER"))
        page.line(191, (40, "Jan 2"), (110, "Payroll dep."), (-475, "1,000.00"), (-560, "1,075.00"))
        page.line(203, (40, "Jan 14"), (110, "Closing Balance"), (-560, "$1,075.00"))
        let statement = try StatementParser.parse(page.words)
        XCTAssertEqual(statement.bank, "Scotiabank")
        XCTAssertEqual(statement.accountNumber, "9012")
        XCTAssertEqual(statement.lines.map(\.date), [Day(2024, 12, 16), Day(2025, 1, 2)])
        XCTAssertEqual(statement.lines.map(\.amount), [25, -1000])
        XCTAssertEqual(statement.lines.map(\.name), ["Point of sale purchase MAPLE GROCER", "Payroll dep."])
        XCTAssertEqual(statement.warnings, [])
    }

    func testScotiabankCreditCardIsRefused() {
        var page = Page()
        page.line(20, (40, "Scotiabank Example Visa"))
        page.line(40, (40, "Dec 20"), (100, "Dec 21"), (160, "MAPLE GROCER"), (-560, "25.00"))
        XCTAssertThrowsError(try StatementParser.parse(page.words)) { XCTAssertTrue("\($0.localizedDescription)".contains("credit card")) }
    }

    func testOtherFilesAreRefused() {
        var page = Page()
        page.line(20, (40, "Some other bank"))
        XCTAssertThrowsError(try StatementParser.parse(page.words))
        XCTAssertThrowsError(try StatementParser.parse([]))
    }
}
