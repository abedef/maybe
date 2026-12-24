import ClaudeForFoundationModels
import FoundationModels
import LedgerCore
import XCTest
@testable import Perhaps

/// Runs the chat through the real session and Claude package, against a server on this Mac.
@MainActor
final class ChatModelTests: XCTestCase {
    private var path = ""
    private var store: Store!

    override func setUp() async throws {
        path = NSTemporaryDirectory() + newID() + ".sqlite"
        store = try Store(path: path)
    }

    override func tearDown() async throws {
        store = nil
        try? FileManager.default.removeItem(atPath: path)
    }

    private func chat(_ server: FakeClaude) throws -> ChatModel {
        let snapshot = Snapshot(book: try DemoData.book())
        return ChatModel(store: store, claude: { [url = server.url] in .chat(auth: .proxied(headers: [:]), baseURL: url) }) { snapshot }
    }

    private func waitForRequest(_ chat: ChatModel) async throws -> SharingRequest {
        for _ in 0..<250 where chat.requests.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        return try XCTUnwrap(chat.requests.first)
    }

    private func ask(_ chat: ChatModel, _ question: String) async {
        chat.ask(question)
        await chat.finish()
    }

    private func roles(_ request: [String: Any]) -> [String] { (request["messages"] as? [[String: Any]] ?? []).compactMap { $0["role"] as? String } }

