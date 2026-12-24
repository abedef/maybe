import XCTest
@testable import LedgerCore

/// Stands in for iCloud: keeps the last version of each row and refuses changes based on an older one.
private final class FakeCloud {
    var rows: [SyncKey: (fields: SyncFields, version: Int)] = [:]
    /// Every change in order; a Mac remembers how far it has read.
    var log: [SyncKey] = []
    var version = 0
}

private final class Mac {
    let cloud: FakeCloud
    let file: SyncFile
    var book: Book
    private var read = 0

    init(_ cloud: FakeCloud, _ book: Book = Book(currency: "USD"), path: String) throws {
        self.cloud = cloud
        self.book = book
        file = try SyncFile(path: path)
    }

    func fetch(limit: Int = .max) throws {
        let keys = Set(cloud.log[read..<min(cloud.log.count, limit)])
        read = min(cloud.log.count, limit)
        try file.received(saved: keys.compactMap { key in cloud.rows[key].map { SyncFile.Incoming(key: key, fields: $0.fields, system: Data("\($0.version)".utf8)) } },
                          deleted: keys.filter { cloud.rows[$0] == nil })
        try apply()
    }

    func apply() throws {
        let (merged, keys) = file.merge(into: book)
        book = merged
        try file.accept(keys)
    }

    func send() throws {
        for (key, change) in file.pending(in: book) {
            switch change {
            case .delete:
                if cloud.rows.removeValue(forKey: key) != nil { cloud.log.append(key) }
                try file.sent(deleted: [key])
            case .save:
                // Waits until what iCloud has is merged.
                guard let row = file.outgoing(key, in: book) else { continue }
                let current = cloud.rows[key]
                guard row.system == current.map({ Data("\($0.version)".utf8) }) else {
                    if let current {
                        try file.received(saved: [.init(key: key, fields: current.fields, system: Data("\(current.version)".utf8))])
                    } else {
                        try file.received(deleted: [key])
                    }
                    continue
                }
                cloud.version += 1
                cloud.rows[key] = (row.fields, cloud.version)
                cloud.log.append(key)
                try file.sent(saved: [.init(key: key, fields: row.fields, system: Data("\(cloud.version)".utf8))])
            }
        }
        try apply()
    }
}

