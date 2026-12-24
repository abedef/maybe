import XCTest
@testable import LedgerCore

/// Every value in these files is made up. Only the layouts are the banks'.
final class BankFormatTests: XCTestCase {
    private func draft(_ text: String, _ book: Book = Book(currency: "CAD"), name: String = "t.csv", setups: [ImportSetup] = []) throws -> ImportDraft {
        try ImportDraft(kind: .transactions, fileName: name, text: text, book: book, setups: setups)
    }

    /// Bank, then "date amount name" of each row in the book's sign.
    private func check(_ text: String, _ bank: String, _ expected: [String], file: StaticString = #filePath, line: UInt = #line) throws {
        let draft = try draft(text)
        XCTAssertEqual(draft.bank, bank, file: file, line: line)
        XCTAssertEqual(draft.rows.map { "\($0[.date]) \(draft.signedAmount($0)?.plain ?? "?") \($0[.name])" }, expected, file: file, line: line)
        XCTAssertEqual(draft.problemCount(today: Day(2027, 1, 1)), 0, file: file, line: line)
    }

    private let rbc = """
        "Account Type","Account Number","Transaction Date","Cheque Number","Description 1","Description 2","CAD$","USD$"
        Chequing,00000-1111234,1/5/2025,,"Contactless Interac purchase - 1","CORNER CAFE ",-4.50,,
        Chequing,00000-1111234,1/13/2025,12,"Cheque",,-100.00,,
        Savings,00000-2225678,1/6/2025,,"Deposit interest",,1.25,,
        Visa,4500000000009876,1/7/2025,,"BOOK SHOP","20.00 USD @ 1.4",-28.00,,
        Visa,4500000000009876,1/8/2025,,"PAYMENT - THANK YOU",,50.00,,
        Savings,00000-3334321,1/9/2025,,"Transfer",,,10.00,
        """

    func testRBC() throws {
        try check(rbc, "RBC", ["2025-01-05 4.5 Contactless Interac purchase - 1 CORNER CAFE", "2025-01-13 100 Cheque", "2025-01-06 -1.25 Deposit interest",
                               "2025-01-07 28 BOOK SHOP", "2025-01-08 -50 PAYMENT - THANK YOU", "2025-01-09 -10 Transfer"])
        let draft = try draft(rbc)
        XCTAssertEqual(draft.accountKeys, ["RBC Chequing ••1234", "RBC Savings ••4321", "RBC Savings ••5678", "RBC Visa ••9876"])
        XCTAssertEqual(draft.rows.map { $0[.notes] }, ["", "Cheque 12", "", "20.00 USD @ 1.4", "", ""])
        XCTAssertEqual(draft.rows.last?[.currency], "USD")
        XCTAssertNil(draft.setup)
    }

    func testRBCAccountsAreMadeOnceAndRemembered() throws {
        var book = Book(currency: "CAD")
        var first = try draft(rbc, book)
        XCTAssertEqual(first.unresolvedAccounts.count, 4)
        for key in first.accountKeys { first.accountTargets[key] = .create }
        try first.apply(to: &book, today: today)
        XCTAssertEqual(book.sortedAccounts.map(\.kind), [.depository, .depository, .depository, .creditCard])
        XCTAssertEqual(book.sortedAccounts.map(\.currency), ["CAD", "USD", "CAD", "CAD"])
        XCTAssertEqual(book.sortedAccounts.last?.statementNumbers, ["RBC 9876"])

        var second = try draft(rbc + "\nVisa,4500000000009876,1/14/2025,,\"GROCER\",,-9.00,,", book)
        XCTAssertEqual(second.unresolvedAccounts, [])
        second.findDuplicates(in: book)
        XCTAssertEqual(second.includedRows.map { $0[.name] }, ["GROCER"])
        try second.apply(to: &book, today: today)
        XCTAssertEqual(book.accounts.count, 4)
        XCTAssertEqual(book.entries.all.filter { $0.transaction != nil }.count, 7)
    }

