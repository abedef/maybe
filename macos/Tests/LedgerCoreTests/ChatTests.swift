import XCTest
@testable import LedgerCore

final class ChatTests: XCTestCase {
    private func parse(_ answer: LookupAnswer) throws -> [String: Any] { try parse(answer.text) }

    private func parse(_ text: String) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    func testIncomeStatementAndErrors() throws {
        var f = Fixture()
        let checking = f.account()
        let food = Category(id: "food", name: "Food"), eatingOut = Category(id: "out", name: "Eating Out", parentID: "food")
        f.book.categories.put(food)
        f.book.categories.put(eatingOut)
        f.transaction(checking, Day(2025, 1, 2), -1000)
        f.transaction(checking, Day(2025, 1, 3), 150, category: food)
        f.transaction(checking, Day(2025, 1, 4), 50, category: eatingOut)
        f.transaction(checking, Day(2025, 1, 5), 500, kind: .fundsMovement)
        let lookup = Lookup(f.snapshot, sharing: Sharing())

        let answer = try parse(lookup.incomeStatement(start: "2025-01-01", end: "2025-01-31"))
        XCTAssertEqual(answer["net_income"] as? String, "$800.00")
        XCTAssertEqual(answer["savings_rate"] as? String, "80.0%")
        let spending = try XCTUnwrap(answer["spending"] as? [String: Any])
        let line = try XCTUnwrap((spending["categories"] as? [[String: Any]])?.first)
        XCTAssertEqual(line["total"] as? String, "$200.00")
        XCTAssertEqual((line["subcategories"] as? [[String: Any]])?.first?["total"] as? String, "$50.00")

        XCTAssertNotNil(try parse(lookup.incomeStatement(start: "January", end: "2025-01-31"))["error"])
        XCTAssertNotNil(try parse(lookup.incomeStatement(start: "2025-02-01", end: "2025-01-31"))["error"])
    }

    func testTransactionQuery() throws {
        var f = Fixture()
        let checking = f.account(name: "Checking"), savings = f.account(name: "Savings")
        let food = Category(id: "food", name: "Food"), eatingOut = Category(id: "out", name: "Eating Out", parentID: "food")
        f.book.categories.put(food)
        f.book.categories.put(eatingOut)
        for index in 0..<60 { f.transaction(checking, Day(2025, 1, 1), Decimal(index + 1), category: eatingOut) }
        f.transaction(savings, Day(2025, 1, 2), 5)
        let lookup = Lookup(f.snapshot, sharing: Sharing())

        var query = Lookup.TransactionQuery()
        query.accounts = ["checking"]
        query.categories = ["Food"]
        query.page = 2
        var answer = try parse(lookup.transactions(query))
        XCTAssertEqual(answer["total_results"] as? Int, 60)
        XCTAssertEqual(answer["total_pages"] as? Int, 2)
        XCTAssertEqual((answer["transactions"] as? [Any])?.count, 10)
        XCTAssertEqual(answer["total_expenses"] as? String, "$1,830.00")

        query.page = 1
        query.minimumAmount = 59
        answer = try parse(lookup.transactions(query))
        XCTAssertEqual(answer["total_results"] as? Int, 2)
        XCTAssertEqual(answer["total_expenses"] as? String, "$119.00")

        query.accounts = ["Chequing"]
        answer = try parse(lookup.transactions(query))
        XCTAssertEqual(answer["unknown_names"] as? [String], ["Chequing"])
        XCTAssertEqual(answer["total_results"] as? Int, 0)
    }

    func testNetWorthHistory() throws {
        var f = Fixture()
        let cash = f.account(name: "Cash"), card = f.account(.creditCard, name: "Card")
        f.valuation(cash, Day(2024, 11, 10), 1000, .openingAnchor)
        f.valuation(card, Day(2024, 11, 10), 200, .openingAnchor)
        f.transaction(card, Day(2024, 12, 15), 100)
        let answer = try parse(Lookup(f.snapshot, sharing: Sharing()).balanceSheet())
        XCTAssertEqual(answer["net_worth"] as? String, "$700.00")
        XCTAssertEqual(answer["net_worth_history"] as? [String: String],
                       ["2024-11-30": "$800.00", "2024-12-31": "$700.00", "2025-01-15": "$700.00"])
        XCTAssertEqual((answer["liabilities"] as? [String: Any])?["history"] as? [String: String],
                       ["2024-11-30": "$200.00", "2024-12-31": "$300.00", "2025-01-15": "$300.00"])
    }

    func testChatsAreSavedAndDeleted() throws {
        let path = NSTemporaryDirectory() + newID() + ".sqlite"
        defer { try? FileManager.default.removeItem(atPath: path) }
        var chat = Chat(question: "What did I spend?\nThis month")
        XCTAssertEqual(chat.title, "What did I spend?")
        do {
            let store = try Store(path: path)
            try store.save(chat)
            chat.messages = [ChatMessage(role: .user, text: "Hi"), ChatMessage(role: .assistant, text: "**Hello**")]
            try store.save(chat)
        }
        let store = try Store(path: path)
        XCTAssertEqual(try store.chats(), [chat])
        try store.deleteChat(chat.id)
        XCTAssertEqual(try store.chats(), [])
    }
}

final class MarkdownTests: XCTestCase {
    func testBlocks() {
        let text = "## Spending\nYou spent **$5**.\n\n- Food\n  - Out\n2) Rent\n\n| A | B |\n|---|--:|\n| 1 | 2 |\n| 3 |\n---\n```\nx - y\n```"
        XCTAssertEqual(MarkdownBlock.parse(text), [
            .heading("Spending"), .paragraph("You spent **$5**."), .item(marker: "•", level: 0, text: "Food"), .item(marker: "•", level: 1, text: "Out"),
            .item(marker: "2.", level: 0, text: "Rent"), .table(header: ["A", "B"], rows: [["1", "2"], ["3", ""]]), .code("x - y"),
        ])
    }

    /// An answer is drawn while it is still arriving.
    func testUnfinishedText() {
        XCTAssertEqual(MarkdownBlock.parse("| A | B |"), [.paragraph("| A | B |")])
        XCTAssertEqual(MarkdownBlock.parse("```\nx"), [.code("x")])
        XCTAssertEqual(MarkdownBlock.parse("**bo"), [.paragraph("**bo")])
    }
}