final class SyncTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func path(_ name: String) -> String { folder.appendingPathComponent(name).path }

    /// Two Macs that hold the same book.
    private func pair(_ book: Book) throws -> (Mac, Mac) {
        let cloud = FakeCloud()
        let a = try Mac(cloud, book, path: path("a")), b = try Mac(cloud, path: path("b"))
        try a.send()
        try b.fetch()
        XCTAssertEqual(b.book, a.book)
        return (a, b)
    }

    /// Syncs until nothing moves, then checks that both Macs agree and the result can be saved.
    private func settle(_ a: Mac, _ b: Mac, file: StaticString = #filePath, line: UInt = #line) throws {
        for _ in 0..<4 { for mac in [a, b] { try mac.fetch(); try mac.send() } }
        XCTAssertEqual(a.book, b.book, file: file, line: line)
        for mac in [a, b] { XCTAssertTrue(mac.file.pending(in: mac.book).isEmpty, "still sending", file: file, line: line) }
        let store = try Store(path: path(UUID().uuidString))
        try store.save(a.book, replacing: nil)
        XCTAssertEqual(try store.load(), a.book, file: file, line: line)
    }

    private func ledger() -> (Fixture, Account, Entry) {
        var f = Fixture()
        let account = f.account(name: "Checking")
        let entry = f.transaction(account, today, 10, name: "Coffee")
        return (f, account, entry)
    }

    func testWholeBookArrives() throws {
        var book = try DemoData.book(today: today)
        book.rates = Table()
        let (a, b) = try pair(book)
        try settle(a, b)
    }

    func testJoiningTakesTheCurrency() throws {
        // The joining Mac starts from an empty book in US dollars.
        let (a, b) = try pair(Book(currency: "CAD"))
        try settle(a, b)
        XCTAssertEqual(a.book.currency, "CAD")
        a.book.currency = "EUR"
        try settle(a, b)
        XCTAssertEqual(b.book.currency, "EUR")
    }

    func testValuesKeepTheirType() throws {
        let fields: SyncFields = ["a": .real(1), "b": .integer(1), "c": .null, "d": .text("1")]
        XCTAssertEqual(try JSONDecoder().decode(SyncFields.self, from: JSONEncoder().encode(fields)), fields)
    }

    func testEditsToDifferentFieldsBothStay() throws {
        let (f, _, entry) = ledger()
        let (a, b) = try pair(f.book)
        a.book.entries.update(entry.id) { $0.notes = "with Sam" }
        b.book.entries.update(entry.id) { $0.amount = 12 }
        try settle(a, b)
        XCTAssertEqual(a.book.entries[entry.id]?.notes, "with Sam")
        XCTAssertEqual(a.book.entries[entry.id]?.amount, 12)
    }

    func testBudgetsMergeByCategory() throws {
        var (f, _, _) = ledger()
        f.book.budgets.put(Budget(month: today, currency: "USD", spending: 100, allocations: ["food": 10, "fun": 20]))
        let id = f.book.budgets.all.first!.id
        let (a, b) = try pair(f.book)
        a.book.budgets.update(id) { $0.allocations["food"] = 15 }
        b.book.budgets.update(id) { $0.allocations["fun"] = nil; $0.allocations["rent"] = 50 }
        try settle(a, b)
        XCTAssertEqual(a.book.budgets[id]?.allocations, ["food": 15, "rent": 50])
    }

    func testDownloadedPricesStayOnTheirMac() throws {
        var f = Fixture()
        let security = try f.book.security(ticker: "VTI")
        f.book.prices.put(SecurityPrice(securityID: security.id, date: today, price: 100, currency: "USD"))
        let (a, b) = try pair(f.book)
        let downloaded = SecurityPrice(securityID: security.id, date: today - 1, price: 99, currency: "USD", isDownloaded: true)
        a.book.prices.put(downloaded)
        XCTAssertTrue(a.file.pending(in: a.book).isEmpty)
        try a.send()
        try b.fetch()
        XCTAssertNil(b.book.prices[downloaded.id])
        XCTAssertEqual(b.book.prices.count, 1)
        // Typing over a downloaded price makes it one to sync.
        a.book.prices.put(SecurityPrice(securityID: security.id, date: today - 1, price: 98, currency: "USD"))
        try settle(a, b)
        XCTAssertEqual(b.book.prices[downloaded.id]?.price, 98)
    }

    func testTradeAmountFitsQuantityAndPriceFromBothSides() throws {
        var f = Fixture()
        let account = f.account(.investment)
        let trade = try f.book.addTrade(accountID: account.id, ticker: "VTI", isSale: false, quantity: 2, price: 100, date: today, today: today)
        let (a, b) = try pair(f.book)
        func edit(_ mac: Mac, quantity: Decimal, price: Decimal) {
            mac.book.entries.update(trade.id) { entry in
                guard case .trade(var info) = entry.payload else { return }
                info.quantity = quantity
                info.price = price
                entry.payload = .trade(info)
                entry.amount = quantity * price
            }
        }
        edit(a, quantity: 3, price: 100)
        edit(b, quantity: 2, price: 110)
        try settle(a, b)
        XCTAssertEqual(a.book.entries[trade.id]?.amount, 330)
    }

    func testDeletingWinsOverEditing() throws {
        let (f, _, entry) = ledger()
        let (a, b) = try pair(f.book)
        a.book.deleteEntries([entry.id])
        b.book.entries.update(entry.id) { $0.name = "Tea" }
        try settle(a, b)
        XCTAssertNil(a.book.entries[entry.id])
    }

    func testAccountDeletedWhileTheOtherMacAddsToIt() throws {
        let (f, account, _) = ledger()
        let (a, b) = try pair(f.book)
        a.book.deleteAccount(account.id)
        b.book.entries.put(Entry(accountID: account.id, date: today, name: "Late", amount: 1, currency: "USD"))
        try settle(a, b)
        XCTAssertTrue(a.book.accounts.isEmpty && a.book.entries.isEmpty)
        XCTAssertTrue(a.cloud.rows.keys.allSatisfy { $0.table == "settings" })
    }

    func testSameTransferMatchedTwice() throws {
        var (f, checking, _) = ledger()
        let savings = f.account(name: "Savings")
        f.transaction(checking, today, 50)
        f.transaction(savings, today, -50)
        let (a, b) = try pair(f.book)
        for mac in [a, b] { XCTAssertEqual(mac.book.autoMatchTransfers(rates: RateTable([])), 1) }
        try settle(a, b)
        XCTAssertEqual(a.book.transfers.count, 1)
        XCTAssertEqual(a.book.entries.all.filter { $0.transaction?.kind == .fundsMovement }.count, 2)
    }

    func testCompetingTransfersFreeTheLoser() throws {
        var (f, checking, _) = ledger()
        let savings = f.account(name: "Savings"), other = f.account(name: "Other")
        let out = f.transaction(checking, today, 50)
        let first = f.transaction(savings, today, -50), second = f.transaction(other, today, -50)
        let (a, b) = try pair(f.book)
        try a.book.matchTransfer(inflowID: first.id, outflowID: out.id)
        try b.book.matchTransfer(inflowID: second.id, outflowID: out.id)
        try settle(a, b)
        let kept = try XCTUnwrap(a.book.transfers.all.first)
        XCTAssertEqual(a.book.transfers.count, 1)
        let loser = kept.inflowID == first.id ? second.id : first.id
        XCTAssertEqual(a.book.entries[loser]?.transaction?.kind, .standard)
        XCTAssertEqual(a.book.entries[kept.inflowID]?.transaction?.kind, .fundsMovement)
    }

    func testSameTickerAddedTwice() throws {
        var f = Fixture()
        let account = f.account(.investment)
        let (a, b) = try pair(f.book)
        for mac in [a, b] {
            try mac.book.addTrade(accountID: account.id, ticker: "VTI", isSale: false, quantity: 1, price: 100, date: today, today: today)
        }
        try settle(a, b)
        XCTAssertEqual(a.book.securities.count, 1)
        XCTAssertEqual(Set(a.book.entries.all.compactMap { $0.trade?.securityID }), Set(a.book.securities.all.map(\.id)))
        XCTAssertEqual(a.book.entries.all.filter { $0.trade != nil }.count, 2)
    }

    func testTradeOnASecurityTheOtherMacRemoved() throws {
        var f = Fixture()
        let account = f.account(.investment)
        let security = try f.book.security(ticker: "VTI")
        let (a, b) = try pair(f.book)
        a.book.securities.remove(security.id)
        try b.book.addTrade(accountID: account.id, ticker: "VTI", isSale: false, quantity: 1, price: 100, date: today, today: today)
        try settle(a, b)
        XCTAssertEqual(a.book.securities.count, 1)
        XCTAssertEqual(a.book.entries.all.filter { $0.trade != nil }.count, 1)
    }

    func testRowsWaitForTheirAccount() throws {
        let (f, account, entry) = ledger()
        let cloud = FakeCloud()
        let a = try Mac(cloud, f.book, path: path("a")), b = try Mac(cloud, path: path("b"))
        try a.send()
        // The entry comes in before its account does.
        cloud.log.sort { $0.table > $1.table }
        let split = try XCTUnwrap(cloud.log.firstIndex { $0.table == "accounts" })
        try b.fetch(limit: split)
        XCTAssertNil(b.book.entries[entry.id])
        try b.send()
        XCTAssertNotNil(cloud.rows[SyncKey(table: "entries", id: entry.id)], "a waiting row must not be deleted from iCloud")
        try b.fetch()
        XCTAssertNotNil(b.book.accounts[account.id])
        XCTAssertEqual(b.book.entries[entry.id], entry)
    }

    func testRowsFromANewerAppAreKept() throws {
        let (f, _, entry) = ledger()
        let (a, b) = try pair(f.book)
        let key = SyncKey(table: "entries", id: entry.id)
        a.cloud.version += 1
        a.cloud.rows[key]!.fields["mood"] = .text("happy")
        a.cloud.rows[key]!.version = a.cloud.version
        a.cloud.log.append(key)
        try a.fetch()
        a.book.entries.update(entry.id) { $0.name = "Tea" }
        try settle(a, b)
        XCTAssertEqual(a.cloud.rows[key]?.fields["mood"], .text("happy"))
        XCTAssertEqual(b.book.entries[entry.id]?.name, "Tea")
    }

    func testStateSurvivesReopening() throws {
        let (f, _, entry) = ledger()
        let (a, _) = try pair(f.book)
        try a.file.set("zone", "Ledger")
        var edited = a.book
        edited.entries.update(entry.id) { $0.name = "Tea" }
        let reopened = try SyncFile(path: path("a"))
        XCTAssertEqual(try reopened.value("zone"), "Ledger")
        XCTAssertEqual(reopened.pending(in: edited).map(\.key), [SyncKey(table: "entries", id: entry.id)])
        XCTAssertEqual(reopened.pending(from: a.book, to: edited).map(\.key), [SyncKey(table: "entries", id: entry.id)])
        try reopened.erase()
        XCTAssertNil(try reopened.value("zone"))
        XCTAssertEqual(reopened.pending(in: edited).count, 3)
    }

    func testMergingTwiceChangesNothing() throws {
        let (f, _, entry) = ledger()
        let (a, b) = try pair(f.book)
        a.book.entries.update(entry.id) { $0.name = "Tea" }
        try a.send()
        b.book.entries.update(entry.id) { $0.notes = "mine" }
        let row = a.cloud.rows[SyncKey(table: "entries", id: entry.id)]!
        try b.file.received(saved: [.init(key: SyncKey(table: "entries", id: entry.id), fields: row.fields, system: Data())])
        // As if the app quit after saving the ledger and before noting that the merge was done.
        let once = b.file.merge(into: b.book).book
        XCTAssertEqual(b.file.merge(into: once).book, once)
        XCTAssertEqual(once.entries[entry.id]?.name, "Tea")
        XCTAssertEqual(once.entries[entry.id]?.notes, "mine")
    }

    func testRowsNotYetMergedAreNotOverwritten() throws {
        let (f, _, entry) = ledger()
        let (a, b) = try pair(f.book)
        let key = SyncKey(table: "entries", id: entry.id)
        // A newer app wrote a kind of transaction this one can't read, and changed the notes.
        b.cloud.version += 1
        b.cloud.rows[key]!.fields["transaction_kind"] = .text("from the future")
        b.cloud.rows[key]!.fields["notes"] = .text("theirs")
        b.cloud.rows[key]!.version = b.cloud.version
        b.cloud.log.append(key)
        a.book.entries.update(entry.id) { $0.name = "Tea" }
        try a.fetch()
        try a.send()
        XCTAssertEqual(a.cloud.rows[key]?.fields["notes"], .text("theirs"))
        XCTAssertEqual(a.cloud.rows[key]?.fields["transaction_kind"], .text("from the future"))
        XCTAssertEqual(a.file.pending(key, in: a.book), .save, "the local edit is still to be sent")
    }

    func testRowsDeletedInCloudAreNotSentBeforeMerging() throws {
        let (f, _, entry) = ledger()
        let (a, _) = try pair(f.book)
        let key = SyncKey(table: "entries", id: entry.id)
        a.book.entries.update(entry.id) { $0.name = "Tea" }
        try a.file.received(deleted: [key])
        XCTAssertNil(a.file.outgoing(key, in: a.book))
    }

    func testSubcategoriesWaitForTheirParent() throws {
        var (f, _, _) = ledger()
        // The child's ID sorts first, so order alone does not help.
        let parent = LedgerCore.Category(id: "z", name: "Food", colorHex: "#000000", icon: "tag", flow: .expense, parentID: nil)
        let child = LedgerCore.Category(id: "a", name: "Coffee", colorHex: "#000000", icon: "tag", flow: .expense, parentID: "z")
        f.book.categories.put(parent)
        f.book.categories.put(child)
        let cloud = FakeCloud()
        let a = try Mac(cloud, f.book, path: path("a")), b = try Mac(cloud, path: path("b"))
        try a.send()
        cloud.log.sort { ($0.table == "categories" ? $0.id == "a" ? 1 : 2 : 0, $0.name) < ($1.table == "categories" ? $1.id == "a" ? 1 : 2 : 0, $1.name) }
        try b.fetch(limit: cloud.log.count - 1)
        try b.send()
        try b.fetch()
        try settle(a, b)
        XCTAssertEqual(a.book.categories["a"]?.parentID, "z")
    }

    func testChatsAndPermissionsStayOnThisMac() throws {
        let (f, account, _) = ledger()
        let store = try Store(path: path("ledger"))
        try store.save(f.book, replacing: nil)
        try store.save(Chat(title: "Secret", messages: [ChatMessage(role: .user, text: "Secret")]))
        var sharing = Sharing()
        sharing.set(.never, for: [SharingScope(account.id, .transactions)])
        try store.save(sharing)

        let book = try XCTUnwrap(store.load()), file = try SyncFile(path: path("sync"))
        let sent = file.pending(in: book).map(\.key)
        XCTAssertEqual(Set(sent.map(\.table)), ["settings", "accounts", "entries"])
        XCTAssertEqual(sent.filter { $0.table == "settings" }, [.currency])
        XCTAssertFalse(sent.contains { key in file.outgoing(key, in: book)!.fields.values.contains { "\($0)".contains("Secret") } })

        // Nor can iCloud bring any in.
        let keys = [SyncKey(table: "settings", id: "sharing"), SyncKey(table: "chats", id: "a")]
        try file.received(saved: keys.map { .init(key: $0, fields: ["value": .text("{}")], system: Data()) })
        let (merged, taken) = file.merge(into: book)
        XCTAssertEqual(merged, book)
        XCTAssertTrue(taken.isEmpty)
    }
}