    func testOtherBanks() throws {
        try check("01/13/2025,CORNER CAFE,4.50,,95.50\n01/14/2025,PAYROLL,,\"1,000.00\",1095.50", "TD",
                  ["2025-01-13 4.5 CORNER CAFE", "2025-01-14 -1000 PAYROLL"])
        try check("2025-01-05,\"CORNER CAFE TORONTO, ON\",4.50,,4500********9876\n2025-01-06,PAYMENT,,50.00,4500********9876", "CIBC",
                  ["2025-01-05 4.5 CORNER CAFE TORONTO, ON", "2025-01-06 -50 PAYMENT"])
        try check("2025-01-05,CORNER CAFE,4.50,\n2025-01-06,PAYROLL,,50.00", "CIBC", ["2025-01-05 4.5 CORNER CAFE", "2025-01-06 -50 PAYROLL"])
        try check("Filter,Date,Description,Sub-description,Type of Transaction,Amount,Balance\n,2025-01-05,Point of sale,Corner  Cafe,Debit,-4.50,95.50\n,2025-01-06,Deposit,,Credit,50.00,145.50",
                  "Scotiabank", ["2025-01-05 4.5 Point of sale Corner Cafe", "2025-01-06 -50 Deposit"])
        try check("Filter,Date,Description,Sub-description,Status,Type of Transaction,Amount\n,2025-01-05,Corner Cafe,Toronto,posted,Debit,4.50\n,2025-01-06,Payment,,posted,Credit,50.00",
                  "Scotiabank", ["2025-01-05 4.5 Corner Cafe", "2025-01-06 -50 Payment"])
        for sign in ["", "-"] {
            try check("Following data is valid as of 20250115\n\nFirst Bank Card,Transaction Type,Date Posted, Transaction Amount,Description\n\n'500000',DEBIT,20250105,\(sign)4.50,[PR]CORNER CAFE   \n'500000',CREDIT,20250106,50.00,[DN]PAYROLL",
                      "BMO", ["2025-01-05 4.5 CORNER CAFE", "2025-01-06 -50 PAYROLL"])
        }
        try check("Item #,Card #,Transaction Date,Posting Date,Transaction Amount,Description\n1,'5000000000009876',20250105,20250106,4.50,CORNER CAFE\n2,'5000000000009876',20250106,20250106,-50.00,PAYMENT",
                  "BMO", ["2025-01-05 4.5 CORNER CAFE", "2025-01-06 -50 PAYMENT"])
        try check("Date,Transaction,Name,Memo,Amount\n1/5/2025,DEBIT,Corner Cafe,,-4.50\n1/13/2025,CREDIT,Interest,,0.50", "Tangerine",
                  ["2025-01-05 4.5 Corner Cafe", "2025-01-13 -0.5 Interest"])
        try check("Date, Transaction Details, Funds Out, Funds In\n01/05/2025, CORNER CAFE,4.50,\n01/13/2025, PAYROLL,,50.00", "Simplii",
                  ["2025-01-05 4.5 CORNER CAFE", "2025-01-13 -50 PAYROLL"])
        try check("Transfer date,Description,Amount,Balance\n2025-01-05,Bill payment,-$4.50,$95.50\n2025-01-06,Interest,$0.50,$96.00", "EQ Bank",
                  ["2025-01-05 4.5 Bill payment", "2025-01-06 -0.5 Interest"])
        try check("Description,Type,Card Holder Name,Date,Time,Amount\nCORNER CAFE,PURCHASE,A PERSON,01/05/2025,09:00 AM,-4.50", "PC Financial",
                  ["2025-01-05 4.5 CORNER CAFE"])
        try check("Date;Description;Catégorie;Débit;Crédit;Solde\n2025-01-05;CAFE DU COIN;Restaurants;4.50;0;95.50\n2025-01-06;PAIE;Revenus;0;50.00;145.50", "National Bank",
                  ["2025-01-05 4.5 CAFE DU COIN", "2025-01-06 -50 PAIE"])
        try check("CAISSE,123456,EOP,2025/01/05,00001,CAFE, DU COIN,,4.50,,,,,,,95.50,\nCAISSE,123456,EOP,2025/01/06,00002,PAIE,,,50.00,,,,,,145.50,", "Desjardins",
                  ["2025-01-05 4.5 CAFE, DU COIN", "2025-01-06 -50 PAIE"])
        try check("VISA **** 9876,,,2025/01/05,001,CAFE DU COIN,,,,,,4.50,\nVISA **** 9876,,,2025/01/06,002,PAIEMENT,,,,,,,50.00", "Desjardins",
                  ["2025-01-05 4.5 CAFE DU COIN", "2025-01-06 -50 PAIEMENT"])
    }