    private func text(_ value: Any?) -> String {
        guard let value, let data = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .withoutEscapingSlashes]) else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    func testRequestAndLookup() async throws {
        let server = try await FakeClaude([.tool("get_balance_sheet", input: "{}"), .text("You are rich."), .text("Still.")])
        let chat = try chat(server)
        chat.decider = { _ in .once(rows: []) }
        await ask(chat, "What is my net worth?")
        XCTAssertNil(chat.problem)
        XCTAssertEqual(chat.selected?.messages.map(\.text), ["What is my net worth?", "You are rich."])

        let first = try XCTUnwrap(server.requests.first)
        XCTAssertEqual(first["model"] as? String, "claude-opus-5-5")
        XCTAssertEqual((first["output_config"] as? [String: Any])?["effort"] as? String, "medium")
        XCTAssertEqual(first["fallbacks"] as? String, "default")
        XCTAssertNil(first["temperature"])
        XCTAssertTrue(text(first["system"]).contains("financial assistant inside Perhaps"))
        XCTAssertEqual((first["tools"] as? [[String: Any]])?.count, 7)
        XCTAssertTrue(text(server.requests[1]["messages"]).contains("net_worth"))

        // The next question goes on from what was looked up.
        await ask(chat, "Really?")
        XCTAssertEqual(roles(server.requests[2]), ["user", "assistant", "user", "assistant", "user"])
        XCTAssertEqual(try store.chats().first?.messages.count, 4)
    }

    /// Claude hears what was wrong with a lookup and can try again.
    func testLookupErrors() async throws {
        let server = try await FakeClaude([.tool("get_income_statement", input: #"{"startDate":"January","endDate":"2025-01-31"}"#), .text("Sorry.")])
        let chat = try chat(server)
        await ask(chat, "What did I spend?")
        XCTAssertNil(chat.problem)
        XCTAssertTrue(text(server.requests.last?["messages"]).contains("is not a date"))
        XCTAssertEqual(chat.selected?.messages.last?.text, "Sorry.")
    }

    /// The framework ends the answer when it can't read a tool's input, so all the user can do is try again.
    func testBadToolArguments() async throws {
        let server = try await FakeClaude([.tool("get_budget", input: "{}"), .text("On track.")])
        let chat = try chat(server)
        await ask(chat, "How is my budget?")
        XCTAssertNotNil(chat.problem)
        XCTAssertTrue(chat.canRetry)
        chat.answer()
        await chat.finish()
        XCTAssertNil(chat.problem)
        XCTAssertEqual(chat.selected?.messages.last?.text, "On track.")
    }

    func testRetryAfterFailure() async throws {
        let server = try await FakeClaude([.failure(429, type: "rate_limit_error", message: "Slow down"), .text("Here you go.")])
        let chat = try chat(server)
        await ask(chat, "Hello?")
        XCTAssertEqual(chat.problem?.hasPrefix("Claude is busy"), true, chat.problem ?? "")
        XCTAssertTrue(chat.canRetry)
        chat.answer()
        await chat.finish()
        XCTAssertNil(chat.problem)
        XCTAssertEqual(chat.selected?.messages.map(\.text), ["Hello?", "Here you go."])
        XCTAssertEqual(roles(server.requests[1]), ["user"])
    }

    func testStopAndRetry() async throws {
        let server = try await FakeClaude([.stall("Let me"), .text("Done.")])
        let chat = try chat(server)
        chat.ask("Hello?")
        for _ in 0..<100 where chat.partial?.isEmpty != false { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(chat.partial?.hasPrefix("Let me"), true, chat.partial ?? "nil")
        chat.stop()
        XCTAssertFalse(chat.isAnswering)
        XCTAssertNil(chat.problem)
        XCTAssertTrue(chat.canRetry)
        chat.answer()
        await chat.finish()
        XCTAssertNil(chat.problem)
        XCTAssertEqual(chat.selected?.messages.map(\.text), ["Hello?", "Done."])
        XCTAssertEqual(roles(server.requests[1]), ["user"])
    }

    func testReopeningASavedChat() async throws {
        let server = try await FakeClaude([.text("One."), .failure(500, type: "api_error", message: "Oops"), .text("Three.")])
        await ask(try chat(server), "First?")
        let reopened = try chat(server)
        await ask(reopened, "Second?")
        XCTAssertEqual(reopened.problem?.contains("Oops"), true)
        let again = try chat(server)
        await ask(again, "Third?")
        XCTAssertNil(again.problem)
        // The second question never got an answer, so it is left out.
        let request = try XCTUnwrap(server.requests.last)
        XCTAssertEqual(roles(request), ["user", "assistant", "user"])
        let sent = text(request["messages"])
        XCTAssertTrue(sent.contains("First?") && sent.contains("One.") && sent.contains("Third?") && !sent.contains("Second?"))
        XCTAssertTrue(text(request["system"]).contains("financial assistant inside Perhaps"))
        XCTAssertEqual((request["tools"] as? [[String: Any]])?.count, 7)
    }

    /// Nothing leaves the Mac until the user has decided, and then exactly what they were shown.
    func testAsksBeforeSending() async throws {
        let server = try await FakeClaude([.tool("get_balance_sheet", input: "{}"), .text("One."), .tool("get_balance_sheet", input: "{}"), .text("Two."),
                                           .tool("get_balance_sheet", input: "{}"), .text("Three.")])
        let chat = try chat(server)
        chat.ask("Worth?")
        var request = try await waitForRequest(chat)
        XCTAssertEqual(server.requests.count, 1)
        chat.decide(request, .deny)
        await chat.finish()
        XCTAssertFalse(text(server.requests[1]["messages"]).contains("net_worth"))
        XCTAssertTrue(text(server.requests[1]["messages"]).contains("chose not to share"))

        chat.ask("Please?")
        request = try await waitForRequest(chat)
        chat.decide(request, .always)
        chat.decide(request, .always)
        await chat.finish()
        XCTAssertTrue(text(server.requests[3]["messages"]).contains("net_worth"))
        XCTAssertEqual(try store.sharing(), chat.sharing)

        await ask(chat, "Again?")
        XCTAssertEqual(chat.selected?.messages.last?.text, "Three.")
        XCTAssertTrue(chat.requests.isEmpty)
    }

    func testStoppingRefusesWhatIsWaiting() async throws {
        let server = try await FakeClaude([.tool("get_accounts", input: #"{"includeHistory":false}"#), .text("Hi.")])
        let chat = try chat(server)
        chat.ask("Accounts?")
        let request = try await waitForRequest(chat)
        chat.stop()
        XCTAssertTrue(chat.requests.isEmpty)
        chat.decide(request, .always)
        XCTAssertEqual(chat.sharing.choice(try XCTUnwrap(request.answer.scopes.first)), .ask)
        chat.answer()
        await chat.finish()
        XCTAssertFalse(server.requests.contains { text($0["messages"]).contains("as_of") })
    }

    func testWithdrawnDataIsNotSentAgain() async throws {
        let server = try await FakeClaude([.tool("get_accounts", input: #"{"includeHistory":false}"#), .text("Secret one."), .text("Two."), .text("Three.")])
        let chat = try chat(server)
        chat.decider = { _ in .always }
        await ask(chat, "First?")
        let scopes = Array(try XCTUnwrap(chat.selected?.messages.last?.sources))
        XCTAssertFalse(scopes.isEmpty)
        chat.setSharing(.ask, for: scopes)
        await ask(chat, "Second?")
        let sent = text(server.requests.last?["messages"])
        XCTAssertFalse(sent.contains("Secret one.") || sent.contains("as_of"), sent)
        XCTAssertTrue(chat.selected.map(chat.hasForgottenPart) == true)
        // An answer that never saw the data stays.
        await ask(chat, "Third?")
        XCTAssertTrue(text(server.requests.last?["messages"]).contains("Two."))
    }

    /// Without permission Claude learns the types of the accounts, never their names.
    func testNamesStayOnTheMac() async throws {
        let server = try await FakeClaude([.tool("list_accounts", input: "{}"), .tool("get_accounts", input: #"{"includeHistory":true}"#),
                                           .tool("get_transactions", input: "{}"), .text("You have Mortgage #9.")])
        let chat = try chat(server)
        chat.decider = { .once(rows: Set($0.rows.map(\.id))) }
        await ask(chat, "What do I have?")
        XCTAssertNil(chat.problem)
        let names = try DemoData.book().sortedAccounts.map(\.name).filter { $0 != "Mortgage" }
        let sent = server.requests.map { text($0) }.joined()
        XCTAssertTrue(sent.contains("Mortgage #9"), sent)
        for name in names { XCTAssertFalse(sent.contains(name), name) }
        XCTAssertEqual(chat.revealing("You have Mortgage #9."), "You have Mortgage (Mortgage #9).")
    }

    func testProblemsInPlainWords() async throws {
        let server = try await FakeClaude([.failure(401, type: "authentication_error", message: "bad key"),
                                           .failure(400, type: "invalid_request_error", message: "input length exceeds the context limit"),
                                           .failure(403, type: "permission_error", message: "Not in this workspace")])
        let chat = try chat(server)
        await ask(chat, "Hello?")
        XCTAssertEqual(chat.problem?.contains("API key"), true, chat.problem ?? "")
        chat.answer()
        await chat.finish()
        XCTAssertEqual(chat.problem?.contains("Start a new one"), true, chat.problem ?? "")
        chat.answer()
        await chat.finish()
        XCTAssertEqual(chat.problem?.contains("Not in this workspace"), true, chat.problem ?? "")

        XCTAssertTrue(ChatModel.explain(URLError(.notConnectedToInternet)).contains("internet connection"))
        XCTAssertTrue(ChatModel.explain(ClaudeError.attestationUnsupported).contains("genuine"))
        XCTAssertTrue(ChatModel.explain(ClaudeError.attestationFailed).contains("genuine"))
    }
}
