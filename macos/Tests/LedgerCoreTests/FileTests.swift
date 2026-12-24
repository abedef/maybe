import XCTest
@testable import LedgerCore

final class ValueTests: XCTestCase {
    func testDays() {
        XCTAssertEqual(Day(1970, 1, 1).number, 0)
        XCTAssertEqual(Day(2024, 2, 29).description, "2024-02-29")
        XCTAssertNil(Day(iso: "2023-02-29"))
        XCTAssertEqual(Day(2024, 1, 31).adding(months: 1), Day(2024, 2, 29))
        XCTAssertEqual(Day(2024, 1, 31).adding(months: -2), Day(2023, 11, 30))
        XCTAssertEqual(Day(2025, 1, 15).startOfWeek, Day(2025, 1, 13))
        XCTAssertEqual(Day(2025, 1, 12).startOfWeek, Day(2025, 1, 6))
        XCTAssertEqual(Day(Day(2025, 3, 30).date), Day(2025, 3, 30))
        for number in stride(from: -200_000, through: 200_000, by: 37) {
            let c = Day(number: number).components
            XCTAssertEqual(Day(c.year, c.month, c.day).number, number)
        }
    }

    func testMoneyFormat() {
        XCTAssertEqual(MoneyFormat.string(d("1234567.891"), "USD"), "$1,234,567.89")
        XCTAssertEqual(MoneyFormat.string(d("-0.5"), "USD"), "-$0.50")
        XCTAssertEqual(MoneyFormat.string(d("-0.001"), "USD"), "$0.00")
        XCTAssertEqual(MoneyFormat.string(1000, "CAD"), "CA$1,000.00")
        XCTAssertEqual(MoneyFormat.price(d("59858.494"), "USD"), "$59,858.49")
        XCTAssertEqual(MoneyFormat.price(d("0.5"), "USD"), "$0.50")
        XCTAssertEqual(MoneyFormat.price(d("0.00000319"), "USD"), "$0.00000319")
        XCTAssertEqual(MoneyFormat.price(d("0.0000027123456"), "USD"), "$0.000002712")
        XCTAssertEqual(MoneyFormat.string(d("1234.5"), "JPY"), "¥1,235")
        XCTAssertEqual(MoneyFormat.string(1234, "EUR"), "€1,234.00")
        XCTAssertEqual(MoneyFormat.string(1234, "USD", precision: 0), "$1,234")
        XCTAssertEqual(Currency.all.first?.code, "USD")
        XCTAssertEqual(Currency.all.count, 179)
    }

    func testDecimals() {
        XCTAssertNil(Decimal(plain: "12abc"))
        XCTAssertNil(Decimal(plain: ""))
        XCTAssertNil(Decimal(plain: "-"))
        XCTAssertEqual(d("0.1") + d("0.2"), d("0.3"))
        XCTAssertEqual(d("123456789012345.6789").plain, "123456789012345.6789")
        XCTAssertEqual(d("-2.5").rounded(0), -3)
    }

    func testTrend() {
        XCTAssertEqual(Trend(current: 110, previous: 100).percent, 10)
        XCTAssertEqual(Trend(current: 0, previous: 0).percent, 0)
        XCTAssertEqual(Trend(current: 5, previous: 0).percent, .infinity)
        XCTAssertEqual(Trend(current: 90, previous: 100, upIsGood: false).isGood, true)
        XCTAssertNil(Trend(current: 1, previous: 1).isGood)
    }

    func testRates() {
        let table = RateTable([ExchangeRate(from: "EUR", to: "USD", date: today - 5, rate: d("1.25")), ExchangeRate(from: "EUR", to: "USD", date: today, rate: 2)])
        XCTAssertEqual(table.rate(from: "EUR", to: "USD", on: today - 1), d("1.25"))
        XCTAssertEqual(table.rate(from: "EUR", to: "USD", on: today + 9), 2)
        XCTAssertEqual(table.rate(from: "EUR", to: "USD", on: today - 90), d("1.25"))
        XCTAssertEqual(table.rate(from: "USD", to: "EUR", on: today - 5), d("0.8"))
        XCTAssertNil(table.rate(from: "GBP", to: "USD", on: today))
    }