    func testRowsOfZeroAreLeftOut() throws {
        let header = "\"Account Type\",\"Account Number\",\"Transaction Date\",\"Cheque Number\",\"Description 1\",\"Description 2\",\"CAD$\",\"USD$\""
        let row = "MasterCard,5000000000009876,1/7/2025,,"
        let draft = try draft([header, row + "\"INSTALLMENT\",,-0.00,,", row + "\"INSTALLMENT\",,-0.00,,", row + "\"SHOP\",,-5.00,,"].joined(separator: "\r\n"))
        XCTAssertEqual(draft.includedRows.map { $0[.name] }, ["SHOP"])
        XCTAssertEqual(draft.accountKinds["RBC MasterCard ••9876"], .creditCard)
    }

    func testCIBCDescriptionsWithCommas() throws {
        try check("2025-01-05,Point of Sale CAFE, TORONTO, ON,4.50,\n2025-01-06,Internet Banking E-TRANSFER,,50.00", "CIBC",
                  ["2025-01-05 4.5 Point of Sale CAFE, TORONTO, ON", "2025-01-06 -50 Internet Banking E-TRANSFER"])
        try check("2025-01-05,CAFE, TORONTO,4.50,,4500********9876\n2025-01-06,PAYMENT,,50.00,4500********9876", "CIBC",
                  ["2025-01-05 4.5 CAFE, TORONTO", "2025-01-06 -50 PAYMENT"])
        // TD can write the same dates, but ends in a balance.
        try check("2025-01-05,CAFE,4.50,,95.50\n2025-01-06,PAYROLL,,50.00,145.50", "TD", ["2025-01-05 4.5 CAFE", "2025-01-06 -50 PAYROLL"])
    }

    func testScotiabankCardNumber() throws {
        let text = "Filter,Date,Description,Sub-description,Status,Type of Transaction,Amount,Associated card number\n"
            + "\"January 2025, From date=2025-01-01\",2025-01-05,Corner Cafe,Toronto On,posted,Debit,4.50,************9876\n"
            + ",2025-01-06,Payment,,posted,Credit,50.00,************9876"
        try check(text, "Scotiabank", ["2025-01-05 4.5 Corner Cafe", "2025-01-06 -50 Payment"])
        XCTAssertEqual(try draft(text).accountKeys, ["Scotiabank Credit Card ••9876"])
    }

    func testPendingRowsAreLeftOut() throws {
        let draft = try draft("Filter,Date,Description,Sub-description,Status,Type of Transaction,Amount\n,2025-01-05,Cafe,,Pending,Debit,4.50\n,2025-01-04,Shop,,posted,Debit,5.00")
        XCTAssertEqual(draft.includedRows.map { $0[.name] }, ["Shop"])
    }

    /// TD writes no account number, so the account is known only by what it shares with the file.
    func testAccountWithoutNumberNeedsAChoiceOrSharedRows() throws {
        var f = Fixture()
        let account = f.account(currency: "CAD")
        let text = "01/05/2025,CAFE,4.50,,95.50\n01/06/2025,SHOP,5.00,,90.50\n01/13/2025,RENT,60.00,,30.50\n01/14/2025,GROCER,7.00,,23.50"
        XCTAssertEqual(try draft(text, f.book).unresolvedAccounts, ["TD"])
        f.transaction(account, Day(2025, 1, 5), d("4.5"))
        XCTAssertEqual(try draft(text, f.book).unresolvedAccounts, ["TD"], "one match can be chance")
        f.transaction(account, Day(2025, 1, 6), 5)
        f.transaction(account, Day(2025, 1, 13), 60)
        XCTAssertEqual(try draft(text, f.book).accountTargets["TD"], .existing(account.id))
    }

