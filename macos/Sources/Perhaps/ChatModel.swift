import ClaudeForFoundationModels
import Foundation
import FoundationModels
import LedgerCore
import Observation
import SwiftUI

/// The conversations with Claude, and the answer being written.
@MainActor @Observable
final class ChatModel {
    private(set) var chats: [Chat] = []
    var selectedID: String?
    var draft = ""
    /// The answer so far, while one is on its way.
    private(set) var partial: String?
    private(set) var problem: String?
    /// What was behind `problem`, for `PERHAPS_ASK`.
    @ObservationIgnored private(set) var lastError: Error?
    /// The user has to agree before anything leaves the Mac.
    private(set) var isEnabled = UserDefaults.standard.bool(forKey: "claudeEnabled")
    private(set) var hasAccess = false

    @ObservationIgnored private let store: Store?
    /// nil when this copy of the app has no way to reach Claude.
    @ObservationIgnored private let claude: () -> ClaudeLanguageModel?
    @ObservationIgnored private let ledger: @MainActor () -> Snapshot?
    @ObservationIgnored private var task: Task<Void, Never>?
    /// Kept between questions so that Claude remembers what it has looked up.
    @ObservationIgnored private var session: (chatID: String, session: LanguageModelSession)?

    init(store: Store?, claude: @escaping () -> ClaudeLanguageModel? = { ClaudeAccess.current?.model }, ledger: @escaping @MainActor () -> Snapshot?) {
        self.store = store
        self.claude = claude
        self.ledger = ledger
        do { chats = try store?.chats() ?? [] } catch { problem = error.localizedDescription }
        selectedID = chats.first?.id
    }

    var selected: Chat? { chats.first { $0.id == selectedID } }
    var isAnswering: Bool { partial != nil }
    /// The last question has no answer, because it failed or was stopped.
    var canRetry: Bool { !isAnswering && selected?.messages.last?.role == .user }

    // MARK: Access

    func setEnabled(_ enabled: Bool) {
        if !enabled { stop() }
        isEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "claudeEnabled")
        refreshAccess()
    }

    func refreshAccess() {
        hasAccess = claude() != nil
        session = nil
    }

    // MARK: Conversations

    func select(_ id: String?) {
        guard id != selectedID else { return }
        stop()
        problem = nil
        selectedID = id
    }

    func delete(_ id: String) {
        if id == selectedID { select(nil) }
        do {
            try store?.deleteChat(id)
            chats.removeAll { $0.id == id }
        } catch { problem = error.localizedDescription }
    }

    func ask(_ question: String) {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !isAnswering else { return }
        var chat = selected ?? Chat(question: question)
        chat.messages.append(ChatMessage(role: .user, text: question))
        guard keep(chat) else { return }
        selectedID = chat.id
        draft = ""
        answer()
    }

    func answer() {
        guard canRetry, let chat = selected, let question = chat.messages.last?.text else { return }
        problem = nil
        lastError = nil
        guard let claude = claude() else {
            hasAccess = false
            return
        }
        partial = ""
        task = Task {
            var text = ""
            do {
                let session = self.session(for: chat, claude: claude)
                for try await snapshot in session.streamResponse(to: question) {
                    try Task.checkCancellation()
                    text = snapshot.content
                    partial = text
                }
                try Task.checkCancellation()
                guard !text.isEmpty else { throw LedgerError("Claude sent an empty answer.") }
            } catch {
                // Its memory may end halfway through an answer, so the next question starts from the saved messages.
                self.session = nil
                // A cancelled task no longer owns `partial`: `stop` has already cleared it.
                if Task.isCancelled { return }
                problem = ChatModel.explain(error)
                lastError = error
                partial = nil
                return
            }
            partial = nil
            // The chat may have been deleted meanwhile.
            guard var chat = chats.first(where: { $0.id == chat.id }) else { return }
            chat.messages.append(ChatMessage(role: .assistant, text: text))
            keep(chat)
        }
    }

    /// Waits for the answer being written, if there is one.
    func finish() async { await task?.value }

    /// Everything said and looked up since the session began.
    var transcript: Transcript? { session?.session.transcript }

    func stop() {
        guard isAnswering else { return }
        task?.cancel()
        task = nil
        session = nil
        partial = nil
    }

    @discardableResult
    private func keep(_ chat: Chat) -> Bool {
        do {
            try store?.save(chat)
        } catch {
            problem = error.localizedDescription
            return false
        }
        if let index = chats.firstIndex(where: { $0.id == chat.id }) { chats[index] = chat } else { chats.insert(chat, at: 0) }
        return true
    }

    // MARK: Claude

    /// `chat` ends with the question about to be asked.
    private func session(for chat: Chat, claude: ClaudeLanguageModel) -> LanguageModelSession {
        if let session, session.chatID == chat.id { return session.session }
        let ledger = self.ledger
        let read: Ledger = { await MainActor.run { ledger() } }
        let tools: [any Tool] = [AccountsTool(ledger: read), BalanceSheetTool(ledger: read), HoldingsTool(ledger: read),
                                 IncomeStatementTool(ledger: read), BudgetTool(ledger: read), TransactionsTool(ledger: read)]
        let instructions = ChatPrompt.instructions(currency: ledger()?.book.currency ?? "USD", today: .today)
        func segments(_ text: String) -> [Transcript.Segment] { [.text(Transcript.TextSegment(content: text))] }
        var entries: [Transcript.Entry] = [
            .instructions(Transcript.Instructions(segments: segments(instructions), toolDefinitions: tools.map { Transcript.ToolDefinition(tool: $0) })),
        ]
        var earlier = chat.messages.dropLast()[...]
        while let message = earlier.popFirst() {
            // A question that never got an answer is left out, so that the two sides keep taking turns.
            guard message.role == .user, let reply = earlier.first, reply.role == .assistant else { continue }
            earlier.removeFirst()
            entries.append(.prompt(Transcript.Prompt(segments: segments(message.text))))
            entries.append(.response(Transcript.Response(assetIDs: [], segments: segments(reply.text))))
        }
        let created = LanguageModelSession(model: claude, tools: tools, transcript: Transcript(entries: entries))
        session = (chat.id, created)
        return created
    }

    static func explain(_ error: Error) -> String {
        switch error {
        case let error as LanguageModelSession.ToolCallError:
            return explain(error.underlyingError)
        case ClaudeError.attestationUnsupported:
            return "This Mac can't prove to Anthropic that Perhaps is genuine. Add your own API key in Settings > Claude."
        case ClaudeError.attestationFailed:
            return "Anthropic could not confirm that this copy of Perhaps is genuine. Check your connection and try again in a few minutes."
        case ClaudeError.missingCredential:
            return "Claude did not accept your API key. Check it in Settings > Claude."
        case LanguageModelError.rateLimited:
            return "Claude is busy, or has had too many questions for now. Try again in a few minutes."
        case LanguageModelError.contextSizeExceeded:
            return "This chat has become too long for Claude. Start a new one."
        case let error as URLError where [.notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed,
                                          .dataNotAllowed, .internationalRoamingOff].contains(error.code):
            return "Claude can't be reached. Check your internet connection and try again."
        default:
            return error.localizedDescription
        }
    }

    // MARK: Screenshots

    /// Shows made-up conversations without a store or a connection.
    func showSample(_ chat: Chat?) {
        isEnabled = chat != nil
        hasAccess = chat != nil
        chats = chat.map { [$0] } ?? []
        selectedID = chat?.id
    }
}