    func testRateRequests() throws {
        var f = Fixture()
        let euro = f.account(currency: "EUR")
        f.transaction(euro, today - 100, 5)
        XCTAssertEqual(RateService.needed(f.snapshot), [.init(from: "EUR", to: "USD", start: today - 100, end: today)])
        f.rate("EUR", "USD", today - 98, "1.1")
        f.rate("EUR", "USD", today - 10, "1.1")
        XCTAssertEqual(RateService.needed(f.snapshot), [.init(from: "EUR", to: "USD", start: today - 9, end: today)])
        f.rate("EUR", "USD", today - 1, "1.1")
        XCTAssertEqual(RateService.needed(f.snapshot), [])
        let json = Data(#"[{"date":"2025-01-02","base":"EUR","quote":"USD","rate":1.0321}]"#.utf8)
        XCTAssertEqual(try RateService.parse(json, from: "EUR", to: "USD"), [ExchangeRate(from: "EUR", to: "USD", date: Day(2025, 1, 2), rate: d("1.0321"))])
    }

    func testPriceRequests() throws {
        var f = Fixture()
        let wallet = f.account(.crypto, currency: "EUR"), broker = f.account(.investment)
        f.trade(wallet, today - 9, "BTC", 1, 50_000)
        f.trade(broker, today - 9, "VTI", 1, 200)
        // Sold again, so only the days it was held need a price.
        f.trade(wallet, today - 8, "SOL", 2, 100)
        f.trade(wallet, today - 6, "SOL", -2, 100)
        // Also held at a broker, where the ticker is a fund.
        f.trade(wallet, today - 5, "ETH", 1, 3_000)
        f.trade(broker, today - 5, "ETH", 1, 30)
        let btc = try f.book.security(ticker: "BTC").id, sol = try f.book.security(ticker: "SOL").id
        XCTAssertEqual(PriceService.needed(f.snapshot), [.init(securityID: btc, ticker: "BTC", start: today - 9, end: today - 1),
                                                         .init(securityID: sol, ticker: "SOL", start: today - 8, end: today - 6)])
        f.price("BTC", today - 9, 50_000)
        f.price("BTC", today - 1, 50_000)
        XCTAssertEqual(PriceService.needed(f.snapshot).first, .init(securityID: btc, ticker: "BTC", start: today - 8, end: today - 2))
        // The dollar prices of a euro account need a dollar rate.
        XCTAssertTrue(RateService.needed(f.snapshot).contains(.init(from: "USD", to: "EUR", start: today - 9, end: today)))
        XCTAssertTrue(f.snapshot.missingRates.contains { $0 == ("USD", "EUR") })
    }

    func testPriceParsing() throws {
        let day = Day(2025, 1, 2), start = day.number * 86_400
        let request = PriceService.Request(securityID: "x", ticker: "BTC", start: day, end: day + 1)
        let json = Data("[[\(start + 86_400),1,2,1,1.5,9],[\(start),0.1,0.3,0.2,0.0000123,9],[\(start - 86_400),1,2,1,1.5,9]]".utf8)
        // The second day is not over and the last row is outside the range.
        XCTAssertEqual(try PriceService.parse(json, for: request, now: Date(timeIntervalSince1970: Double(start + 90_000))),
                       [SecurityPrice(securityID: "x", date: day, price: d("0.0000123"), currency: "USD", isDownloaded: true)])
        XCTAssertThrowsError(try PriceService.parse(Data(#"{"message":"NotFound"}"#.utf8), for: request))
    }
}

final class ImportTests: XCTestCase {
    func testCSVParsing() {
        XCTAssertEqual(CSV.parse("a,b\r\n\"x, y\",\"say \"\"hi\"\"\"\r\n\r\n 1 ,5\" pipe\n"), [["a", "b"], ["x, y", "say \"hi\""], ["1", "5\" pipe"]])
        XCTAssertEqual(CSV.parse("a;b\n1;\"two\nlines\"", separator: ";"), [["a", "b"], ["1", "two\nlines"]])
        let rows = [["plain", "a,b", "q\"q", " pad "], ["", "x\ny", "é", "1"]]
        XCTAssertEqual(CSV.write(rows), "plain,\"a,b\",\"q\"\"q\",\" pad \"\n,\"x\ny\",é,1\n")
    }

    func testNumbersAndDates() {
        XCTAssertEqual(NumberFormat.commaDot.parse("$1,234.56"), d("1234.56"))
        XCTAssertEqual(NumberFormat.commaDot.parse("(12.00)"), -12)
        XCTAssertEqual(NumberFormat.dotComma.parse("-1.234,56 €"), d("-1234.56"))
        XCTAssertEqual(NumberFormat.spaceComma.parse("1 234,5"), d("1234.5"))
        XCTAssertNil(NumberFormat.comma.parse("12.5"))
        XCTAssertNil(NumberFormat.commaDot.parse("n/a"))
        XCTAssertEqual(DateFormat.mdySlash.parse("1/2/2024"), Day(2024, 1, 2))
        XCTAssertNil(DateFormat.mdySlash.parse("13/2/2024"))
        XCTAssertNil(DateFormat.mdySlash.parse("1/2/24"))
        XCTAssertEqual(DateFormat.detect(["01/02/2024", "25/12/2024"]), .dmySlash)
        XCTAssertEqual(DateFormat.detect(["2024-01-02"]), .ymdDash)
    }

    /// From "imports transactions, categories, tags, and accounts" in test/models/transaction_import_test.rb.
    func testTransactionImport() throws {
        var f = Fixture()
        let existing = f.account(name: "Existing")
        let food = Category(name: "Food")
        f.book.categories.put(food)
        f.book.tags.put(Tag(id: "two", name: "Two"))
        let csv = """
            date,name,amount,category,tags,account,notes
            01/01/2024,Txn1,100,TestCategory1,TestTag1,TestAccount1,notes1
            01/02/2024,Txn2,200,TestCategory2,TestTag1|TestTag2,TestAccount2,notes2
            01/03/2024,Txn3,300,,,,notes3
            """
        var draft = try ImportDraft(kind: .transactions, fileName: "t.csv", text: csv, book: f.book)
        XCTAssertEqual(draft.blocker(today: today), "Choose an account for the rows without one.")
        draft.categoryTargets["TestCategory2"] = .existing(food.id)
        draft.tagTargets["TestTag2"] = .existing("two")
        draft.accountTargets["TestAccount2"] = .existing(existing.id)
        draft.accountTargets[""] = .existing(existing.id)
        XCTAssertNil(draft.blocker(today: today))

        let before = f.book
        let record = try draft.apply(to: &f.book, today: today)
        XCTAssertEqual(f.book.accounts.count, 2)
        XCTAssertEqual(f.book.categories.count, 2)
        XCTAssertEqual(f.book.tags.count, 2)
        let added = LedgerEngine.chronological(f.book.entries.all.filter { $0.importID == record.id })
        XCTAssertEqual(added.map(\.amount), [-100, -200, -300])
        XCTAssertEqual(added.map(\.notes), ["notes1", "notes2", "notes3"])
        XCTAssertEqual(added[1].transaction?.categoryID, food.id)
        XCTAssertEqual(added[1].transaction?.tagIDs.count, 2)
        XCTAssertNil(added[2].transaction?.categoryID)

        f.book.revertImport(record.id)
        XCTAssertEqual(f.book.entries, before.entries)
        XCTAssertEqual(f.book.accounts, before.accounts)
    }

    /// From "imports transactions with separate type column for signage convention".
    func testTypeColumnDecidesDirection() throws {
        var f = Fixture()
        let account = f.account()
        var draft = try ImportDraft(kind: .transactions, fileName: "t.csv", text: "date,amount,amount_type\n01/01/2024,100,debit\n01/02/2024,200,credit\n01/03/2024,300,debit", book: f.book)
        draft.accountID = account.id
        XCTAssertEqual(draft.typeValues, ["credit", "debit"])
        draft.inflowTypeValue = "debit"
        let record = try draft.apply(to: &f.book, today: today)
        XCTAssertEqual(LedgerEngine.chronological(f.book.entries.all.filter { $0.importID == record.id }).map(\.amount), [-100, 200, -300])
    }

    func testProblemsBlockTheImport() throws {
        var f = Fixture()
        let account = f.account()
        var draft = try ImportDraft(kind: .transactions, fileName: "t.csv", text: "date,amount,currency\n2024-01-01,abc,USD\n2024-01-02,5,XXQ\n2030-01-01,5,", book: f.book)
        draft.accountID = account.id
        XCTAssertEqual(draft.rows.map { Set(draft.problems($0, today: today).keys) }, [[.amount], [.currency], [.date]])
        XCTAssertThrowsError(try draft.apply(to: &f.book, today: today))
        draft.edits[0] = [.amount: "7"]
        draft.edits[1] = [.currency: "eur"]
        draft.skipped = [2]
        try draft.apply(to: &f.book, today: today)
        XCTAssertEqual(f.book.entries.all.filter { $0.transaction != nil }.count, 2)
    }

    func testTradeImport() throws {
        var f = Fixture()
        let csv = "date*,ticker*,currency,qty*,price*,account,name\n05/15/2024,AAPL,USD,10,150.00,Trading,\n05/16/2024,aapl,USD,-5,250.00,Trading,Sale"
        try ImportDraft(kind: .trades, fileName: "t.csv", text: csv, book: f.book).apply(to: &f.book, today: today)
        let account = f.book.accounts.all.first!
        XCTAssertEqual(account.kind, .investment)
        XCTAssertEqual(f.snapshot.currentHoldings(account.id).map(\.quantity), [5])
        XCTAssertEqual(f.snapshot.currentCash(account.id), -250)
    }

    func testAccountAndMintImports() throws {
        var f = Fixture()
        let csv = "Account type*,Name*,Balance*,Currency\nChecking,Main,1000.00,USD\nCredit Card,Rewards,-500.00,USD"
        try ImportDraft(kind: .accounts, fileName: "a.csv", text: csv, book: f.book).apply(to: &f.book, today: today)
        XCTAssertEqual(f.snapshot.balanceSheet.netWorth, 500)

        let mint = "Date,Description,Amount,Transaction Type,Category,Account Name,Labels,Notes\n1/05/2025,Cafe,8.55,debit,Coffee,Main,,\n1/06/2025,Pay,2000,credit,Pay,Main,,"
        try ImportDraft(kind: .mint, fileName: "m.csv", text: mint, book: f.book).apply(to: &f.book, today: today)
        XCTAssertEqual(f.snapshot.balanceSheet.assets.total, d("2991.45"))
        XCTAssertEqual(f.book.categories.all.first { $0.name == "Pay" }?.flow, .income)
    }
}

final class StoreTests: XCTestCase {
    private var path = ""
    override func setUp() { path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".sqlite").path }
    override func tearDown() { for suffix in ["", "-wal", "-shm", ".backup"] { try? FileManager.default.removeItem(atPath: path + suffix) } }

    private func fullBook() throws -> Book {
        var book = try DemoData.book(today: today)
        let entry = book.entries.all.first { $0.transaction != nil }!
        book.entries.update(entry.id) {
            $0.locked = [.name, .tags]
            $0.notes = "it's \"quoted\"\nand é"
            $0.amount = d("123456789012.3456")
        }
        book.rejectTransfer(book.transfers.all.first!.id)
        book.merchants.put(Merchant(name: "M"))
        book.imports.put(ImportRecord(kind: "Mint", fileName: "f.csv", rowCount: 3))
        return book
    }

    func testRoundTrip() throws {
        let book = try fullBook()
        XCTAssertNil(try Store(path: path).load())
        try Store(path: path).save(book, replacing: nil)
        let loaded = try XCTUnwrap(Store(path: path).load())
        XCTAssertEqual(loaded, book)
    }

    func testUpgradesAFirstVersionFile() throws {
        var f = Fixture()
        f.price("BTC", today, 50_000)
        try Store(path: path).save(f.book, replacing: nil)
        try Database(path: path).execute("ALTER TABLE security_prices DROP COLUMN is_downloaded; DROP TABLE chats; PRAGMA user_version = 1;")
        XCTAssertEqual(try Store(path: path).load(), f.book)
    }

    func testSavingAnEditWritesTheDifference() throws {
        let book = try fullBook()
        let store = try Store(path: path)
        try store.save(book, replacing: nil)
        var edited = book
        edited.deleteAccount(book.sortedAccounts[0].id)
        edited.currency = "EUR"
        edited.categories.updateAll { $0.icon = "x" }
        try store.save(edited, replacing: book)
        XCTAssertEqual(try store.load(), edited)
    }

    func testFailedSaveChangesNothing() throws {
        let book = try fullBook()
        let store = try Store(path: path)
        try store.save(book, replacing: nil)
        var broken = book
        broken.tags.put(Tag(name: "Should not stay"))
        broken.entries.put(Entry(accountID: "nowhere", date: today, name: "Orphan", amount: 1, currency: "USD"))
        XCTAssertThrowsError(try store.save(broken, replacing: book))
        XCTAssertEqual(try store.load(), book)
    }

    func testBackup() throws {
        let book = try fullBook()
        let store = try Store(path: path)
        try store.save(book, replacing: nil)
        try store.backUp(to: path + ".backup")
        XCTAssertEqual(try Store(path: path + ".backup").load(), book)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path + "-wal"), "the ledger is one file, so a backup can simply replace it")
    }

    func testExportReadsBack() throws {
        let snapshot = Snapshot(book: try DemoData.book(today: today), today: today)
        let files = Archive.export(snapshot)
        XCTAssertEqual(Set(files.keys), ["accounts.csv", "transactions.csv", "trades.csv", "categories.csv", "all.ndjson"])
        var expected = snapshot.book
        for budget in expected.budgets.all { XCTAssertFalse(budget.allocations.isEmpty) }
        let copy = Snapshot(book: try Archive.read(files["all.ndjson"]!, currency: "USD", today: today), today: today)
        XCTAssertEqual(copy.book.entries.count, expected.entries.count)
        XCTAssertEqual(copy.book.budgets, expected.budgets)
        XCTAssertEqual(copy.book.categories, expected.categories)
        for account in expected.accounts.all where account.kind.balanceType == .cash || account.kind.balanceType == .nonCash {
            XCTAssertEqual(copy.currentBalance(account.id), snapshot.currentBalance(account.id), account.name)
        }
        expected.accounts = copy.book.accounts
        XCTAssertEqual(Set(copy.book.transfers.all.map(\.inflowID)), Set(expected.transfers.all.map(\.inflowID)))
    }

    /// The shape `Family::DataExporter` writes, with a bank-linked account that has no opening balance.
    func testReadsRailsExport() throws {
        let text = """
            {"type":"Account","data":{"id":"a","name":"Bank","accountable_type":"Depository","subtype":"checking","balance":"150.0","currency":"USD","status":"active","accountable":{"id":"x","locked_attributes":{}}}}
            {"type":"Account","data":{"id":"l","name":"Loan","accountable_type":"Loan","balance":"900.0","currency":"USD","status":"active","accountable":{"interest_rate":"4.5","term_months":360}}}
            {"type":"Category","data":{"id":"c","name":"Food","color":"#fff000","classification":"expense","lucide_icon":"utensils","parent_id":null}}
            {"type":"Transaction","data":{"id":"t","entry_id":"e","account_id":"a","date":"2025-01-02","amount":"50.0","currency":"USD","name":"Shop","notes":null,"excluded":false,"category_id":"c","merchant_id":"gone","tag_ids":[],"kind":"standard"}}
            {"type":"Valuation","data":{"id":"v","entry_id":"ve","account_id":"l","date":"2024-01-02","amount":"900.0","currency":"USD","name":"Original principal"}}
            """
        let snapshot = Snapshot(book: try Archive.read(text, currency: "USD", today: today), today: today)
        XCTAssertEqual(snapshot.currentBalance("a"), 150)
        XCTAssertEqual(snapshot.currentBalance("l"), 900)
        XCTAssertEqual(snapshot.book.accounts["l"]?[.termMonths], "360")
        XCTAssertEqual(snapshot.book.entries["e"]?.transaction, TransactionInfo(categoryID: "c"))
        XCTAssertThrowsError(try Archive.read("nonsense", currency: "USD", today: today))
    }
}