    func testImportFromAnAccountPage() throws {
        var f = Fixture()
        let account = f.account(currency: "CAD"), other = f.account(currency: "CAD")
        var bank = try draft("01/05/2025,CAFE,4.50,,95.50\n01/06/2025,SHOP,5.00,,90.50", f.book)
        bank.preferAccount(account.id, f.book)
        XCTAssertEqual(bank.accountTargets["TD"], .existing(account.id))
        bank.preferAccount(other.id, f.book)
        XCTAssertEqual(bank.accountTargets["TD"], .existing(account.id), "an account that is known already stays")

        var plain = try draft("date,name,amount\n01/05/2025,CAFE,-4", f.book)
        plain.preferAccount(account.id, f.book)
        XCTAssertEqual(plain.accountID, account.id)
        var named = try draft("date,name,amount,account\n01/05/2025,CAFE,-4,Savings", f.book)
        named.preferAccount(account.id, f.book)
        XCTAssertNil(named.accountID, "the file says which account")
    }

    func testDuplicates() throws {
        var f = Fixture()
        let account = f.account(currency: "CAD")
        f.transaction(account, Day(2025, 1, 5), 4, name: "CAFE")
        f.transaction(account, Day(2025, 1, 6), 9, name: "BOOK SHOP 12")
        f.transaction(account, Day(2025, 1, 6), 30, name: "Something else")
        f.book.imports.put(ImportRecord(id: "pdf", kind: "Transactions", fileName: "a.PDF", rowCount: 1))
        f.book.entries.put(Entry(accountID: account.id, date: Day(2025, 1, 7), name: "Worded otherwise", amount: 70, currency: "CAD", importID: "pdf"))
        let text = """
            date,name,amount
            01/05/2025,CAFE,-4
            01/05/2025,CAFE,-4
            01/08/2025,BOOK SHOP 99,-9
            01/08/2025,GROCER,-30
            01/09/2025,RENT,-70
            01/13/2025,CAFE,-4
            """
        var draft = try draft(text, f.book)
        draft.accountID = account.id
        draft.findDuplicates(in: f.book)
        XCTAssertEqual(draft.duplicates.mapValues(\.isCertain), [0: true, 2: true, 3: false, 4: true])
        XCTAssertEqual(draft.skipped, [0, 2, 4])
        draft.skipped.remove(2)
        draft.findDuplicates(in: f.book)
        XCTAssertEqual(draft.skipped, [0, 4], "a row the user turned back on stays on")
        draft.accountID = f.account(name: "Other").id
        draft.findDuplicates(in: f.book)
        XCTAssertEqual(draft.skipped, [])
    }

    /// A bank file can state another currency than the account it goes to.
    func testDuplicatesGoByTheRowsCurrency() throws {
        var f = Fixture()
        let account = f.account(currency: "USD")
        let text = "date,name,amount,currency\n01/05/2025,CAFE,-4,CAD"
        var draft = try draft(text, f.book)
        draft.accountID = account.id
        f.transaction(account, Day(2025, 1, 5), 4, currency: "USD", name: "CAFE")
        draft.findDuplicates(in: f.book)
        XCTAssertEqual(draft.duplicates, [:])
        f.transaction(account, Day(2025, 1, 5), 4, currency: "CAD", name: "CAFE")
        draft.findDuplicates(in: f.book)
        XCTAssertEqual(draft.skipped, [0])
    }

    func testTransferSideAddedByHandMatchesTheOtherAccountsFile() throws {
        var f = Fixture()
        let bank = f.account(currency: "CAD"), card = f.account(.creditCard, currency: "CAD")
        let paid = f.transaction(bank, Day(2025, 1, 6), 50)
        try f.book.addOtherSide(of: paid.id, in: card.id, rates: RateTable([]), today: today)
        f.transaction(card, Day(2025, 1, 6), 7, name: "By hand")
        var draft = try draft("date,name,amount\n01/10/2025,PAYMENT - THANK YOU,50\n01/07/2025,GROCER,-7", f.book)
        draft.accountID = card.id
        draft.findDuplicates(in: f.book)
        XCTAssertEqual(draft.duplicates.mapValues(\.isCertain), [0: true, 1: false])
        XCTAssertEqual(draft.skipped, [0])
    }

