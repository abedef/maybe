import XCTest
@testable import LedgerCore

final class SharingTests: XCTestCase {
    private func fields(_ text: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    private func sharing(_ choice: SharingChoice, _ kind: SharedKind, _ accounts: Account...) -> Sharing {
        var sharing = Sharing()
        sharing.set(choice, for: accounts.map { SharingScope($0.id, kind) })
        return sharing
    }

    func testAsksUnlessEveryAccountIsOpen() {
        var f = Fixture()
        let cash = f.account(name: "Ally"), card = f.account(.creditCard, name: "Sapphire")
        func needsApproval(_ sharing: Sharing) -> Bool { Lookup(f.snapshot, sharing: sharing).balanceSheet().needsApproval(sharing) }
        XCTAssertTrue(needsApproval(Sharing()))
        XCTAssertTrue(needsApproval(sharing(.always, .balances, cash)))
        XCTAssertTrue(needsApproval(sharing(.always, .totals, cash, card)))
        XCTAssertFalse(needsApproval(sharing(.always, .balances, cash, card)))
    }

    func testPrivateAccountsAreInNoTotal() throws {
        var f = Fixture()
        let cash = f.account(name: "Ally"), loan = f.account(.loan, name: "Student Debt")
        f.valuation(cash, Day(2024, 11, 10), 1000, .openingAnchor)
        f.valuation(loan, Day(2024, 11, 10), 400, .openingAnchor)
        let sharing = sharing(.never, .balances, loan)
        let answer = Lookup(f.snapshot, sharing: sharing).balanceSheet()
        XCTAssertEqual(try fields(answer.text)["net_worth"] as? String, "$1,000.00")
        XCTAssertFalse(answer.text.contains("400") || answer.text.contains("Student"))
        // Claude can still say that a loan is missing.
        XCTAssertTrue(answer.text.contains("Loan #"), answer.text)
        XCTAssertEqual(answer.scopes, [SharingScope(cash.id, .balances)])
    }

    func testNamesOnlyWhereOpen() throws {
        var f = Fixture()
        let savings = Account(name: "Ally", kind: .depository, subtype: "savings", currency: "USD", createdAt: 1)
        f.book.accounts.put(savings)
        let broker = Account(name: "Vanguard", kind: .investment, subtype: "brokerage", currency: "USD", createdAt: 2)
        f.book.accounts.put(broker)
        f.valuation(savings, Day(2024, 11, 10), 1234, .openingAnchor)
        var sharing = sharing(.always, .balances, broker)

        let types = Lookup(f.snapshot, sharing: sharing).accountTypes()
        XCTAssertFalse(types.needsApproval(sharing))
        XCTAssertTrue(types.text.contains("Savings #1") && types.text.contains("Vanguard"), types.text)
        XCTAssertFalse(types.text.contains("Ally") || types.text.contains("1,234"), types.text)
        XCTAssertEqual(types.scopes, [SharingScope(broker.id, .balances)])

        let balances = Lookup(f.snapshot, sharing: sharing).accounts(includeHistory: false).text
        XCTAssertTrue(balances.contains("Savings #1") && balances.contains("Vanguard") && !balances.contains("Ally"), balances)

        // Numbers stay when accounts come and go.
        sharing.number(f.book.accounts.all)
        f.book.accounts.remove(savings.id)
        XCTAssertFalse(sharing.number(f.book.accounts.all))
        XCTAssertTrue(sharing.label(broker).hasSuffix("#2"))
        XCTAssertEqual(sharing.revealing("Savings #1 and savings #12", [savings]), "Ally (Savings #1) and savings #12")
    }

    func testTransferNamesHideTheOtherAccount() throws {
        var f = Fixture()
        let checking = f.account(name: "Chase"), savings = f.account(name: "Ally")
        try f.book.addTransfer(from: checking.id, to: savings.id, amount: 50, date: Day(2025, 1, 2), rates: RateTable([]), today: Day(2025, 1, 15))
        f.transaction(checking, Day(2025, 1, 3), 5, name: "Ally Cafe")
        let sharing = sharing(.always, .transactions, checking)
        var query = Lookup.TransactionQuery()
        query.accounts = ["Chase"]
        let answer = Lookup(f.snapshot, sharing: sharing).transactions(query)
        XCTAssertEqual(answer.rows.count, 2)
        XCTAssertFalse(answer.needsApproval(sharing))
        XCTAssertFalse(answer.text.contains("Transfer to Ally"), answer.text)
        XCTAssertTrue(answer.text.contains("Transfer to ") && answer.text.contains("Ally Cafe"), answer.text)
    }

    /// The app names a transfer once, so a later rename leaves the account's old name behind in it.
    func testTransferNamesHideAnOldName() throws {
        var f = Fixture()
        let checking = f.account(name: "Chase"), savings = f.account(name: "Ally")
        try f.book.addTransfer(from: checking.id, to: savings.id, amount: 50, date: Day(2025, 1, 2), rates: RateTable([]), today: Day(2025, 1, 15))
        f.book.accounts.update(savings.id) { $0.name = "Rainy Day" }
        f.book.accounts.update(checking.id) { $0.name = "Everyday" }
        var sharing = sharing(.always, .transactions, checking)
        sharing.number(f.book.accounts.all)
        for choice in [SharingChoice.ask, .never] {
            sharing.set(choice, for: [SharingScope(savings.id, .transactions)])
            let text = Lookup(f.snapshot, sharing: sharing).transactions(.init()).text
            XCTAssertTrue(text.contains("Transfer to \(sharing.label(savings))"), text)
            XCTAssertFalse(text.contains("Ally") || text.contains("Rainy Day"), text)
        }
    }

    func testSingleRows() throws {
        var f = Fixture()
        let checking = f.account(name: "Chase")
        let coffee = f.transaction(checking, Day(2025, 1, 2), 5, name: "Coffee")
        f.transaction(checking, Day(2025, 1, 3), 777, name: "Doctor")
        var sharing = Sharing()
        var query = Lookup.TransactionQuery()
        let all = Lookup(f.snapshot, sharing: sharing).transactions(query)

        // Holding a row back also drops the totals, which would give it away.
        let some = all.text(sending: [coffee.id])
        XCTAssertTrue(some.contains("Coffee"))
        XCTAssertFalse(some.contains("Doctor") || some.contains("777") || some.contains("782") || some.contains("total"), some)

        sharing.allowRows(all.rows.filter { $0.id == coffee.id })
        XCTAssertTrue(Lookup(f.snapshot, sharing: sharing).transactions(query).needsApproval(sharing))
        query.text = "coffee"
        XCTAssertFalse(Lookup(f.snapshot, sharing: sharing).transactions(query).needsApproval(sharing))
        // Finding nothing says something too.
        query.text = "rent"
        XCTAssertTrue(Lookup(f.snapshot, sharing: sharing).transactions(query).needsApproval(sharing))

        // A row that has changed is a different one.
        query.text = "coffee"
        f.book.entries.update(coffee.id) { $0.amount = 6 }
        XCTAssertTrue(Lookup(f.snapshot, sharing: sharing).transactions(query).needsApproval(sharing))
    }

    /// The overview in the pop-up must not leave out anything that is sent.
    func testOutlineShowsEveryValue() throws {
        let snapshot = Snapshot(book: try DemoData.book())
        let lookup = Lookup(snapshot, sharing: Sharing())
        for answer in [lookup.accounts(includeHistory: true), lookup.balanceSheet(), lookup.holdings(), lookup.transactions(.init()),
                       lookup.budget(month: Day.today.description), lookup.incomeStatement(start: "2020-01-01", end: Day.today.description)] {
            let shown = answer.outline().map { "\($0.label) \($0.value)" }.joined(separator: "\n")
            func check(_ value: Any) {
                switch value {
                case let fields as [String: Any]: fields.values.forEach(check)
                case let items as [Any]: items.forEach(check)
                case let text as String: XCTAssertTrue(shown.contains(text), text)
                default: break
                }
            }
            check(try fields(answer.text))
        }
    }

    func testWithdrawalAndSaving() throws {
        var f = Fixture()
        let cash = f.account()
        let scope = SharingScope(cash.id, .balances)
        var sharing = Sharing()
        XCTAssertFalse(sharing.set(.always, for: [scope], now: 10))
        let message = ChatMessage(role: .assistant, text: "$5", sources: [scope], createdAt: 20)
        XCTAssertTrue(sharing.allowsAgain(message))
        XCTAssertTrue(sharing.set(.ask, for: [scope], now: 30))
        XCTAssertFalse(sharing.allowsAgain(message))
        sharing.set(.always, for: [scope], now: 40)
        XCTAssertFalse(sharing.allowsAgain(message))
        sharing.number([cash])

        let path = NSTemporaryDirectory() + newID() + ".sqlite"
        defer { try? FileManager.default.removeItem(atPath: path) }
        do {
            let store = try Store(path: path)
            XCTAssertEqual(try store.sharing(), Sharing())
            try store.save(sharing)
        }
        XCTAssertEqual(try Store(path: path).sharing(), sharing)
    }
}