    func testColumnSetupIsRemembered() throws {
        var f = Fixture()
        let account = f.account()
        let text = "When,What,Value\n03/04/2024,Cafe,4\n05/06/2024,Shop,5"
        var first = try draft(text, f.book)
        XCTAssertEqual(first.missingColumns, [.date])
        first.columns[.date] = 0
        first.columns[.name] = 1
        first.dateFormat = .dmySlash
        first.inflowsArePositive = false
        first.accountID = account.id
        try first.apply(to: &f.book, today: today)

        let store = try Store(path: ":memory:")
        try store.save(XCTUnwrap(first.setup))
        try store.save(XCTUnwrap(first.setup))
        let setups = try store.importSetups()
        XCTAssertEqual(setups.count, 1)
        let next = try draft("When,What,Value\n07/08/2024,Bakery,6", f.book, setups: setups)
        XCTAssertTrue(next.isRemembered)
        XCTAssertEqual(next.dateFormat.parse(next.rows[0][.date]), Day(2024, 8, 7))
        XCTAssertEqual(next.signedAmount(next.rows[0]), 6)
        XCTAssertNil(next.accountID, "the account is asked for each time")
        XCTAssertFalse(try draft("When,What,Other\n07/08/2024,Bakery,6", f.book, setups: setups).isRemembered)
    }

    func testMoneyOutAndMoneyInColumns() throws {
        let draft = try draft("Date,Description,Withdrawals,Deposits,Balance\n01/05/2025,Cafe,4.50,,95.50\n01/13/2025,Pay,,50,145.50\n01/14/2025,Nothing,,,145.50")
        XCTAssertNil(draft.bank)
        XCTAssertEqual(draft.missingColumns, [])
        XCTAssertEqual(draft.rows.prefix(2).map { draft.signedAmount($0) }, [d("4.5"), -50])
        XCTAssertEqual(draft.problemCount(today: today), 1)
    }

    func testFileWithoutHeaderKeepsItsFirstRow() throws {
        let draft = try draft("01/05/2025,x,Cafe,4.50\n01/13/2025,y,Shop,5")
        XCTAssertEqual(draft.headers, ["Column 1", "Column 2", "Column 3", "Column 4"])
        XCTAssertEqual(draft.rows.count, 2)
    }

    func testStatement() throws {
        var book = Book(currency: "CAD")
        let statement = Statement(bank: "RBC", accountNumber: "4500 0000 0000 9876", accountKind: .creditCard, currency: "CAD", openingBalance: 100,
                                  openingDate: Day(2024, 12, 20),
                                  lines: [.init(date: Day(2025, 1, 5), amount: d("4.5"), name: "CAFE"), .init(date: Day(2025, 1, 6), amount: -50, name: "PAYMENT")],
                                  warnings: ["Check page 2."])
        XCTAssertEqual(statement.accountNumber, "9876")
        var draft = try ImportDraft(fileName: "s.pdf", statement: statement, book: book)
        XCTAssertEqual(draft.warnings, ["Check page 2."])
        let key = try XCTUnwrap(draft.accountKeys.first)
        XCTAssertEqual(key, "RBC Credit Card ••9876")
        draft.accountTargets[key] = .create
        try draft.apply(to: &book, today: today)
        let account = try XCTUnwrap(book.accounts.all.first)
        XCTAssertEqual(Snapshot(book: book, today: today).currentBalance(account.id), d("54.5"))
        // The CSV of the same card goes to the same account.
        XCTAssertEqual(try self.draft(rbc, book).accountTargets["RBC Visa ••9876"], .existing(account.id))
        XCTAssertThrowsError(try ImportDraft(fileName: "s.pdf", statement: Statement(lines: []), book: book))
    }
}
